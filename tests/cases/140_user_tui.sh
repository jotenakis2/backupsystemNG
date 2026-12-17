#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
# shellcheck disable=SC2094 # la veille LIT le journal qu'un autre bout du tube
# ÉCRIT : c'est le contrat du cas (attendre le dessin avant d'envoyer une
# touche). Rien n'y est relu puis réécrit.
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

# Attend un motif dans un journal qu'un programme écrit EN DIRECT (20 s au
# plus). Ne rend jamais d'échec : c'est l'assertion qui suit qui nomme ce qui
# manque, mieux qu'un délai. La lecture est une VEILLE d'un fichier qui
# grandit — d'où le SC2094 désactivé en tête de fichier.
wait_log() {
	local pattern=$1 file=$2 i
	for i in $(seq 1 200); do
		grep -aq -- "${pattern}" "${file}" 2>/dev/null && return 0
		sleep 0.1
	done
	return 0
}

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
		# Le menu est un programme Go : sa première frappe n'est lue
		# qu'une fois la sonde de terminal (couleurs, taille) rendue — plus
		# de 5 s sur un runner Ubuntu, contre ~0,3 s ici. Une minuterie
		# fixe envoyait donc Entrée dans le vide (vécu en CI : « nothing
		# selected »), et le cas n'atteignait jamais l'écran de sauvegarde.
		# On attend le DESSIN du menu, puis celui de l'écran demandé.
		wait_log "What do you want to do" "${TS}/tui.log"
		sleep 0.3
		printf '\r' # « Backup », première entrée du menu
		wait_log "Only the data family" "${TS}/tui.log"
		for _ in $(seq 1 40); do
			# 2>/dev/null et sortie au premier refus : la TUI a quitté, le
			# tube est fermé, et quarante « write error: Broken pipe »
			# noyaient le journal du cas.
			printf '\033' 2>/dev/null || break
			sleep 0.25
		done
	# `-u CI` : le runner pose CI=true, et gum refuse alors les couleurs —
	# le contrôle de l'accent mesurerait un terminal qui n'existe pas.
	# `-u NO_COLOR` : le harnais le pose (sorties stables), et gum le respecte.
	) | env -u NO_COLOR -u CI TERM=xterm-256color timeout 45 script -qec "\"${BSNG_BIN}\" --no-color --user tui" /dev/null >"${TS}/tui.log" 2>&1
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
	#
	# Le contrôle porte sur la LIGNE de l'en-tête, pas sur tout le journal :
	# `gum input` colore le curseur de saisie en 212 par défaut, et l'écran
	# « tag » de la sauvegarde en ouvre un. Chercher 212 partout ferait donc
	# échouer le cas sur une couleur qui n'appartient pas au mode (constaté en
	# CI, une fois l'écran atteint).
	header_log=${TS}/tui-header.log
	grep -a -- "--user" "${TS}/tui.log" >"${header_log}" || true
	if [[ ! -s ${header_log} ]]; then
		fail "l'en-tête ne nomme pas le mode : $(tail -5 "${TS}/tui.log" | cat -v)"
	fi
	# gum peut fusionner couleur et gras en un seul SGR (« 1;38;5;39;48;5;16m »)
	# ou les séparer : on cherche la couleur, pas le terminateur qui la suit.
	if ! grep -aqE "38;5;39[;m]" "${header_log}"; then
		fail "l'en-tête --user n'est pas bleu : $(tail -5 "${TS}/tui.log" | cat -v)"
	fi
	if grep -aqE "38;5;212[;m]" "${header_log}"; then
		fail "l'en-tête --user garde la couleur de la machine (rose 212)"
	fi
	# L'écran « backup » consulté (Entrée sur la première entrée) ne parle que
	# de la famille data : en --user, `backup --only system` est un refus.
	if ! grep -aq "Only the data family is enabled" "${TS}/tui.log"; then
		fail "l'écran de sauvegarde doit annoncer la seule famille data : $(tail -12 "${TS}/tui.log")"
	fi
fi

# --- 4b. l'archive ne propose pas un chemin du SERVEUR ---------------------
# Constaté en capture : le champ « Répertoire de sortie » proposait
# /media/diskusb/data/backup/data — le chemin du dépôt, qui en ssh est celui du
# serveur (il n'existe pas ici) et, en local, la racine du dépôt. Le défaut est
# ARCHIVE_DIR, ou rien.
archive_default() {
	run_capture env ARCHIVE_DIR="${1:-}" BSNG_LIB_DIR="${BSNG_ROOT}/lib" bash -c '
		declare -A CFG=()
		for m in util core ui config tui-i18n cmd_tui; do
			# shellcheck source=/dev/null
			source "${BSNG_LIB_DIR}/${m}.sh"
		done
		# DEST_RAW est ce que la TUI proposait avant : le chemin du dépôt tel que
		# le transport le voit (en ssh, celui du SERVEUR).
		DEST_RAW="/media/diskusb/data/backup/data"
		CFG[DESTINATION]="${DEST_RAW}"
		[[ -n ${ARCHIVE_DIR:-} ]] && CFG[ARCHIVE_DIR]=${ARCHIVE_DIR}
		_tui_icons
		_tui_archive_default
	'
}

archive_default ""
assert_eq "0" "${RC}" "le défaut se calcule — ${OUTPUT}"
assert_eq "" "${OUTPUT}" "sans ARCHIVE_DIR, aucun répertoire n’est proposé (pas DESTINATION)"

archive_default "/mnt/archives"
assert_eq "/mnt/archives" "${OUTPUT}" "ARCHIVE_DIR est proposé tel quel"

# La question, elle, doit dire où vit le dépôt : en ssh elle nomme l'hôte et ne
# propose jamais le chemin du serveur comme un répertoire d'ici.
archive_question() {
	run_capture env TRANSPORT="$1" BSNG_LIB_DIR="${BSNG_ROOT}/lib" bash -c '
		declare -A CFG=()
		# `dest` : dest_is_remote vit là, et la question en dépend.
		for m in util core ui config dest tui-i18n cmd_tui; do
			# shellcheck source=/dev/null
			source "${BSNG_LIB_DIR}/${m}.sh"
		done
		CFG[DEST_TRANSPORT]=${TRANSPORT}
		CFG[SSH_HOST]="olivier@192.168.50.85"
		DEST_RAW="/media/diskusb/data/backup/data"
		_tui_icons
		tui_i18n_init
		_tui_archive_question
	'
}

archive_question ssh
assert_eq "0" "${RC}" "la question se calcule — ${OUTPUT}"
assert_contains "olivier@192.168.50.85" "${OUTPUT}" "la question nomme l’hôte du dépôt"
case ${OUTPUT} in
*"/media/diskusb"*) fail "la question propose le chemin du serveur : ${OUTPUT}" ;;
*) ok "la question ne propose pas le chemin du serveur" ;;
esac

archive_question mountpoint
case ${OUTPUT} in
*olivier@*) fail "hors ssh, la question parle d’un hôte : ${OUTPUT}" ;;
*) ok "hors ssh, la question reste neutre" ;;
esac

# --- 5. le curseur du menu suit l'accent du mode --------------------------
# Le cadre et le menu doivent parler la même couleur : un menu rose sous un cadre
# bleu jure, et deux TUI identiques pour deux dépôts se confondent. `gum choose`
# a besoin d'un terminal de TAILLE connue : sans elle il ne dessine rien (aucune
# ligne, aucune couleur) et le contrôle ne mesurerait rien — d'où `stty` dans le
# pty, et un probe qui n'appelle que le widget.
accent_probe=${TS}/accent.sh
cat >"${accent_probe}" <<'PROBE'
set -uo pipefail
for m in util core ui config tui-i18n cmd_tui; do
	# shellcheck source=/dev/null
	source "${BSNG_LIB_DIR}/${m}.sh"
done
_tui_icons
[[ ${ACCENT_MODE:-system} == user ]] && OPT_USER=1
_tui_choose "probe" aaa bbb
PROBE
if command -v gum >/dev/null 2>&1 && command -v script >/dev/null 2>&1; then
	for mode in user system; do
		attendu=212
		[[ ${mode} == user ]] && attendu=39
		autre=39
		[[ ${mode} == user ]] && autre=212
		set +e
		(
			# Même attente que pour le menu complet : `gum choose` ne lit
			# son clavier qu'une fois la sonde de terminal rendue. Un ESC
			# envoyé avant ne ferme rien, et le probe resterait à l'écran
			# jusqu'au délai.
			wait_log "probe" "${TS}/accent-${mode}.log"
			printf '\033' 2>/dev/null || true
			sleep 1
		) |
			env -u NO_COLOR -u CI ACCENT_MODE="${mode}" BSNG_LIB_DIR="${BSNG_ROOT}/lib" \
				TERM=xterm-256color timeout 20 \
				script -qec "stty rows 30 cols 100; bash '${accent_probe}'" /dev/null \
				>"${TS}/accent-${mode}.log" 2>&1
		set -e
		if ! grep -aqE "38;5;${attendu}[;m]" "${TS}/accent-${mode}.log"; then
			fail "curseur du menu (${mode}) : accent ${attendu} absent — $(cat -v "${TS}/accent-${mode}.log" | tail -2)"
		fi
		if grep -aqE "38;5;${autre}[;m]" "${TS}/accent-${mode}.log"; then
			fail "curseur du menu (${mode}) : il porte encore la couleur de l'autre mode (${autre})"
		fi
	done
	ok "le curseur du menu suit la couleur du mode"
fi

exit 0
