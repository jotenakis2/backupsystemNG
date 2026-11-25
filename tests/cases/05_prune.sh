#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Snapshots factices : seuls les noms comptent pour le calcul de rétention.
mkdir -p -- "${SNAPS}" "${SYSSNAPS}" "${DATASNAPS}"
for id in \
	2026-01-15T02-00-00Z \
	2026-02-03T02-00-00Z \
	2026-02-10T02-00-00Z \
	2026-02-17T02-00-00Z \
	2026-03-02T02-00-00Z \
	2026-03-09T02-00-00Z \
	2026-03-16T02-00-00Z \
	2026-03-23T02-00-00Z; do
	mkdir -p -- "${SYSSNAPS}/${id}/system"
	printf 'SCHEMA=1\nSNAPSHOT_ID=%s\nSTATUS=success\nPARTS=system\n' "${id}" >"${SYSSNAPS}/${id}/manifest.env"
done
ln -sfn -- "2026-03-23T02-00-00Z" "${SYSSNAPS}/latest"

# --- simulation ----------------------------------------------------------
run_capture bsng prune --keep-system-last 1 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --dry-run --yes
assert_eq "0" "${RC}" "prune --dry-run"
assert_contains "to delete" "${OUTPUT}" "liste des victimes"
assert_exists "${SYSSNAPS}/2026-01-15T02-00-00Z"

# --- élagage réel ---------------------------------------------------------
run_capture bsng prune --keep-system-last 2 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --yes
assert_eq "0" "${RC}" "prune réel"
assert_exists "${SYSSNAPS}/2026-03-23T02-00-00Z"
assert_exists "${SYSSNAPS}/2026-03-16T02-00-00Z"
assert_missing "${SYSSNAPS}/2026-01-15T02-00-00Z"
assert_missing "${SYSSNAPS}/2026-02-03T02-00-00Z"
# Le chrono d'avancement s'efface quand la phase finit ; la DURÉE reste dans le
# bilan — seule trace après coup de ce que la passe a coûté.
case ${OUTPUT} in
*"prune finished"*"· "[0-9]*"s"* | *"prune finished"*"· "[0-9]*"m"*) ;;
*) fail "le bilan de prune ne porte pas sa durée : ${OUTPUT}" ;;
esac

# --- latest toujours valide ----------------------------------------------
assert_eq "2026-03-23T02-00-00Z" "$(latest_id)" "latest conservé"

# --- refus sans confirmation en mode non interactif ----------------------
mkdir -p -- "${SYSSNAPS}/2026-04-01T02-00-00Z/system"
ln -sfn -- "2026-04-01T02-00-00Z" "${SYSSNAPS}/latest"
run_capture bsng prune --keep-system-last 1 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 </dev/null
assert_eq "9" "${RC}" "sans --yes en non interactif => annulé (9)"

# --- journaux orphelins purgés, journaux conservés intacts ----------------
LOGS="${DEST}/.backupsystem/logs"
mkdir -p -- "${LOGS}"
printf 'run conservé\n' >"${LOGS}/2026-03-23T02-00-00Z.log"
printf 'rsync conservé\n' >"${LOGS}/2026-03-23T02-00-00Z.rsync.log"
printf 'snapshot disparu\n' >"${LOGS}/2026-01-01T00-00-00Z.log"
printf 'snapshot disparu\n' >"${LOGS}/2026-01-01T00-00-00Z.rsync.log"

run_capture bsng prune --keep-system-last 2 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --dry-run --yes
assert_eq "0" "${RC}" "prune --dry-run avec journaux"
assert_contains "orphan log" "${OUTPUT}" "journaux orphelins annoncés"
assert_exists "${LOGS}/2026-01-01T00-00-00Z.log"

run_capture bsng prune --keep-system-last 2 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --yes
assert_eq "0" "${RC}" "prune réel avec journaux"
assert_missing "${LOGS}/2026-01-01T00-00-00Z.log"
assert_missing "${LOGS}/2026-01-01T00-00-00Z.rsync.log"
assert_exists "${LOGS}/2026-03-23T02-00-00Z.log"
assert_exists "${LOGS}/2026-03-23T02-00-00Z.rsync.log"

printf 'prune : ok\n'
