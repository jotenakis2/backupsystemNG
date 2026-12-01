#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : deux arbres de snapshots — snapshots/system et snapshots/data.
#
# Un run sans --only écrit DEUX snapshots de même identifiant : le système
# (partie system) et les données (partie data). Chacun a son manifeste, son lien
# `latest`, et se lit, se vérifie et se restaure séparément. En lecture, c'est
# --part qui choisit l'arbre ; sans --part, un identifiant présent des deux
# côtés est refusé (4) plutôt que deviné.
#
# `meta` n'est pas une partie : chaque famille l'emporte avec elle, toujours.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. un backup sans --only produit les deux arbres ---------------------
run_capture bsng backup
assert_eq "0" "${RC}" "backup sans --only : ${OUTPUT}"

id_sys=$(latest_id system)
id_data=$(latest_id data)
assert_eq "${id_sys}" "${id_data}" "même identifiant dans les deux arbres"

# arbre system : la partie system + ses métadonnées, jamais la partie data
assert_exists "${SYSSNAPS}/${id_sys}/system/etc/motd"
assert_exists "${SYSSNAPS}/${id_sys}/manifest.env"
assert_is_dir "${SYSSNAPS}/${id_sys}/meta"
assert_eq "system" "$(sed -n 's/^PARTS=//p' "${SYSSNAPS}/${id_sys}/manifest.env")" \
	"le manifeste système annonce la seule partie system"
assert_missing "${SYSSNAPS}/${id_sys}/data"

# arbre data : la partie data + son résumé, jamais la partie system
assert_exists "${DATASNAPS}/${id_sys}/data/alice/notes.txt"
assert_exists "${DATASNAPS}/${id_sys}/manifest.env"
assert_exists "${DATASNAPS}/${id_sys}/meta/summary.env"
assert_contains "TREES=1" "$(cat -- "${DATASNAPS}/${id_sys}/meta/summary.env")" \
	"le résumé de data compte les arbres (TREES=)"
assert_eq "data" "$(sed -n 's/^PARTS=//p' "${DATASNAPS}/${id_sys}/manifest.env")" \
	"le manifeste data annonce la seule partie data"
assert_missing "${DATASNAPS}/${id_sys}/system"

# --- 2. chaque arbre a SON latest ----------------------------------------
[[ -L ${SYSSNAPS}/latest && -L ${DATASNAPS}/latest ]] || fail "un lien latest manque par arbre"
sleep 1
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup data seul : ${OUTPUT}"
id_data2=$(latest_id data)
[[ ${id_data2} != "${id_data}" ]] || fail "le second backup data doit avoir un identifiant neuf"
assert_eq "${id_data2}" "$(latest_id data)" "latest de data suit le run data"
assert_eq "${id_sys}" "$(latest_id system)" "latest de system ne bouge pas sur un run data"

# --- 3. restore --part data lit l'arbre data -----------------------------
mkdir -p -- "${TS}/restore-data"
run_capture bsng restore --snapshot "${id_sys}" --part data --to "${TS}/restore-data"
assert_eq "0" "${RC}" "restore --part data : ${OUTPUT}"
assert_eq "notes" "$(cat -- "${TS}/restore-data/alice/notes.txt")" "fichier de data restauré"
assert_missing "${TS}/restore-data/etc/motd"

# et --part system lit l'arbre system
mkdir -p -- "${TS}/restore-system"
run_capture bsng restore --snapshot "${id_sys}" --part system --to "${TS}/restore-system"
assert_eq "0" "${RC}" "restore --part system : ${OUTPUT}"
assert_eq "bienvenue" "$(cat -- "${TS}/restore-system/etc/motd")" "fichier système restauré"
assert_missing "${TS}/restore-system/alice"

# --- 4. sans --part, les deux arbres sont restaurés ----------------------
# Un identifiant présent des deux côtés n'est pas une ambiguïté à refuser :
# sans --part, la restauration est complète et traite les deux arbres.
run_capture bsng restore --snapshot "${id_sys}" --dry-run
assert_eq "0" "${RC}" "restore sans --part restaure les deux arbres : ${OUTPUT}"
assert_contains "system restore" "${OUTPUT}" "l'arbre system est restauré"
assert_contains "data restore" "${OUTPUT}" "l'arbre data est restauré"
# Une cible par arbre, et l'en-tête le dit : les arbres comme les cibles sont
# joints par « , » (l'IFS par défaut ne joint qu'avec son PREMIER caractère :
# `${tab[*]}` avec IFS=', ' rendait « a,b »).
trees_row=$(printf '%s\n' "${OUTPUT}" | sed -n 's/^INFO    trees  *//p' | head -1)
assert_eq "system, data" "${trees_row}" "l'en-tête nomme les deux arbres"
target_row=$(printf '%s\n' "${OUTPUT}" | sed -n 's/^INFO    target  *//p' | head -1)
assert_eq "/mnt/restore-system, /mnt/restore-data" "${target_row}" "l'en-tête nomme les deux cibles"

# ... et --to, lui, n'a pas de sens avec deux cibles.
run_capture bsng restore --snapshot "${id_sys}" --to "${TS}/ambigu" --mkdir
assert_eq "2" "${RC}" "--to avec les deux arbres => code usage"
assert_contains "--to cannot be used with" "${OUTPUT}" "le refus nomme l'incompatibilité"

# verify, lui, ne modifie rien : sans --part il vérifie LES DEUX arbres, et le
# dit. Restaurer les deux arbres est aussi le défaut ; ce qui reste interdit,
# c'est de leur donner une seule cible.
run_capture bsng verify --snapshot "${id_sys}" --health
assert_eq "0" "${RC}" "verify sans --part vérifie les deux arbres"
assert_contains "family: system" "${OUTPUT}" "l'arbre système est vérifié"
assert_contains "family: data" "${OUTPUT}" "l'arbre data est vérifié"

# --part all, lui, restaure les deux arbres (et lui seul lève l'ambiguïté).
run_capture bsng restore --snapshot "${id_sys}" --part all --mkdir --dry-run
assert_eq "0" "${RC}" "restore --part all : ${OUTPUT}"
assert_contains "system restore" "${OUTPUT}" "l'arbre system est restauré"
assert_contains "data restore" "${OUTPUT}" "l'arbre data est restauré"

# --- 5. list montre les deux arbres --------------------------------------
run_capture bsng list snapshots
assert_eq "0" "${RC}" "list : ${OUTPUT}"
assert_contains "FAMILY" "${OUTPUT}" "la liste porte une colonne FAMILY"
assert_contains "system" "${OUTPUT}" "arbre system listé"
assert_contains "data" "${OUTPUT}" "arbre data listé"
assert_contains "${id_sys}" "${OUTPUT}" "l'identifiant commun est listé"

run_capture bsng list snapshots --json
assert_eq "0" "${RC}" "list --json"
assert_contains '"family":"system"' "${OUTPUT}" "champ family (system) dans le JSON"
assert_contains '"family":"data"' "${OUTPUT}" "champ family (data) dans le JSON"

# --- 6. --only choisit l'arbre, sans écrire l'autre ----------------------
sleep 1
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup --only system : ${OUTPUT}"
id_meta=$(latest_id system)
[[ ! -d ${DATASNAPS}/${id_meta} ]] || fail "--only system ne doit pas écrire dans data"
# les métadonnées ne se demandent pas : elles sont là dans tous les cas
assert_is_dir "${SYSSNAPS}/${id_meta}/meta"

sleep 1
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup --only data : ${OUTPUT}"
id_spec=$(latest_id data)
[[ ! -d ${SYSSNAPS}/${id_spec} ]] || fail "--only data ne doit pas écrire dans system"
assert_exists "${DATASNAPS}/${id_spec}/meta/summary.env"

# --- 7. --only all n'est plus une partie : erreur d'usage ----------------
# Le remplacement est nommé : omettre --only. Un synonyme silencieux ferait
# croire que « all » désigne encore quelque chose.
run_capture bsng backup --only all
assert_eq "2" "${RC}" "--only all => code usage"
assert_contains "omit --only" "${OUTPUT}" "le refus nomme le remplacement"

# et meta n'est plus une partie, ni à l'écriture ni en lecture
run_capture bsng backup --only meta
assert_eq "2" "${RC}" "--only meta => code usage"
assert_contains "always collected" "${OUTPUT}" "le refus dit que meta est toujours collecté"

run_capture bsng restore --snapshot "${id_sys}" --part meta --to "${TS}/r-meta" --mkdir
assert_eq "2" "${RC}" "--part meta => code usage"

# --- un manifeste par arbre, et le compte de CET arbre ---------------------
# Constaté : les deux manifestes annonçaient le MÊME compte de fichiers — le
# total du run — et `verify` affichait donc deux fois le même chiffre, comme si
# les deux arbres portaient les mêmes données.
files_sys=$(sed -n 's/^FILES=//p' "${SYSSNAPS}/${id_sys}/manifest.env")
files_dat=$(sed -n 's/^FILES=//p' "${DATASNAPS}/${id_sys}/manifest.env")
want_sys=$(find -L "${SYSSNAPS}/${id_sys}/system" -type f 2>/dev/null | wc -l)
want_dat=$(find -L "${DATASNAPS}/${id_sys}/data" -type f 2>/dev/null | wc -l)
assert_eq "${want_sys}" "${files_sys}" "le compte system est celui de son arbre"
assert_eq "${want_dat}" "${files_dat}" "le compte data est celui de son arbre"

printf 'deux arbres : ok\n'
