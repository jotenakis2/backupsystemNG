#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
# shellcheck disable=SC2094 # les veilles LISENT les journaux que les tubes du cas
# ÉCRIVENT : c'est le contrat (attendre le dessin avant d'envoyer une touche).
#
# Cas 146 — créer un fichier de configuration NEUF depuis la TUI.
#
# L'écran « Configuration » ne savait que lire : « Modifier » ne vise que le
# fichier en service, et « Charger » refuse un chemin absent. Une entrée
# « Nouveau fichier… » sème donc le gabarit livré et ouvre l'éditeur. Deux
# choses se vérifient ici : le gabarit suit le MODE (`config edit` semait le
# gabarit système en --user, qui n'échoue qu'au premier `backup`), et le geste
# complet — nom, création, chargement de la session — marche dans un terminal.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Pas de sandbox_init : il crée un dépôt SYSTÈME, que le mode --user refuse.
home=${TS}/home/alice
mkdir -p -- "${home}/docs"
printf 'notes\n' >"${home}/notes.txt"
export BSNG_TEST_HOME=${home}

# --- 1. le gabarit semé suit le MODE --------------------------------------
# `config edit` sur un fichier absent l'écrit depuis le gabarit : en --user, le
# gabarit système donne DATA_ROOT="/home", LOG_GROUP et la famille système. Ce
# fichier passe `config check` et n'échoue qu'au premier `backup` — trop tard.
xdg=${TS}/xdg
run_capture env HOME="${home}" XDG_CONFIG_HOME="${xdg}" BSNG_TEST_HOME="${home}" \
	EDITOR=/bin/true "${BSNG_BIN}" --no-color --user \
	--config "${xdg}/backupsystemNG/neuf-user.conf" config edit
assert_eq "0" "${RC}" "config edit --user sème un fichier neuf — ${OUTPUT}"
assert_exists "${xdg}/backupsystemNG/neuf-user.conf" "le fichier est créé"
cmp -s "${BSNG_ROOT}/share/templates/backupsystemNG-user.conf" "${xdg}/backupsystemNG/neuf-user.conf"
assert_eq "0" "$?" "en --user, le gabarit est celui du compte"
assert_eq "600" "$(stat -c '%a' "${xdg}/backupsystemNG/neuf-user.conf")" "le fichier est en 600"

run_capture env HOME="${home}" XDG_CONFIG_HOME="${xdg}" BSNG_TEST_HOME="${home}" \
	"${BSNG_BIN}" --no-color --user --config "${xdg}/backupsystemNG/neuf-user.conf" config check
assert_eq "0" "${RC}" "le fichier semé passe le contrôle — ${OUTPUT}"

# En mode système, le gabarit reste celui de la machine.
sysdir=${TS}/cfg-systeme
run_capture env EDITOR=/bin/true "${BSNG_BIN}" --no-color \
	--config "${sysdir}/neuf.conf" config edit
assert_eq "0" "${RC}" "config edit sème aussi en mode système — ${OUTPUT}"
cmp -s "${BSNG_ROOT}/share/templates/backupsystemNG.conf" "${sysdir}/neuf.conf"
assert_eq "0" "$?" "en mode système, le gabarit est celui de la machine"

# Les options de semis écrivent transport et destination dans le fichier neuf,
# avant l'éditeur (c'est ce que la TUI passe désormais).
seeddest=${TS}/seed-dest
mkdir -p -- "${seeddest}"
run_capture env EDITOR=/bin/true "${BSNG_BIN}" --no-color \
	--config "${sysdir}/seed.conf" --transport local --destination "${seeddest}" config edit
assert_eq "0" "${RC}" "config edit sème avec transport et destination — ${OUTPUT}"
assert_contains "DEST_TRANSPORT=\"local\"" "$(cat -- "${sysdir}/seed.conf")" "le transport est écrit"
assert_contains "DESTINATION=\"${seeddest}\"" "$(cat -- "${sysdir}/seed.conf")" "la destination est écrite"
run_capture "${BSNG_BIN}" --no-color --config "${sysdir}/seed.conf" config check
assert_eq "0" "${RC}" "le fichier semé avec options passe le contrôle — ${OUTPUT}"
# Un fichier existant n'est jamais réécrit par ces options.
run_capture env EDITOR=/bin/true "${BSNG_BIN}" --no-color \
	--config "${sysdir}/seed.conf" --transport mountpoint config edit
assert_eq "2" "${RC}" "les options de semis refusent un fichier existant — ${OUTPUT}"
assert_contains "DEST_TRANSPORT=\"local\"" "$(cat -- "${sysdir}/seed.conf")" "le fichier existant reste intact"
run_capture env EDITOR=/bin/true "${BSNG_BIN}" --no-color \
	--config "${sysdir}/ssh.conf" --transport ssh --ssh-host backup@nas --ssh-path /srv/backup config edit
assert_eq "0" "${RC}" "config edit sème un transport ssh — ${OUTPUT}"
assert_contains "DEST_TRANSPORT=\"ssh\"" "$(cat -- "${sysdir}/ssh.conf")" "le transport ssh est écrit"
assert_contains "SSH_HOST=\"backup@nas\"" "$(cat -- "${sysdir}/ssh.conf")" "l'hôte ssh est écrit"
assert_contains "SSH_PATH=\"/srv/backup\"" "$(cat -- "${sysdir}/ssh.conf")" "le chemin ssh est écrit"
run_capture "${BSNG_BIN}" --no-color --config "${sysdir}/ssh.conf" config check
assert_eq "0" "${RC}" "le fichier ssh semé passe le contrôle — ${OUTPUT}"

# --- 1b. le contrôle de destination (transport + présence) ----------------
# Même fonction que la TUI appelle avant d'ouvrir le fichier : un répertoire
# présent passe, un chemin absent est refusé avec sa cause, et un mountpoint
# sur le disque système est refusé comme au préflight.
check_new() { # $1 transport, $2 destination
	run_capture env CHECK_T="$1" CHECK_D="$2" BSNG_LIB_DIR="${BSNG_ROOT}/lib" bash -c '
		set -uo pipefail
		declare -A CFG=()
		for m in util core ui config dest tui-i18n cmd_tui; do
			# shellcheck source=/dev/null
			source "${BSNG_LIB_DIR}/${m}.sh"
		done
		tui_i18n_init
		rc=0
		_tui_config_new_check "${CHECK_T}" "${CHECK_D}" || rc=$?
		printf "%s\t%s\t%s\n" "${rc}" "${TUI_NEW_DEST}" "${TUI_NEW_REASON}"
	'
	read -r new_rc new_dest new_reason < <(printf '%s\n' "${OUTPUT}")
}
present=${TS}/dest-presente
mkdir -p -- "${present}"
check_new local "${present}"
assert_eq "0" "${new_rc}" "une destination présente est acceptée"
assert_eq "${present}" "${new_dest}" "la destination retenue est le chemin saisi"
check_new local "${TS}/dest-absente"
assert_eq "1" "${new_rc}" "une destination absente est refusée"
[[ -n ${new_reason} ]] || fail "le refus d'une destination absente doit dire pourquoi"
check_new local "relatif/dest"
assert_eq "1" "${new_rc}" "une destination relative est refusée"
check_new mountpoint "${present}"
assert_eq "1" "${new_rc}" "un mountpoint sur le disque système est refusé"
check_new ssh "pas-de-deux-points"
assert_eq "1" "${new_rc}" "une destination ssh mal formée est refusée"

# --- 2. l'écran, dans un vrai terminal ------------------------------------
if ! command -v gum >/dev/null 2>&1 || ! command -v script >/dev/null 2>&1; then
	ok "gum ou script(1) absent : parcours interactif non joué"
	exit 0
fi

# Attend un motif dans un journal qu'un programme écrit EN DIRECT (20 s au
# plus). Ne rend jamais d'échec : c'est l'assertion qui suit qui nomme ce qui
# manque, mieux qu'un délai.
wait_log() {
	local pattern=$1 file=$2 i
	for i in $(seq 1 200); do
		grep -aq -- "${pattern}" "${file}" 2>/dev/null && return 0
		sleep 0.1
	done
	return 0
}

center=${TS}/xdg-tui
dest=${TS}/repo
newdest=${TS}/dest-nouvelle
mkdir -p -- "${newdest}"
run_capture env HOME="${home}" XDG_CONFIG_HOME="${center}" BSNG_TEST_HOME="${home}" \
	"${BSNG_BIN}" --no-color --user init --destination "${dest}" --transport local
assert_eq "0" "${RC}" "le dépôt de départ s'initialise — ${OUTPUT}"
# Langue fixée : ce cas lit des libellés dans le journal du terminal.
run_capture env HOME="${home}" XDG_CONFIG_HOME="${center}" BSNG_TEST_HOME="${home}" \
	"${BSNG_BIN}" --no-color --user config set TUI_LANGUAGE en
assert_eq "0" "${RC}" "langue de la TUI posée — ${OUTPUT}"

log=${TS}/tui-new.log
set +e
(
	wait_log 'What do you want to do' "${log}"
	sleep 0.6
	for _ in $(seq 1 8); do printf '\033[B'; sleep 0.15; done # → Configuration
	printf '\r'
	wait_log 'Configuration · backupsystemNG.conf' "${log}"
	sleep 0.5
	for _ in 1 2 3; do printf '\033[B'; sleep 0.15; done # → New file…
	printf '\r'
	wait_log 'Name of the new file' "${log}"
	sleep 0.4
	printf 'second\r' # sans suffixe : le .conf est ajouté
	wait_log 'Destination transport' "${log}"
	sleep 0.4
	printf '\r' # premier choix : local
	wait_log 'Repository directory' "${log}"
	sleep 0.4
	printf '\025%s\r' "${newdest}"
	wait_log 'Destination found' "${log}"
	wait_log 'for this session' "${log}"
	sleep 0.4
	printf 'y' # charger la session sur le fichier neuf
	sleep 0.4
	printf '\r'
	wait_log 'Press Enter' "${log}"
	sleep 0.4
	printf '\r'
	wait_log 'second.conf' "${log}"
	sleep 0.5
	# Sortie de `gum choose` : ESC, répété jusqu'à la sortie. Un ESC DOUBLÉ ne
	# vaut pas deux ESC — c'est « alt+esc », que gum ignore —, et un tour de
	# boucle unique laissait la TUI vivante jusqu'au délai du cas, sur un runner
	# qui met plus de temps à dessiner le menu.
	for _ in $(seq 1 40); do printf '\033' 2>/dev/null || break; sleep 0.25; done
) | env -u NO_COLOR -u CI LC_ALL=C TERM=xterm-256color EDITOR=/bin/true \
	HOME="${home}" XDG_CONFIG_HOME="${center}" BSNG_TEST_HOME="${home}" \
	timeout 180 script -qec "stty rows 40 cols 120; \"${BSNG_BIN}\" --no-color --user tui" /dev/null \
	>"${log}" 2>&1
rc=${PIPESTATUS[1]}
set -e
assert_eq "0" "${rc}" "la TUI crée le fichier et se referme (${rc})"
assert_contains "New file" "$(cat -v "${log}")" "l'entrée « Nouveau fichier » est proposée"
assert_contains "created" "$(cat -v "${log}")" "la création est annoncée par la CLI"
assert_contains "second.conf" "$(cat -v "${log}")" "la session bascule sur le fichier neuf"
assert_exists "${center}/backupsystemNG/second.conf" "le nom sans suffixe devient un .conf"
assert_eq "600" "$(stat -c '%a' "${center}/backupsystemNG/second.conf" 2>/dev/null)" \
	"le fichier créé est en 600 (il nomme un hôte, un utilisateur, un courriel)"
assert_contains "DEST_TRANSPORT=\"local\"" "$(cat -- "${center}/backupsystemNG/second.conf")" \
	"le transport choisi est écrit dans le fichier"
assert_contains "DESTINATION=\"${newdest}\"" "$(cat -- "${center}/backupsystemNG/second.conf")" \
	"la destination choisie est écrite dans le fichier"
run_capture env HOME="${home}" XDG_CONFIG_HOME="${center}" BSNG_TEST_HOME="${home}" \
	"${BSNG_BIN}" --no-color --user --config "${center}/backupsystemNG/second.conf" config check
assert_eq "0" "${RC}" "le fichier créé passe le contrôle — ${OUTPUT}"

# --- 3. un nom qui existe déjà est refusé, et la TUI survit ----------------
# Le refus rend 1 : sans le garde de l'appelant, le piège ERR du point d'entrée
# terminait la TUI (« unexpected failure ») et l'écran se refermait.
log2=${TS}/tui-existe.log
set +e
(
	wait_log 'What do you want to do' "${log2}"
	sleep 0.6
	for _ in $(seq 1 8); do printf '\033[B'; sleep 0.15; done
	printf '\r'
	wait_log 'Configuration · second.conf' "${log2}"
	sleep 0.5
	for _ in 1 2 3; do printf '\033[B'; sleep 0.15; done
	printf '\r'
	wait_log 'Name of the new file' "${log2}"
	sleep 0.4
	printf 'second\r'
	wait_log 'already exists' "${log2}"
	sleep 0.4
	printf '\r'
	wait_log 'What do you want to do' "${log2}"
	sleep 0.5
	# Sortie de `gum choose` : ESC, répété jusqu'à la sortie. Un ESC DOUBLÉ ne
	# vaut pas deux ESC — c'est « alt+esc », que gum ignore —, et un tour de
	# boucle unique laissait la TUI vivante jusqu'au délai du cas, sur un runner
	# qui met plus de temps à dessiner le menu.
	for _ in $(seq 1 40); do printf '\033' 2>/dev/null || break; sleep 0.25; done
) | env -u NO_COLOR -u CI LC_ALL=C TERM=xterm-256color EDITOR=/bin/true \
	HOME="${home}" XDG_CONFIG_HOME="${center}" BSNG_TEST_HOME="${home}" \
	timeout 120 script -qec "stty rows 40 cols 120; \"${BSNG_BIN}\" --no-color --user tui" /dev/null \
	>"${log2}" 2>&1
rc2=${PIPESTATUS[1]}
set -e
assert_eq "0" "${rc2}" "le refus laisse la TUI vivante (${rc2})"
assert_contains "already exists" "$(cat -v "${log2}")" "le refus est dit à l'écran"
assert_contains "What do you want to do" "$(cat -v "${log2}")" "le menu revient après la pause"
case "$(cat -v "${log2}")" in
*"unexpected failure"*) fail "le refus a réveillé le piège ERR du point d'entrée" ;;
*) ok "aucun « unexpected failure »" ;;
esac

exit 0
