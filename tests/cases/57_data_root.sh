#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck disable=SC2310 # prédicats testés dans une condition : set -e n'a pas de prise sur leurs corps
# shellcheck source=../lib.sh
#
# Cas : DATA_ROOT + DATA_PATHS relatifs — validation et résolution.
#
# DATA_ROOT est la racine ABSOLUE des arbres de données ; DATA_PATHS n'en nomme
# que des entrées RELATIVES, séparées par des espaces, "." désignant la racine
# elle-même. Chaque refus nomme l'entrée fautive : « chemin invalide » ne dit
# pas quoi corriger, et « chemin inexistant » ne dit pas qu'une espace est en
# cause quand le dossier existe pourtant sur le disque.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

DR=${TS}/dataroot
mkdir -p -- "${DR}/a/sub" "${DR}/b" "${DR}/docs/2024" "${DR}/Mes Documents"
printf 'a\n' >"${DR}/a/f.txt"
printf 'sub\n' >"${DR}/a/sub/g.txt"
printf 'b\n' >"${DR}/b/f.txt"
printf 'doc\n' >"${DR}/docs/2024/x.txt"
printf 'espace\n' >"${DR}/Mes Documents/y.txt"
mkdir -p -- "${TS}/outside"
printf 'dehors\n' >"${TS}/outside/z.txt"
ln -s -- "${TS}/outside" "${DR}/lien-sortant"

bsng config set DATA_ROOT "${DR}" >/dev/null

# --- 1. des entrées relatives sont acceptées et résolues ------------------
run_capture bsng config set DATA_PATHS "a b"
assert_eq "0" "${RC}" "entrées relatives acceptées : ${OUTPUT}"
run_capture bsng config get DATA_PATHS
assert_eq "a b" "${OUTPUT}" "la clé garde la forme RELATIVE (pas de chemin absolu)"

run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup data avec deux entrées : ${OUTPUT}"
id=$(latest_id data)
assert_exists "${DATASNAPS}/${id}/data/a/f.txt"
assert_exists "${DATASNAPS}/${id}/data/b/f.txt"
assert_missing "${DATASNAPS}/${id}/data/docs"
root_recorded=$(sed -n 's/^DATA_ROOT=//p' "${DATASNAPS}/${id}/meta/root.conf")
assert_eq "${DR}" "${root_recorded}" "le snapshot enregistre SA racine dans meta/root.conf"
entries_recorded=$(sed -n 's/^DATA_PATHS=//p' "${DATASNAPS}/${id}/meta/root.conf")
assert_eq "a b" "${entries_recorded}" "le snapshot enregistre ses entrées"

# une entrée imbriquée garde son chemin relatif sous data/
run_capture bsng config set DATA_PATHS "docs/2024"
assert_eq "0" "${RC}" "entrée imbriquée acceptée : ${OUTPUT}"
sleep 1
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup data imbriqué : ${OUTPUT}"
id=$(latest_id data)
assert_exists "${DATASNAPS}/${id}/data/docs/2024/x.txt"

# "." désigne la racine elle-même : le contenu de data/ EST celui de la racine
sleep 1
bsng config set DATA_PATHS "." >/dev/null
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup data avec '.' : ${OUTPUT}"
id=$(latest_id data)
assert_exists "${DATASNAPS}/${id}/data/a/f.txt"
assert_exists "${DATASNAPS}/${id}/data/docs/2024/x.txt"

# --- 2. « ./ » et « / » final sont facultatifs ----------------------------
# Les trois écritures désignent le même chemin. Aucune n'est exigée, aucune
# n'est refusée, et l'arbre produit dans le snapshot est le même : c'est la
# preuve que la résolution est identique, pas seulement que la clé est acceptée.
for spelling in "alice" "./alice" "alice/"; do
	mkdir -p -- "${DR}/alice"
	printf 'home\n' >"${DR}/alice/f.txt"
	run_capture bsng config set DATA_PATHS "${spelling}"
	assert_eq "0" "${RC}" "entrée '${spelling}' acceptée : ${OUTPUT}"
	sleep 1
	run_capture bsng backup --only data
	assert_eq "0" "${RC}" "backup data avec '${spelling}' : ${OUTPUT}"
	id=$(latest_id data)
	assert_exists "${DATASNAPS}/${id}/data/alice/f.txt"
	assert_eq "home" "$(cat -- "${DATASNAPS}/${id}/data/alice/f.txt")" \
		"même arbre pour '${spelling}'"
	# aucun répertoire littéralement nommé « . » ou vide dans l'arbre
	assert_eq "1" "$(find "${DATASNAPS}/${id}/data" -mindepth 1 -maxdepth 1 -type d | wc -l)" \
		"une seule entrée résolue pour '${spelling}'"
done
bsng config set DATA_PATHS "." >/dev/null

# --- 3. chaque refus de validation, avec SON message ----------------------
# Le fichier est édité à la main : c'est ce qu'une configuration copiée ou
# restaurée produit, et le refus doit tomber à la lecture (3), pas au run.
refuse() {
	local key=$1 value=$2 needle=$3 label=$4
	cp -- "${CONF}" "${TS}/conf.orig"
	printf '%s="%s"\n' "${key}" "${value}" >>"${CONF}"
	# Le contrôle qui compte est celui de la COMMANDE qui touche au disque : une
	# entrée absente n'empêche pas d'inventorier, elle empêche d'écrire.
	run_capture bsng backup --only data
	cp -- "${TS}/conf.orig" "${CONF}"
	assert_eq "3" "${RC}" "${label} => code 3 (écriture refusée) : ${OUTPUT}"
	assert_contains "${needle}" "${OUTPUT}" "message de refus (${label})"
}

refuse DATA_PATHS "/etc" "DATA_PATHS entry '/etc' must be relative to DATA_ROOT" "entrée absolue"
refuse DATA_PATHS "../etc" "DATA_PATHS entry '../etc' must not contain '..'" "entrée remontante"
refuse DATA_PATHS "./../etc" "DATA_PATHS entry './../etc' must not contain '..'" "entrée remontante écrite avec ./"
refuse DATA_PATHS "absente" "DATA_PATHS entry 'absente' does not exist under DATA_ROOT" "entrée inexistante"
refuse DATA_PATHS "lien-sortant" "resolves outside DATA_ROOT" "lien sortant de la racine"
refuse DATA_PATHS "a a/sub" "overlap" "entrées imbriquées (parent et enfant)"
refuse DATA_PATHS ". a" "overlap" "'.' et une entrée : imbriquées aussi"
refuse DATA_ROOT "/" "DATA_ROOT cannot be the root /" "racine /"
refuse DATA_ROOT "${TS}/nexistepas" "DATA_ROOT does not exist: ${TS}/nexistepas" "racine absente"
refuse DATA_ROOT "relatif" "DATA_ROOT must be an absolute path" "racine relative"

# Une espace dans un nom de dossier : le refus doit le DIRE. Sans cela, on
# cherche une faute de frappe dans un chemin que le disque porte pourtant.
refuse DATA_PATHS "Mes Documents" "space-separated" "nom de dossier avec une espace"

# --- 4. `config set` refuse aussi, et nomme la clé et la valeur -----------
run_capture bsng config set DATA_PATHS "/etc"
assert_eq "2" "${RC}" "config set d'une entrée absolue => usage : ${OUTPUT}"
assert_contains "value refused for DATA_PATHS=/etc" "${OUTPUT}" "le refus nomme clé et valeur"
assert_contains "must be relative to DATA_ROOT" "${OUTPUT}" "le refus explique"

run_capture bsng config set DATA_ROOT "/"
assert_eq "2" "${RC}" "config set DATA_ROOT=/ => usage : ${OUTPUT}"
assert_contains "DATA_ROOT cannot be the root /" "${OUTPUT}" "le refus nomme la clé et la raison"

# --- 5. la configuration reste valide après tous ces refus ----------------
run_capture bsng config check
assert_eq "0" "${RC}" "configuration du bac à sable intacte : ${OUTPUT}"

# --- 6. le défaut : DATA_ROOT="/home" et DATA_PATHS="." -------------------
# Une configuration vierge — `init` sans aucune clé de données — sauvegarde tout
# /home : l'arbre data EST le contenu de /home, pas data/home/…
VDIR=${TS}/etc-vierge
mkdir -p -- "${TS}/dest-vierge"
run_capture "${BSNG_BIN}" --no-color init --config-dir "${VDIR}" \
	--destination "${TS}/dest-vierge" --transport local
assert_eq "0" "${RC}" "init vierge : ${OUTPUT}"
VIRGIN_CONF=${VDIR}/backupsystemNG.conf
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" config get DATA_ROOT
assert_eq "/home" "${OUTPUT}" "défaut de DATA_ROOT"
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" config get DATA_PATHS
assert_eq "." "${OUTPUT}" "défaut de DATA_PATHS (racine elle-même)"

# Le run correspondant, transposé à une racine factice : le /home de la machine
# n'est pas copié par un test, mais la PAIRE (racine, ".") est la même, et le
# contenu de la racine doit apparaître directement sous data/.
VROOT=${TS}/vierge-root
mkdir -p -- "${VROOT}/home/u1" "${VROOT}/home/u2" "${VROOT}/etc"
printf 'u1\n' >"${VROOT}/home/u1/f.txt"
printf 'u2\n' >"${VROOT}/home/u2/f.txt"
printf 'motd\n' >"${VROOT}/etc/motd"
export BSNG_SYSTEM_SOURCE="${VROOT}"
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" config set MIN_FREE 1M
assert_eq "0" "${RC}" "MIN_FREE du bac à sable : ${OUTPUT}"
conf_vput() {
	local key=$1 value=$2 file=$3 saved=${CONF}
	CONF=${file}
	conf_put "${key}" "${value}"
	CONF=${saved}
}
conf_vput DATA_ROOT "${VROOT}/home" "${VIRGIN_CONF}"
conf_vput DATA_PATHS "." "${VIRGIN_CONF}"
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" backup --only system,data
assert_eq "0" "${RC}" "backup sur la paire par défaut : ${OUTPUT}"
assert_eq "0" "$(grep -c 'account ' <<<"${OUTPUT}")" \
	"aucun avertissement de couverture : '.' couvre toute la racine"
case ${OUTPUT} in
*"will not be backed up at all"*) fail "aucune entrée ne manque : ${OUTPUT}" ;;
*) ;;
esac
# Le snapshot vit dans le dépôt de CETTE configuration (dest-vierge), pas dans
# celui du bac à sable.
vsnap=$(find "${TS}/dest-vierge" -type d -path '*/snapshots/data/*' 2>/dev/null | sort | head -n1)
[[ -n ${vsnap} ]] || fail "aucun snapshot data dans le dépôt de la configuration vierge"
assert_exists "${vsnap}/data/u1/f.txt"
assert_exists "${vsnap}/data/u2/f.txt"
assert_missing "${vsnap}/data/home"
assert_eq "u1" "$(cat -- "${vsnap}/data/u1/f.txt")" "le contenu de la racine est sous data/"

# --- 7. les quatre états de la clé restent distincts ----------------------
# clé absente = "." ; "." = tout DATA_ROOT ; "" = refus ; BACKUP_DATA=false =
# pas de famille data (et --only data devient une erreur).

# 7a. clé absente : le défaut s'applique
NOCONF=${TS}/conf-sans-datapaths
grep -v '^DATA_PATHS=' "${VIRGIN_CONF}" >"${NOCONF}"
run_capture "${BSNG_BIN}" --no-color --config "${NOCONF}" config get DATA_PATHS
assert_eq "." "${OUTPUT}" "clé absente => défaut '.'"
run_capture "${BSNG_BIN}" --no-color --config "${NOCONF}" config check
assert_eq "0" "${RC}" "clé absente acceptée : ${OUTPUT}"

# 7b. "." = tout DATA_ROOT (déjà prouvé en 6) ; une entrée vide, elle, est un
# refus — jamais « pas de données ».
conf_vput DATA_PATHS "" "${VIRGIN_CONF}"
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" config check
assert_eq "3" "${RC}" "DATA_PATHS vide => refus (3) : ${OUTPUT}"
assert_contains "DATA_PATHS is empty: nothing to back up." "${OUTPUT}" "première ligne du refus"
assert_contains "use \".\" to cover all of DATA_ROOT (${VROOT}/home), or set BACKUP_DATA=false to skip the data family." \
	"${OUTPUT}" "seconde ligne du refus, avec la valeur de DATA_ROOT"

# et le refus vaut aussi pour --only system : la liste sert encore à
# l'exclusion et à l'avertissement, une liste vide doit se voir une fois.
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" backup --only system
assert_eq "3" "${RC}" "--only system avec liste vide => refus (3) : ${OUTPUT}"
assert_contains "DATA_PATHS is empty: nothing to back up." "${OUTPUT}" "même refus pour --only system"

# 7c. BACKUP_DATA=false : pas de famille data, et --only data est une erreur
# — un snapshot data vide aurait l'air d'une sauvegarde.
conf_vput DATA_PATHS "." "${VIRGIN_CONF}"
conf_vput BACKUP_DATA false "${VIRGIN_CONF}"
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" config check
assert_eq "0" "${RC}" "BACKUP_DATA=false accepté : ${OUTPUT}"
before=$(find "${TS}/dest-vierge" -type d -path '*/snapshots/data/*' 2>/dev/null | wc -l)
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" backup --only data
assert_eq "2" "${RC}" "--only data avec BACKUP_DATA=false => usage : ${OUTPUT}"
assert_contains "BACKUP_DATA=false" "${OUTPUT}" "le refus nomme la clé"
assert_eq "${before}" "$(find "${TS}/dest-vierge" -type d -path '*/snapshots/data/*' 2>/dev/null | wc -l)" \
	"aucun snapshot data créé"
# un run sans --only n'écrit que le système
run_capture "${BSNG_BIN}" --no-color --config "${VIRGIN_CONF}" backup
assert_eq "0" "${RC}" "backup sans --only, data éteinte : ${OUTPUT}"
assert_contains "will not be backed up at all (BACKUP_DATA=false)" "${OUTPUT}" \
	"l'avertissement dit d'où vient l'absence de données"
assert_eq "${before}" "$(find "${TS}/dest-vierge" -type d -path '*/snapshots/data/*' 2>/dev/null | wc -l)" \
	"toujours aucun snapshot data"

printf 'data_root et data_paths : ok\n'

# --- une SOURCE absente n'empêche pas de gérer ses sauvegardes --------------
# C'est la distinction qui compte : l'existence de DATA_ROOT est un fait du
# disque, pas une propriété du fichier de configuration. Un volume débranché doit
# laisser inventorier, vérifier et élaguer ; seul l'écriture est refusée.
bsng backup --only system,data >/dev/null 2>&1 || true
cp -- "${CONF}" "${TS}/conf.avant-debranche"
sed -i "s|^DATA_ROOT=.*|DATA_ROOT=\"${TS}/volume-debranche\"|" "${CONF}"
run_capture bsng list snapshots
assert_eq "0" "${RC}" "volume débranché : list fonctionne toujours"
# prune sans terminal annule sa propre confirmation (9) : ce qui compte ici est
# qu'il ne meure pas sur DATA_ROOT. On l'éprouve donc en liste et en vérification.
run_capture bsng verify --snapshot latest --part system --health
assert_eq "0" "${RC}" "volume débranché : verify fonctionne toujours"
run_capture bsng backup --only data
assert_eq "3" "${RC}" "volume débranché : l'écriture est refusée"
assert_contains "DATA_ROOT does not exist" "${OUTPUT}" "le refus nomme la racine"
cp -- "${TS}/conf.avant-debranche" "${CONF}"

printf 'racines : ok\n'
