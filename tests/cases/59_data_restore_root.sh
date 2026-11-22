#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : la restauration d'un snapshot data retrouve sa racine.
#
# Un snapshot data range ses arbres sous leur chemin RELATIF (data/<rel>) et
# enregistre sa racine dans meta/root.conf. La destination d'une restauration
# se déduit donc de LUI — pas de la configuration courante, qui peut avoir
# changé de DATA_ROOT depuis. --to reste prioritaire. Sans meta/root.conf,
# refus : deviner /home poserait les données au mauvais endroit.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Une racine de données à part, pour pouvoir la supprimer et la voir renaître.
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

# --- 1. la configuration change : la destination reste celle du snapshot ---
# C'est le piège que la racine enregistrée évite : la machine lit une autre
# racine, et la restauration doit pourtant retrouver la sienne.
mkdir -p -- "${TS}/autre-racine"
conf_put DATA_ROOT "${TS}/autre-racine"
conf_put DATA_PATHS "."

rm -rf -- "${SRC_ROOT}"
run_capture bsng restore --snapshot "${id}" --part data --mkdir
assert_eq "0" "${RC}" "restauration sans --to vers la racine du snapshot : ${OUTPUT}"
assert_eq "a" "$(cat -- "${SRC_ROOT}/alice/notes.txt")" "alice restauré sous <data_root>/alice"
assert_eq "b" "$(cat -- "${SRC_ROOT}/bob/notes.txt")" "bob restauré sous <data_root>/bob"

# --- 2. --to reste prioritaire --------------------------------------------
rm -rf -- "${SRC_ROOT}"
run_capture bsng restore --snapshot "${id}" --part data --source "${SRC_ROOT}/alice" \
	--to "${TS}/ailleurs" --mkdir
assert_eq "0" "${RC}" "restauration avec --to et --source : ${OUTPUT}"
assert_eq "a" "$(cat -- "${TS}/ailleurs/notes.txt")" "--to l'emporte sur la racine du snapshot"
assert_missing "${SRC_ROOT}/alice/notes.txt"

# --- 3. sans meta/root.conf : refus, même avec --to -----------------------
# Le fichier est retiré du snapshot : c'est l'état d'un snapshot ancien.
rm -f -- "${DATASNAPS}/${id}/meta/root.conf"
run_capture bsng restore --snapshot "${id}" --part data --to "${TS}/devine" --mkdir
assert_eq "4" "${RC}" "snapshot sans racine enregistrée => refus (4) : ${OUTPUT}"
assert_contains "root.conf" "${OUTPUT}" "le refus nomme le fichier manquant"
assert_contains "refusing to guess" "${OUTPUT}" "le refus dit pourquoi il ne devine pas"
assert_missing "${TS}/devine/alice"

printf 'restauration data par sa racine : ok\n'
