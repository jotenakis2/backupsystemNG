#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- la TUI refuse de démarrer hors terminal -----------------------------
run_capture bsng tui
assert_eq "2" "${RC}" "tui sans terminal => code usage"
assert_contains "terminal interactif" "${OUTPUT}" "message explicite"

# --- la commande est documentée ------------------------------------------
run_capture "${BSNG_BIN}" --no-color help
assert_eq "0" "${RC}" "aide"
assert_contains "tui" "${OUTPUT}" "commande tui listée"
assert_contains "--ascii" "${OUTPUT}" "option ascii documentée"

# --- un terminal simulé démarre puis se ferme proprement -----------------
if command -v script >/dev/null 2>&1; then
	set +e
	(
		printf '\033'
		sleep 0.5
	) | TERM=xterm-256color timeout 10 script -qec "\"${BSNG_BIN}\" --no-color --config \"${CONF}\" tui" /dev/null >"${TS}/tui.log" 2>&1
	rc=$?
	set -e
	if command -v gum >/dev/null 2>&1; then
		assert_eq "0" "${rc}" "démarrage et sortie de la TUI (Esc)"
	else
		# gum est une dépendance dure de la TUI : sans lui, refus documenté
		assert_eq "3" "${rc}" "sans gum, la TUI refuse en code 3"
	fi
	if ! grep -aq "backupsystemNG" "${TS}/tui.log"; then
		fail "l'en-tête de la TUI doit être affiché"
	fi
fi

printf 'tui : ok\n'
