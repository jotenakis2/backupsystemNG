#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

run_capture bsng backup --only full,specific
assert_eq "0" "${RC}" "backup de référence"
assert_exists "${SYSSNAPS}/latest"

# --- suppression de la partie spécifique ---------------------------------
run_capture bsng delete specific --yes
assert_eq "0" "${RC}" "delete specific"
id=$(latest_id)
assert_missing "${DATASNAPS}/${id}/specific"
assert_exists "${SYSSNAPS}/${id}/full/etc/motd"

# --- suppression des logs -------------------------------------------------
run_capture bsng delete logs --yes
assert_eq "0" "${RC}" "delete logs"
n=$(find "${DEST}/.backupsystem/logs" -mindepth 1 | wc -l)
assert_eq "0" "${n}" "logs vidés"

# --- suppression des sauvegardes -----------------------------------------
run_capture bsng delete backups --yes
assert_eq "0" "${RC}" "delete backups"
assert_missing "${REPO}"

# --- la configuration n'est pas touchée par delete backups ---------------
assert_exists "${CONF}"

# --- refus non interactif -------------------------------------------------
run_capture bsng delete config </dev/null
assert_eq "9" "${RC}" "suppression sans --yes => annulé (9)"
assert_exists "${CONF}"

# --- suppression de la configuration -------------------------------------
run_capture bsng delete config --yes
assert_eq "0" "${RC}" "delete config"
assert_missing "${CONF}"

printf 'delete : ok\n'
