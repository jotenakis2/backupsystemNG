#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : LOG_GROUP rend les journaux lisibles par un groupe.
#
# Sans la clé, rien ne change (600, propriétaire du run). Avec la clé, le
# journal du run et sa copie dans le snapshot passent en 640 avec le groupe
# demandé, et le répertoire des journaux en 2750 (setgid) pour que les fichiers
# créés ensuite héritent du groupe.
#
# Le groupe choisi est un groupe secondaire de l'utilisateur qui fait tourner les
# tests : un chgrp vers un groupe dont on n'est pas membre échouerait, et un
# groupe système rendrait le cas infaisable sans root.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# groupe secondaire si possible, sinon le groupe principal
group=$(id -Gn | tr ' ' '\n' | sed -n '2p')
[[ -n ${group} ]] || group=$(id -gn)

LOG_DIR="${DEST}/.backupsystem/logs"

# --- 1. sans clé : comportement d'origine ------------------------------------
"${BSNG_BIN}" --no-color --config "${CONF}" backup --only specific >/dev/null
plain=$(find "${LOG_DIR}" -name '*.log' | head -1)
assert_exists "${plain}"
assert_eq "600" "$(stat -c %a "${plain}")" "journal sans LOG_GROUP : mode 600 attendu"

# --- 2. groupe inconnu : configuration refusée --------------------------------
"${BSNG_BIN}" --no-color --config "${CONF}" config set LOG_GROUP "groupe-inexistant-xyz" >/dev/null
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" config check
assert_eq "3" "${RC}" "groupe inconnu : code 3 attendu"
assert_contains "groupe inconnu" "${OUTPUT}" "groupe inconnu : message attendu"

# --- 3. groupe valide : journaux partagés ------------------------------------
"${BSNG_BIN}" --no-color --config "${CONF}" config set LOG_GROUP "${group}" >/dev/null
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" config check
assert_eq "0" "${RC}" "configuration valide attendue : ${OUTPUT}"

sleep 1   # identifiant de snapshot distinct (précision à la seconde)
"${BSNG_BIN}" --no-color --config "${CONF}" backup --only specific >/dev/null

newlog=$(find "${LOG_DIR}" -name '*.log' -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)
[[ ${newlog} != "${plain}" ]] || fail "second backup : aucun journal neuf"
assert_eq "640" "$(stat -c %a "${newlog}")" "journal avec LOG_GROUP : mode 640 attendu"
assert_eq "${group}" "$(stat -c %G "${newlog}")" "journal avec LOG_GROUP : groupe attendu"
assert_eq "2750" "$(stat -c %a "${LOG_DIR}")" "répertoire des journaux : 2750 attendu"
assert_eq "${group}" "$(stat -c %G "${LOG_DIR}")" "répertoire des journaux : groupe attendu"

snap=$(find "${DEST}" -mindepth 3 -maxdepth 3 -type d -path '*/snapshots/*' -printf '%T@ %p/\n' | sort -rn | head -1 | cut -d' ' -f2-)
copy="${snap}logs/backup.log"
assert_exists "${copy}"
assert_eq "640" "$(stat -c %a "${copy}")" "copie dans le snapshot : mode 640 attendu"
assert_eq "${group}" "$(stat -c %G "${copy}")" "copie dans le snapshot : groupe attendu"

# --- 4. retour à vide : les journaux suivants redeviennent privés -------------
"${BSNG_BIN}" --no-color --config "${CONF}" config set LOG_GROUP "" >/dev/null
sleep 1
"${BSNG_BIN}" --no-color --config "${CONF}" backup --only specific >/dev/null
privatelog=$(find "${LOG_DIR}" -name '*.log' -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)
assert_eq "600" "$(stat -c %a "${privatelog}")" "LOG_GROUP vidé : mode 600 attendu"
