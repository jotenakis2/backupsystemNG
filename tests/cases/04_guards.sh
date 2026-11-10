#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- destination non initialisée -----------------------------------------
mkdir -p -- "${TS}/vide"
bsng config set DESTINATION "${TS}/vide" >/dev/null
run_capture bsng backup --only full
assert_eq "4" "${RC}" "destination non initialisée => code 4"
assert_contains "non initialisée" "${OUTPUT}" "message explicite"
bsng config set DESTINATION "${DEST}" >/dev/null

# --- source absente : rien ne doit être supprimé -------------------------
run_capture bsng backup --only full
assert_eq "0" "${RC}" "backup de référence"
ref_id=$(latest_id)

bsng config set SOURCES "${TS}/inexistant" >/dev/null
run_capture bsng backup --only specific
assert_eq "4" "${RC}" "source absente => code 4"
assert_contains "dossier source absent" "${OUTPUT}" "message source absente"
assert_exists "${SNAPS}/${ref_id}/full/etc/motd"
assert_eq "${ref_id}" "$(latest_id)" "latest ne doit pas bouger"
bsng config set SOURCES "${HOME_SRC}" >/dev/null

# --- espace libre insuffisant --------------------------------------------
bsng config set MIN_FREE "9000T" >/dev/null
run_capture bsng backup --only full
assert_eq "4" "${RC}" "espace insuffisant => code 4"
assert_contains "espace libre insuffisant" "${OUTPUT}" "message espace"
bsng config set MIN_FREE "1M" >/dev/null

# --- verrou ---------------------------------------------------------------
mkdir -p -- "${DEST}/.backupsystem"
(
	exec 9>"${DEST}/.backupsystem/lock"
	flock 9
	sleep 4
) &
holder=$!
sleep 0.3
run_capture bsng backup --only full
assert_eq "8" "${RC}" "verrou occupé => code 8"
kill "${holder}" 2>/dev/null || true
wait "${holder}" 2>/dev/null || true

# --- montage requis -------------------------------------------------------
target=$(findmnt -n -o TARGET -T "${DEST}" 2>/dev/null) || target=""
if [[ ${target} == "/" ]]; then
	bsng config set REQUIRE_MOUNTPOINT "true" >/dev/null
	run_capture bsng backup --only full
	assert_eq "4" "${RC}" "montage absent => code 4"
	assert_contains "montage absent" "${OUTPUT}" "message montage"
	bsng config set REQUIRE_MOUNTPOINT "false" >/dev/null
fi

# --- chevauchement destination/source ------------------------------------
bsng config set SOURCES "${DEST}" >/dev/null
run_capture bsng backup --only specific
assert_eq "4" "${RC}" "destination dans la source => code 4"
assert_contains "récursion" "${OUTPUT}" "message récursion"

printf 'garde-fous : ok\n'
