#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : les arbres de DATA_PATHS ne sont copiés qu'une fois.
#
# Quand un chemin de données couvre un chemin déjà contenu dans la racine système,
# la partie complète l'exclut — sinon le même arbre serait stocké deux fois.
# L'exclusion est calculée par le code, pas tenue à la main dans une liste, et
# elle vaut sans exception : `backup --only system` ne sauvegarde pas ces arbres
# non plus, et le dit (avertissement + manifeste) au lieu de le faire en silence.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# le home du bac à sable est déplacé sous la racine complète, et devient la
# racine des données : "." désigne cette racine elle-même.
home_in_root="${ROOT_SRC}/home"
mkdir -p -- "${home_in_root}/alice/docs"
printf 'notes\n' >"${home_in_root}/alice/notes.txt"
printf 'doc\n' >"${home_in_root}/alice/docs/a.txt"
bsng config set DATA_ROOT "${home_in_root}" >/dev/null
bsng config set DATA_PATHS "." >/dev/null

# --- 1. les deux parties : /home exclu du transfert complet ----------------
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup system+data : ${OUTPUT}"

snap="${SYSSNAPS}/$(latest_id)"
dsnap="${DATASNAPS}/$(latest_id)"
journal=$(find "${DEST}/.backupsystem/logs" -name '*.rsync.log' -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)
# Motif ANCRÉ à la racine du transfert, et portant sur le répertoire lui-même :
# /home n'a rien à faire dans l'arbre système, pas même vide.
assert_contains "--exclude=/home" "$(cat "${journal}")" "exclusion calculée dans l'argv rsync"
assert_contains "hiding directory home" "$(cat "${journal}")" "le home est réellement écarté"
assert_contains "SYSTEM_EXCLUDES=data" "$(cat "${snap}/manifest.env")" "décision inscrite au manifeste"
assert_eq "0" "$(find "${snap}/system/home" -type f 2>/dev/null | wc -l)" "aucun fichier du home dupliqué dans system"
assert_exists "${dsnap}/data/alice/notes.txt"

# --- 2. partie complète seule : exclusion maintenue, et avertissement -------
# Règle sans exception : `system` ne copie jamais les arbres de DATA_PATHS. Le
# risque (rien de sauvegardé pour /home) est dit, pas contourné en silence.
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup system seul : ${OUTPUT}"
snap2="${SYSSNAPS}/$(latest_id)"
journal2=$(find "${DEST}/.backupsystem/logs" -name '*.rsync.log' -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)
assert_contains "--exclude=/home" "$(cat "${journal2}")" "exclusion maintenue même sans partie spécifique"
assert_contains "will not be backed up at all" "${OUTPUT}" "avertissement explicite"
assert_contains "WARNINGS=" "$(cat "${snap2}/manifest.env")" "avertissement inscrit au manifeste"
assert_eq "0" "$(find "${snap2}/system/home" -type f 2>/dev/null | wc -l)" "aucun fichier du home dans system"

# --- 3. la restauration prévient que la partie complète est complémentaire -
run_capture bsng restore --snapshot "$(basename "${snap}")" --part system --to "${TS}/restore" --mkdir
assert_eq "0" "${RC}" "restauration de la partie complète : ${OUTPUT}"
assert_contains "also restore --part data" "${OUTPUT}" "avertissement de complémentarité"
