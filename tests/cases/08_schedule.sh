#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
UNITS=${TS}/units

# --- show : aperçu sans rien installer -----------------------------------
run_capture bsng schedule show --unit-dir "${UNITS}"
assert_eq "0" "${RC}" "schedule show"
assert_contains "backupsystem-backup.service" "${OUTPUT}" "service de sauvegarde"
assert_contains "OnCalendar=*-*-* 02:00:00" "${OUTPUT}" "planification par défaut"
assert_contains "ExecStart=" "${OUTPUT}" "commande exécutée"
assert_contains "Unit=backupsystem-backup.service" "${OUTPUT}" "lien timer → service"
assert_missing "${UNITS}"

# --- install (fichiers seulement) ---------------------------------------
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl --daily 03:30
assert_eq "0" "${RC}" "schedule install"
assert_exists "${UNITS}/backupsystem-backup.service"
assert_exists "${UNITS}/backupsystem-backup.timer"
assert_exists "${UNITS}/backupsystem-prune.service"
assert_exists "${UNITS}/backupsystem-prune.timer"
assert_contains "OnCalendar=*-*-* 03:30:00" "$(cat "${UNITS}/backupsystem-backup.timer")" "heure personnalisée"
assert_contains "prune --yes --quiet" "$(cat "${UNITS}/backupsystem-prune.service")" "commande d'élagage"

# le service référence la configuration utilisée
assert_contains "--config" "$(cat "${UNITS}/backupsystem-backup.service")" "configuration référencée"

# les unités générées sont syntaxiquement valides pour systemd
if command -v systemd-analyze >/dev/null 2>&1; then
	run_capture systemd-analyze verify "${UNITS}/backupsystem-backup.service" "${UNITS}/backupsystem-backup.timer" "${UNITS}/backupsystem-prune.service" "${UNITS}/backupsystem-prune.timer"
	assert_eq "0" "${RC}" "unités valides pour systemd"
fi

# --- --calendar remplace --daily ----------------------------------------
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl --calendar "Mon,Thu *-*-* 05:15"
assert_eq "0" "${RC}" "schedule install --calendar"
assert_contains "OnCalendar=Mon,Thu *-*-* 05:15" "$(cat "${UNITS}/backupsystem-backup.timer")" "calendrier personnalisé"

# --- --no-prune retire l'élagage ----------------------------------------
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl --no-prune
assert_eq "0" "${RC}" "schedule install --no-prune"
assert_missing "${UNITS}/backupsystem-prune.timer"
assert_missing "${UNITS}/backupsystem-prune.service"
assert_exists "${UNITS}/backupsystem-backup.timer"

# --- validations ---------------------------------------------------------
run_capture bsng schedule show --daily "25:00"
assert_eq "2" "${RC}" "heure invalide => usage"
assert_contains "HH:MM" "${OUTPUT}" "message d'heure"

run_capture bsng schedule show --random-delay "quinze minutes"
assert_eq "2" "${RC}" "délai invalide => usage"

if command -v systemd-analyze >/dev/null 2>&1; then
	run_capture bsng schedule show --calendar "n'importe quoi"
	assert_eq "2" "${RC}" "calendrier invalide => usage"
	assert_contains "invalid" "${OUTPUT}" "message de calendrier"
fi

# --- status et remove ----------------------------------------------------
run_capture bsng schedule status --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "schedule status"
assert_contains "backupsystem-backup.timer" "${OUTPUT}" "timer listé"

run_capture bsng schedule remove --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "schedule remove"
assert_missing "${UNITS}/backupsystem-backup.timer"
assert_missing "${UNITS}/backupsystem-prune.timer"

run_capture bsng schedule status --unit-dir "${UNITS}" --no-systemctl
assert_contains "no unit installed" "${OUTPUT}" "plus d'unité installée"

printf 'schedule : ok\n'
