#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Saisie guidée d'un calendrier dans la TUI.
#
# Le champ s'appelait « type something » : n'importe quoi passait, la commande
# était composée avec, et le refus n'arrivait qu'après « installer ? ». La saisie
# valide donc à la frappe, avec le même juge que la CLI (systemd-analyze), et
# redemande la valeur fautive au lieu de la jeter.
sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

BSNG_LIB_DIR=${BSNG_ROOT}/lib
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/util.sh"
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/config.sh"
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/ui.sh"
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/core.sh"
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/cmd_tui.sh"
source "${BSNG_LIB_DIR}/tui-i18n.sh"

CFG[TUI_LANGUAGE]=en
tui_i18n_init

# Doublures : la question est posée dans une substitution de commande, donc la
# file de réponses doit vivre dans un FICHIER.
QUEUE="${TS}/answers"
FAILED=""
_tui_say() { :; }
_tui_pause() { :; }
_tui_fail() { FAILED=$1; }
_tui_input() {
	local a
	a=$(head -1 "${QUEUE}")
	[[ -n ${a} ]] || a=""
	tail -n +2 "${QUEUE}" >"${QUEUE}.t" && mv -- "${QUEUE}.t" "${QUEUE}"
	printf '%s' "${a}"
}

if ! have_cmd systemd-analyze; then
	printf 'ok: systemd-analyze absent, validation déléguée à la CLI\n'
	exit 0
fi

# --- 1. une expression systemd valide passe du premier coup ---------------
printf '%s\n' "Mon..Fri *-*-* 03:00:00" >"${QUEUE}"
FAILED=""
_tui_calendar_input "Backup system" ""
assert_eq "Mon..Fri *-*-* 03:00:00" "${TUI_CALENDAR}" "expression valide retenue"
assert_eq "" "${FAILED}" "aucun reproche quand c'est valide"

# --- 2. du charabia est refusé, puis redemandé ----------------------------
printf '%s\n' "vdfklfdklds" "Sun *-*-* 04:30:00" >"${QUEUE}"
FAILED=""
_tui_calendar_input "Backup system" ""
assert_eq "Sun *-*-* 04:30:00" "${TUI_CALENDAR}" "la valeur corrigée est retenue"
assert_contains "not a systemd calendar: vdfklfdklds" "${FAILED}" \
	"le refus cite ce qui a été écrit et renvoie à systemd.time(7)"

# --- 3. vide = pas de minuterie, et ce n'est pas une erreur ---------------
printf '%s\n' "" >"${QUEUE}"
FAILED=""
_tui_calendar_input "Prune data" ""
assert_eq "" "${TUI_CALENDAR}" "vide retenu tel quel"
assert_eq "" "${FAILED}" "vide n'est pas un refus"

# --- 4. un calendrier refusé par la CLI l'est aussi ici -------------------
# `schedule install` refuserait 'demain matin' ; la TUI le refuse avant de
# composer la commande, donc avant la question « installer ? ».
printf '%s\n' "demain matin" "" >"${QUEUE}"
FAILED=""
_tui_calendar_input "Prune data" ""
assert_eq "" "${TUI_CALENDAR}" "après refus, l'utilisateur peut laisser vide"
assert_contains "demain matin" "${FAILED}" "le refus nomme l'expression"

ok "saisie de calendrier validée à la frappe, vide accepté"
