#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# --- init crée tout -------------------------------------------------------
sandbox_init
assert_exists "${CONF}"
assert_exists "${CFG_DIR}/exclude-system.txt"
assert_exists "${CFG_DIR}/exclude-data.txt"
assert_exists "${DEST}/.backupsystem/identity.json"
assert_is_dir "${SNAPS}"

# --- init est idempotent --------------------------------------------------
run_capture "${BSNG_BIN}" --no-color init --config-dir "${CFG_DIR}"
assert_eq "0" "${RC}" "second init doit réussir"
assert_contains "keeping existing" "${OUTPUT}" "second init ne doit pas écraser"

# --- config show/check/get ------------------------------------------------
run_capture bsng config check
assert_eq "0" "${RC}" "config check"
assert_contains "status" "${OUTPUT}" "config check annonce un statut"
assert_contains "valid" "${OUTPUT}" "message de succès"

run_capture bsng config get DESTINATION
assert_eq "${DEST}" "${OUTPUT}" "config get"

# --- config set + relecture ----------------------------------------------
bsng config set MIN_FREE "2GiB" >/dev/null
run_capture bsng config get MIN_FREE
assert_eq "2GiB" "${OUTPUT}" "valeur modifiée"

# --- config invalide ------------------------------------------------------
printf 'CLE_INCONNUE="x"\n' >>"${CONF}"
run_capture bsng config check
assert_eq "3" "${RC}" "clé inconnue => code 3"
printf 'ligne invalide\n' >>"${CONF}"
run_capture bsng config check
assert_eq "3" "${RC}" "ligne invalide => code 3"

# --- ancienne clé obsolète : acceptée, avertissement seulement ------------
sed -i '/CLE_INCONNUE/d;/ligne invalide/d' "${CONF}"
printf 'REQUIRE_MOUNTPOINT="true"\n' >>"${CONF}"
run_capture bsng config check
assert_eq "0" "${RC}" "clé obsolète acceptée"
assert_contains "deprecated" "${OUTPUT}" "avertissement de dépréciation"

# --- doctor --------------------------------------------------------------
sed -i '/REQUIRE_MOUNTPOINT/d' "${CONF}"
run_capture bsng doctor
assert_eq "0" "${RC}" "doctor doit être vert"

# --- options rsync : -a ne relève plus de la configuration ----------------
# Le code pose -a (sans lui --delete refuse de démarrer). Une valeur qui ne
# porte que des options supplémentaires doit donc être acceptée telle quelle.
cp -- "${CONF}" "${TS}/conf.bak"
sed -i 's/^RSYNC_ARGS_SYSTEM=.*/RSYNC_ARGS_SYSTEM="-H"/' "${CONF}"
run_capture bsng config check
assert_eq "0" "${RC}" "options supplémentaires seules : configuration acceptée"
assert_eq "-H" "$(bsng config get RSYNC_ARGS_SYSTEM)" "valeur conservée telle quelle"
cp -- "${TS}/conf.bak" "${CONF}"

printf 'init/config : ok\n'
