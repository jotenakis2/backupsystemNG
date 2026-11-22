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
assert_contains "interactive terminal" "${OUTPUT}" "message explicite"

# --- la commande est documentée ------------------------------------------
run_capture "${BSNG_BIN}" --no-color help
assert_eq "0" "${RC}" "aide"
assert_contains "tui" "${OUTPUT}" "commande tui listée"
assert_contains "--ascii" "${OUTPUT}" "option ascii documentée"

# --- un terminal simulé démarre puis se ferme proprement -----------------
if command -v script >/dev/null 2>&1; then
	set +e
		# Les cas tournent en parallèle : sous charge, 10 s ne suffisent pas à
		# afficher le premier menu, et un unique Échap peut tomber avant que
		# la TUI ne lise le clavier. On répète la touche et on laisse 45 s.
	(
		sleep 0.5
		for _ in $(seq 1 40); do
			printf '\033'
			sleep 0.25
		done
	) | TERM=xterm-256color timeout 45 script -qec "\"${BSNG_BIN}\" --no-color --config \"${CONF}\" tui" /dev/null >"${TS}/tui.log" 2>&1
	# PIPESTATUS[1] : le statut du script(1), pas celui du producteur
	# d'Échap — celui-ci meurt en SIGPIPE dès que la TUI a quitté, et
	# pipefail propagerait 141.
	rc=${PIPESTATUS[1]}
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
