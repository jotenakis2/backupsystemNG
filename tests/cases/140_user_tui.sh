#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 140 — la TUI en mode --user : un lanceur, pas un run root.
#
# La TUI exigeait root, et se relançait par pkexec hors root : en --user elle
# refusait. Elle n'est pourtant qu'un lanceur — les commandes qu'elle ouvre
# (backup, restore, list, verify, prune, archive, schedule, config, doctor) sont
# toutes ouvertes au mode. Ce cas vérifie les trois choses qui vont ensemble :
# le mode l'accepte, chaque commande relancée porte le mode, et les écrans
# n'offrent que ce que le mode permet (famille data, pas de `push`).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Pas de sandbox_init : il crée un dépôt SYSTÈME, que le mode refuse.
home=${TS}/home/alice
mkdir -p -- "${home}/docs"
printf 'notes\n' >"${home}/notes.txt"
printf 'doc\n' >"${home}/docs/a.txt"
export BSNG_TEST_HOME=${home}
export XDG_CONFIG_HOME=${TS}/xdg
center=${XDG_CONFIG_HOME}/backupsystemNG
dest=${TS}/repo
mkdir -p -- "${dest}"

ub() { "${BSNG_BIN}" --no-color --user "$@"; }

run_capture ub init --destination "${dest}" --transport local
assert_eq "0" "${RC}" "init --user réussit — ${OUTPUT}"
# Langue fixée : ce cas lit des libellés dans le journal du terminal.
run_capture ub config set TUI_LANGUAGE en
assert_eq "0" "${RC}" "langue de la TUI posée — ${OUTPUT}"

# --- 1. le mode accepte la commande ---------------------------------------
# Sans terminal la TUI refuse, mais c'est le refus du TERMINAL : le mode n'a
# plus rien à y redire.
run_capture ub tui </dev/null
assert_eq "2" "${RC}" "sans terminal, refus d'usage (${RC}) — ${OUTPUT}"
assert_contains "interactive terminal" "${OUTPUT}" "le refus porte sur le terminal"
case ${OUTPUT} in
*"not available in --user"*) fail "le mode refuse encore tui : ${OUTPUT}" ;;
*) ok "le mode --user ouvre tui" ;;
esac

# --- 2. la liste des commandes ouvertes le porte --------------------------
run_capture bash -c '
	# shellcheck disable=SC1091
	source "${BSNG_ROOT}/lib/user.sh"
	user_mode_command_allowed tui
'
assert_eq "0" "${RC}" "user_mode_command_allowed accepte tui"

# --- 3. le menu lui-même : push absent en --user, présent en système ------
# On lit la SOURCE du menu, pas son dessin : un pty capturé ne garde pas ce que
# `gum choose` affiche (il redessine en place), donc chercher « Upload to the
# cloud » dans le journal ne prouverait ni sa présence ni son absence.
menu_acts() {
	run_capture env MENU_MODE="$1" BSNG_LIB_DIR="${BSNG_ROOT}/lib" bash -c '
		set -uo pipefail
		declare -A CFG=()
		# shellcheck source=/dev/null
		source "${BSNG_LIB_DIR}/util.sh"
		# shellcheck source=/dev/null
		source "${BSNG_LIB_DIR}/core.sh"
		# shellcheck source=/dev/null
		source "${BSNG_LIB_DIR}/ui.sh"
		# shellcheck source=/dev/null
		source "${BSNG_LIB_DIR}/config.sh"
		# shellcheck source=/dev/null
		source "${BSNG_LIB_DIR}/tui-i18n.sh"
		# shellcheck source=/dev/null
		source "${BSNG_LIB_DIR}/cmd_tui.sh"
		if [[ ${MENU_MODE} == user ]]; then
			OPT_USER=1
		fi
		_tui_icons
		tui_i18n_init
		_tui_menu_entries
		printf "%s\n" "${TUI_MENU_ACTS[@]}"
	'
}

menu_acts user
assert_eq "0" "${RC}" "le menu se construit en --user — ${OUTPUT}"
assert_contains "backup" "${OUTPUT}" "les actions du mode restent proposées"
case " ${OUTPUT//$'\n'/ } " in
*" push "*) fail "push ne doit pas figurer au menu --user : ${OUTPUT}" ;;
*) ok "push absent du menu --user" ;;
esac

menu_acts system
assert_eq "0" "${RC}" "le menu se construit en mode système — ${OUTPUT}"
assert_contains "push" "${OUTPUT}" "en mode système, push reste proposé"

# --- 4. le menu, dans un vrai terminal ------------------------------------
if command -v gum >/dev/null 2>&1 && command -v script >/dev/null 2>&1; then
	set +e
	(
		sleep 3
		printf '\r' # « Backup », première entrée du menu
		sleep 3
		for _ in $(seq 1 40); do
			printf '\033'
			sleep 0.25
		done
	# `env -u NO_COLOR` : le harnais exporte NO_COLOR=1 (sorties stables), et gum
	# le respecte — l'en-tête sortirait sans couleur et le contrôle ci-dessous ne
	# mesurerait rien. La CLI, elle, est appelée avec --no-color.
	) | env -u NO_COLOR TERM=xterm-256color timeout 45 script -qec "\"${BSNG_BIN}\" --no-color --user tui" /dev/null >"${TS}/tui.log" 2>&1
	# PIPESTATUS[1] : le statut de script(1), pas celui du producteur de
	# touches — celui-ci meurt en SIGPIPE dès que la TUI a quitté.
	rc=${PIPESTATUS[1]}
	set -e
	assert_eq "0" "${rc}" "la TUI --user démarre et se ferme (${rc})"
	if ! grep -aq "backupsystemNG" "${TS}/tui.log"; then
		fail "l'en-tête de la TUI doit être affiché : $(tail -5 "${TS}/tui.log")"
	fi
	# L'en-tête nomme le mode, et sa couleur le suit : bleu (38;5;39) pour le
	# dépôt du compte, rose (38;5;212) pour la machine. Une couleur seule ne se
	# lit ni dans une capture en noir et blanc ni dans un journal, et deux TUI
	# identiques pour deux dépôts différents, c'est la confusion qui fait
	# restaurer le mauvais.
	if ! grep -aq -- "--user" "${TS}/tui.log"; then
		fail "l'en-tête ne nomme pas le mode : $(tail -5 "${TS}/tui.log")"
	fi
	if ! grep -aq "38;5;39m" "${TS}/tui.log"; then
		fail "l'en-tête --user n'est pas bleu : $(tail -5 "${TS}/tui.log" | cat -v)"
	fi
	if grep -aq "38;5;212m" "${TS}/tui.log"; then
		fail "l'en-tête --user garde la couleur de la machine (rose 212)"
	fi
	# L'écran « backup » consulté (Entrée sur la première entrée) ne parle que
	# de la famille data : en --user, `backup --only system` est un refus.
	if ! grep -aq "Only the data family is enabled" "${TS}/tui.log"; then
		fail "l'écran de sauvegarde doit annoncer la seule famille data : $(tail -12 "${TS}/tui.log")"
	fi
fi

exit 0
