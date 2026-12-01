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

# --- 5. le plan JSON dit combien, et ce qu'il retirerait -------------------
# La TUI s'en sert pour ne pas demander « installer ? » quand il n'y a rien à
# faire — mais aussi pour ne PAS sauter un plan vide qui retirerait des unités.
run_capture bsng schedule install --dry-run --json --unit-dir "${units}"
assert_eq "0" "${RC}" "plan JSON"
# Quatre minuteries de sauvegarde/élagage + la veille des releases, qui n'est
# pas un calendrier : elle est posée tant que UPDATE_CHECK n'est pas « off ».
assert_contains '"timers":5' "${OUTPUT}" "cinq minuteries dans le plan (dont la veille des releases)"
assert_contains '"removals":0' "${OUTPUT}" "rien à retirer sur un dossier vierge"
assert_eq "1" "$(printf '%s\n' "${OUTPUT}" | grep -c '^{')" "une seule ligne, et c'est l'objet"

run_capture bsng schedule install --json --unit-dir "${units}"
assert_eq "2" "${RC}" "--json sans --dry-run est refusé"
assert_contains "--json describes a plan" "${OUTPUT}" "le refus dit quoi ajouter"

# Plan vide sur un dossier qui porte des unités : il y a des retraits à faire.
run_capture bsng schedule install --dry-run --json --unit-dir "${units}" \
	--backup-calendar-system "" --backup-calendar-data "" \
	--prune-calendar-system "" --prune-calendar-data ""
# Les calendriers vidés ne laissent QUE la veille des releases : elle ne dépend
# d'aucune sauvegarde, et un dépôt sans run planifié reste à surveiller.
assert_contains '"timers":1' "${OUTPUT}" "aucune minuterie de sauvegarde à poser, la veille reste"
removals=$(printf '%s\n' "${OUTPUT}" | sed -n 's/.*"removals":\([0-9]*\).*/\1/p')
assert_eq "1" "$(( ${removals:-0} > 0 ? 1 : 0 ))" \
	"des fichiers à retirer : ce n'est pas « rien à faire »"

# --- 6. UPDATE_CHECK=off : la veille sort du plan, et du disque ------------
conf_put UPDATE_CHECK "off"
run_capture bsng schedule install --dry-run --json --unit-dir "${units}"
assert_eq "0" "${RC}" "plan JSON avec UPDATE_CHECK=off"
assert_contains '"timers":4' "${OUTPUT}" "la veille n'est plus dans le plan"
# Elle n'est pas POSÉE, mais elle est à RETIRER (les unités ont été installées
# plus haut) : c'est exactement ce que le plan doit dire.
planned_units=$(printf '%s\n' "${OUTPUT}" | sed -n 's/.*"units":\(\[[^]]*\]\).*/\1/p')
if [[ ${planned_units} == *"update-check"* ]]; then
	fail "UPDATE_CHECK=off : la veille ne doit pas être dans les unités posées"
fi
if [[ ${OUTPUT} != *"update-check"* ]]; then
	fail "UPDATE_CHECK=off : la veille installée doit figurer dans les retraits"
fi
conf_put UPDATE_CHECK "notice"

ok "calendriers nommés, vide = pas de minuterie, simulation sans effet"

