#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- dry-run n'écrit rien -------------------------------------------------
run_capture bsng backup --only full,specific --dry-run
assert_eq "0" "${RC}" "backup --dry-run"
assert_contains "simulation terminée" "${OUTPUT}" "message de simulation"
[[ -d ${SNAPS} ]] || fail "le dossier snapshots doit exister après init"
n=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d | wc -l)
assert_eq "0" "${n}" "aucun snapshot créé en dry-run"
[[ ! -L ${REPO}/latest ]] || fail "aucun lien latest en dry-run"

# --- archive --------------------------------------------------------------
run_capture bsng backup --only full,specific
assert_eq "0" "${RC}" "backup réel"
id=$(latest_id)

mkdir -p -- "${TS}/out"
run_capture bsng archive --snapshot "${id}" --output "${TS}/out"
assert_eq "0" "${RC}" "archive"
assert_exists "${TS}/out/${HOST_SAFE}-${id}.tar.zst"
assert_exists "${TS}/out/${HOST_SAFE}-${id}.tar.zst.sha256"

# l'archive contient bien le snapshot
run_capture tar -tf "${TS}/out/${HOST_SAFE}-${id}.tar.zst"
assert_eq "0" "${RC}" "archive lisible"
assert_contains "${id}/full/etc/motd" "${OUTPUT}" "contenu de l'archive"

# --- pas d'écrasement sans --force ---------------------------------------
run_capture bsng archive --snapshot "${id}" --output "${TS}/out"
assert_eq "4" "${RC}" "archive existante sans --force => code 4"
run_capture bsng archive --snapshot "${id}" --output "${TS}/out" --force
assert_eq "0" "${RC}" "archive existante avec --force"

# --- push sans rclone -----------------------------------------------------
run_capture bsng push --archive "${TS}/out/${HOST_SAFE}-${id}.tar.zst" --remote "PCloud:backups"
assert_eq "3" "${RC}" "rclone absent => code 3"

printf 'dry-run/archive : ok\n'
