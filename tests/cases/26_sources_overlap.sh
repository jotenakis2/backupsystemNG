#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : les arbres de SOURCES ne sont copiés qu'une fois.
#
# Quand une source spécifique couvre un chemin déjà contenu dans FULL_SOURCE,
# la partie complète l'exclut — sinon le même arbre serait stocké deux fois.
# L'exclusion est calculée par le code, pas tenue à la main dans une liste, et
# elle vaut sans exception : `backup --only full` ne sauvegarde pas ces arbres
# non plus, et le dit (avertissement + manifeste) au lieu de le faire en silence.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# le home du bac à sable est déplacé sous la racine complète
home_in_root="${ROOT_SRC}/home"
mkdir -p -- "${home_in_root}/alice/docs"
printf 'notes\n' >"${home_in_root}/alice/notes.txt"
printf 'doc\n' >"${home_in_root}/alice/docs/a.txt"
bsng config set SOURCES "${home_in_root}" >/dev/null

# --- 1. les deux parties : /home exclu du transfert complet ----------------
run_capture bsng backup --only full,specific
assert_eq "0" "${RC}" "backup full+specific : ${OUTPUT}"

snap="${SYSSNAPS}/$(latest_id)"
dsnap="${DATASNAPS}/$(latest_id)"
journal=$(find "${DEST}/.backupsystem/logs" -name '*.rsync.log' -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)
# le journal échappe le joker pour rester copiable : --exclude=/home/\*
assert_contains "--exclude=/home/\*" "$(cat "${journal}")" "exclusion calculée dans l'argv rsync"
assert_contains "hiding directory home/alice" "$(cat "${journal}")" "le home est réellement écarté"
assert_contains "FULL_EXCLUDES=specific" "$(cat "${snap}/manifest.env")" "décision inscrite au manifeste"
assert_eq "0" "$(find "${snap}/full/home" -type f 2>/dev/null | wc -l)" "aucun fichier du home dupliqué dans full"
assert_exists "${dsnap}/specific${home_in_root}/alice/notes.txt"

# --- 2. partie complète seule : exclusion maintenue, et avertissement -------
# Règle sans exception : `full` ne copie jamais les arbres de SOURCES. Le
# risque (rien de sauvegardé pour /home) est dit, pas contourné en silence.
run_capture bsng backup --only full
assert_eq "0" "${RC}" "backup full seul : ${OUTPUT}"
snap2="${SYSSNAPS}/$(latest_id)"
journal2=$(find "${DEST}/.backupsystem/logs" -name '*.rsync.log' -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)
assert_contains "--exclude=/home/\\*" "$(cat "${journal2}")" "exclusion maintenue même sans partie spécifique"
assert_contains "will not be backed up at all" "${OUTPUT}" "avertissement explicite"
assert_contains "WARNINGS=" "$(cat "${snap2}/manifest.env")" "avertissement inscrit au manifeste"
assert_eq "0" "$(find "${snap2}/full/home" -type f 2>/dev/null | wc -l)" "aucun fichier du home dans full"

# --- 3. la restauration prévient que la partie complète est complémentaire -
run_capture bsng restore --snapshot "$(basename "${snap}")" --part full --to "${TS}/restore" --mkdir
assert_eq "0" "${RC}" "restauration de la partie complète : ${OUTPUT}"
assert_contains "also restore --part specific" "${OUTPUT}" "avertissement de complémentarité"
