#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : où va une restauration data.
#
# Un snapshot data range ses arbres sous leur chemin RELATIF (data/<rel>) et
# enregistre la racine de la sauvegarde dans meta/root.conf. Cette racine dit
# d'où viennent les chemins, PAS où les reposer : sans --to ni --in-place, la
# restauration est une IMAGE et va dans RESTORE_DIR_DATA. Poser les données sur
# la racine enregistrée écrivait dans l'arbre VIVANT sans l'annoncer — refusé
# tant que cette racine est une source configurée, accepté en silence dès que
# la configuration lit ailleurs.
# --in-place rend le chemin d'origine, --to choisit librement. Sans
# meta/root.conf, refus (4) : les entrées du snapshot sont relatives, deviner
# /home poserait les données au mauvais endroit.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Une racine de données à part : --in-place doit y revenir, la cible par défaut
# doit l'ignorer.
SRC_ROOT=${TS}/data-root
mkdir -p -- "${SRC_ROOT}/alice" "${SRC_ROOT}/bob"
printf 'a\n' >"${SRC_ROOT}/alice/notes.txt"
printf 'b\n' >"${SRC_ROOT}/bob/notes.txt"

bsng config set DATA_ROOT "${SRC_ROOT}" >/dev/null
bsng config set DATA_PATHS "alice bob" >/dev/null

run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup data : ${OUTPUT}"
id=$(latest_id data)
assert_exists "${DATASNAPS}/${id}/data/alice/notes.txt"
assert_exists "${DATASNAPS}/${id}/data/bob/notes.txt"
assert_contains "DATA_ROOT=${SRC_ROOT}" "$(cat -- "${DATASNAPS}/${id}/meta/root.conf")" \
	"la racine est écrite dans le snapshot"

# --- 1. --in-place : le chemin d'origine, demandé explicitement -----------
run_capture bsng restore --snapshot "${id}" --part data --in-place
assert_eq "0" "${RC}" "restauration en place : ${OUTPUT}"
assert_eq "a" "$(cat -- "${SRC_ROOT}/alice/notes.txt")" "--in-place : alice à son chemin d'origine"
assert_eq "b" "$(cat -- "${SRC_ROOT}/bob/notes.txt")" "--in-place : bob à son chemin d'origine"

# --- 2. sans --to ni --in-place : une IMAGE, dans RESTORE_DIR_DATA --------
# C'est le piège que la racine enregistrée ne couvre pas : la machine lit une
# autre racine, et la restauration doit pourtant NE PAS écrire dans celle du
# snapshot. Le défaut est un répertoire de restauration, jamais l'arbre vivant.
mkdir -p -- "${TS}/autre-racine"
conf_put DATA_ROOT "${TS}/autre-racine"
conf_put DATA_PATHS "."
IMG=${TS}/restore-image
mkdir -p -- "${IMG}"
bsng config set RESTORE_DIR_DATA "${IMG}" >/dev/null

rm -rf -- "${SRC_ROOT}"
run_capture bsng restore --snapshot "${id}" --part data
assert_eq "0" "${RC}" "restauration sans --to : ${OUTPUT}"
assert_eq "a" "$(cat -- "${IMG}/alice/notes.txt")" "l'image reçoit alice sous RESTORE_DIR_DATA"
assert_eq "b" "$(cat -- "${IMG}/bob/notes.txt")" "l'image reçoit bob sous RESTORE_DIR_DATA"
# La preuve du contrat : la racine enregistrée n'a pas été réécrite.
assert_missing "${SRC_ROOT}/alice/notes.txt"

# --- 3. --to reste prioritaire et littéral -------------------------------
run_capture bsng restore --snapshot "${id}" --part data --source "${SRC_ROOT}/alice" \
	--to "${TS}/ailleurs" --mkdir
assert_eq "0" "${RC}" "restauration avec --to et --source : ${OUTPUT}"
assert_eq "a" "$(cat -- "${TS}/ailleurs/notes.txt")" "--to l'emporte sur RESTORE_DIR_DATA"
assert_missing "${SRC_ROOT}/alice/notes.txt"

# --- 3b. --source ne s'applique qu'à --part data -------------------------
# L'ignorer en silence serait le pire des cas : on croirait avoir restreint la
# restauration alors que tout serait revenu. C'est donc un refus d'usage, et il
# vaut aussi pour « --part all » (deux arbres) et pour l'absence de --part.
run_capture bsng restore --snapshot "${id}" --part system --source "${SRC_ROOT}/alice" \
	--to "${TS}/refus-system" --mkdir
assert_eq "2" "${RC}" "--part system + --source : refus d'usage attendu : ${OUTPUT}"
assert_contains "only applies to --part data" "${OUTPUT}" "le refus dit pourquoi"
assert_missing "${TS}/refus-system"

run_capture bsng restore --snapshot "${id}" --part all --source "${SRC_ROOT}/alice" \
	--to "${TS}/refus-all" --mkdir
assert_eq "2" "${RC}" "--part all + --source : refus d'usage attendu : ${OUTPUT}"

run_capture bsng restore --snapshot "${id}" --source "${SRC_ROOT}/alice" \
	--to "${TS}/refus-sans-part" --mkdir
assert_eq "2" "${RC}" "sans --part, --source est refusé aussi : ${OUTPUT}"

# --- 4. sans meta/root.conf : refus, même avec --to -----------------------
# Le fichier est retiré du snapshot : c'est l'état d'un snapshot ancien.
rm -f -- "${DATASNAPS}/${id}/meta/root.conf"
run_capture bsng restore --snapshot "${id}" --part data --to "${TS}/devine" --mkdir
assert_eq "4" "${RC}" "snapshot sans racine enregistrée => refus (4) : ${OUTPUT}"
assert_contains "root.conf" "${OUTPUT}" "le refus nomme le fichier manquant"
assert_contains "refusing to guess" "${OUTPUT}" "le refus dit pourquoi il ne devine pas"
assert_missing "${TS}/devine/alice"

printf 'restauration data : cible par défaut, --in-place, --to : ok\n'
