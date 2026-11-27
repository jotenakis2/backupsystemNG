#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Calendriers nommés de `schedule install`, et simulation sans effet.
#
# La configuration porte un calendrier par travail et par famille, et un
# calendrier VIDE veut dire « pas de minuterie pour ce travail ». La ligne de
# commande ne savait pas le dire pour la sauvegarde ni pour un élagage d'UNE
# famille : --prune-calendar écrasait les deux, --no-prune les deux aussi. La
# TUI ne pouvait donc pas répondre « je n'en veux pas » quand le fichier en
# portait un. Et `--dry-run` écrivait bien rien, mais activait les minuteries.
sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

units="${TS}/units"

# --- 1. la simulation ne touche à rien -------------------------------------
run_capture bsng schedule install --dry-run --unit-dir "${units}"
assert_eq "0" "${RC}" "install --dry-run"
assert_contains "schedule (dry run)" "${OUTPUT}" "le bilan dit que rien n'a été posé"
assert_contains "nothing enabled (--dry-run)" "${OUTPUT}" "aucune activation"
assert_eq "" "$(ls -A "${units}" 2>/dev/null || true)" "aucune unité écrite"

# --- 2. un calendrier nommé, vide, retire CETTE unité ----------------------
run_capture bsng schedule install --dry-run --unit-dir "${units}" --backup-calendar-data ""
assert_eq "0" "${RC}" "calendrier data vidé"
assert_contains "not installed (--backup-calendar-data is empty)" "${OUTPUT}" \
	"le bloc nomme le drapeau, pas la clé du fichier"
assert_contains "backup system" "${OUTPUT}" "l'autre famille reste planifiée"

run_capture bsng schedule install --dry-run --unit-dir "${units}" --prune-calendar-system ""
assert_contains "not installed (--prune-calendar-system is empty)" "${OUTPUT}" \
	"élagage système retiré seul"

# --- 3. installation réelle : l'unité retirée ne réapparaît pas -----------
run_capture bsng schedule install --unit-dir "${units}" --no-systemctl --backup-calendar-data ""
assert_eq "0" "${RC}" "installation avec l'unité data retirée"
assert_missing "${units}/backupsystem-backup-data.timer"
assert_exists "${units}/backupsystem-backup-system.timer"
assert_exists "${units}/backupsystem-prune-data.timer"

# --- 4. une expression invalide est refusée en nommant le drapeau ---------
run_capture bsng schedule install --dry-run --unit-dir "${units}" --prune-calendar-data "demain matin"
assert_eq "2" "${RC}" "calendrier invalide"
assert_contains "--prune-calendar-data invalid for systemd" "${OUTPUT}" \
	"le refus nomme ce qui a été écrit"

ok "calendriers nommés, vide = pas de minuterie, simulation sans effet"
