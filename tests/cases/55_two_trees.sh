#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : deux arbres de snapshots — snapshots/system et snapshots/data.
#
# Un run sans --only écrit DEUX snapshots de même identifiant : le système
# (full + meta) et les données (specific + son résumé). Chacun a son manifeste,
# son lien `latest`, et se lit, se vérifie et se restaure séparément. En
# lecture, c'est --part qui choisit l'arbre ; sans --part, un identifiant
# présent des deux côtés est refusé (4) plutôt que deviné.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. un backup sans --only produit les deux arbres ---------------------
run_capture bsng backup
assert_eq "0" "${RC}" "backup sans --only : ${OUTPUT}"

id_sys=$(latest_id system)
id_data=$(latest_id data)
assert_eq "${id_sys}" "${id_data}" "même identifiant dans les deux arbres"

# arbre system : full + meta, jamais specific
assert_exists "${SYSSNAPS}/${id_sys}/full/etc/motd"
assert_exists "${SYSSNAPS}/${id_sys}/manifest.env"
assert_is_dir "${SYSSNAPS}/${id_sys}/meta"
assert_missing "${SYSSNAPS}/${id_sys}/specific"
assert_eq "full,meta" "$(sed -n 's/^PARTS=//p' "${SYSSNAPS}/${id_sys}/manifest.env")" \
	"le manifeste système annonce full + meta"

# arbre data : specific + son résumé, jamais full
assert_exists "${DATASNAPS}/${id_sys}/specific${HOME_SRC}/alice/notes.txt"
assert_exists "${DATASNAPS}/${id_sys}/manifest.env"
assert_exists "${DATASNAPS}/${id_sys}/meta/summary.env"
assert_contains "TREES=1" "$(cat -- "${DATASNAPS}/${id_sys}/meta/summary.env")" \
	"le résumé de data compte les arbres (TREES=)"
assert_missing "${DATASNAPS}/${id_sys}/full"
assert_eq "specific,meta" "$(sed -n 's/^PARTS=//p' "${DATASNAPS}/${id_sys}/manifest.env")" \
	"le manifeste data annonce specific + meta"

# --- 2. chaque arbre a SON latest ----------------------------------------
[[ -L ${SYSSNAPS}/latest && -L ${DATASNAPS}/latest ]] || fail "un lien latest manque par arbre"
sleep 1
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "backup data seul : ${OUTPUT}"
id_data2=$(latest_id data)
[[ ${id_data2} != "${id_data}" ]] || fail "le second backup data doit avoir un identifiant neuf"
assert_eq "${id_data2}" "$(latest_id data)" "latest de data suit le run data"
assert_eq "${id_sys}" "$(latest_id system)" "latest de system ne bouge pas sur un run data"

# --- 3. restore --part specific lit l'arbre data -------------------------
mkdir -p -- "${TS}/restore-data"
run_capture bsng restore --snapshot "${id_sys}" --part specific --to "${TS}/restore-data"
assert_eq "0" "${RC}" "restore --part specific : ${OUTPUT}"
assert_eq "notes" "$(cat -- "${TS}/restore-data/alice/notes.txt")" "fichier de data restauré"
assert_missing "${TS}/restore-data/etc/motd"

# et --part full lit l'arbre system
mkdir -p -- "${TS}/restore-system"
run_capture bsng restore --snapshot "${id_sys}" --part full --to "${TS}/restore-system"
assert_eq "0" "${RC}" "restore --part full : ${OUTPUT}"
assert_eq "bienvenue" "$(cat -- "${TS}/restore-system/etc/motd")" "fichier système restauré"
assert_missing "${TS}/restore-system/alice"

# --- 4. sans --part, un identifiant présent des deux côtés est refusé ----
run_capture bsng restore --snapshot "${id_sys}" --to "${TS}/ambigu" --mkdir
assert_eq "4" "${RC}" "restore sans --part sur un id des deux arbres => 4"
assert_contains "--part" "${OUTPUT}" "le refus dit d'ajouter --part"
assert_contains "both trees" "${OUTPUT}" "le refus nomme les deux arbres"

run_capture bsng verify --snapshot "${id_sys}" --health
assert_eq "4" "${RC}" "verify sans --part : même règle"

# --part all, lui, restaure les deux arbres (et lui seul lève l'ambiguïté).
run_capture bsng restore --snapshot "${id_sys}" --part all --mkdir --dry-run
assert_eq "0" "${RC}" "restore --part all : ${OUTPUT}"
assert_contains "full restore" "${OUTPUT}" "l'arbre system est restauré"
assert_contains "specific restore" "${OUTPUT}" "l'arbre data est restauré"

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
run_capture bsng backup --only full,meta
assert_eq "0" "${RC}" "backup --only full,meta : ${OUTPUT}"
id_meta=$(latest_id system)
[[ ! -d ${DATASNAPS}/${id_meta} ]] || fail "--only full,meta ne doit pas écrire dans data"

sleep 1
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "backup --only specific : ${OUTPUT}"
id_spec=$(latest_id data)
[[ ! -d ${SYSSNAPS}/${id_spec} ]] || fail "--only specific ne doit pas écrire dans system"

printf 'deux arbres : ok\n'
