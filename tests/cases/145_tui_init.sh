#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
# shellcheck disable=SC2094 # les veilles LISENT les journaux que les tubes du cas
# ÉCRIVENT : c'est le contrat (attendre le dessin avant d'envoyer une touche).
#
# Cas 145 — initialiser un dépôt DEPUIS la TUI.
#
# La TUI n'offrait aucune entrée `init`, et sur un centre vide elle mourait sur
# « configuration file not found » : le lanceur de bureau ouvrait un terminal,
# affichait une erreur et se refermait, sans action possible. Trois pièces sont
# vérifiées ici : le transport se déduit du chemin (même règle que le
# préflight), l'entrée figure au menu des deux modes, et un centre vide mène à
# un dépôt initialisé — ou au refus d'avant, quand on refuse l'offre.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Pas de sandbox_init : il crée un dépôt SYSTÈME, que le mode --user refuse.
home=${TS}/home/alice
mkdir -p -- "${home}/docs"
printf 'notes\n' >"${home}/notes.txt"
export BSNG_TEST_HOME=${home}

# --- 1. le transport se déduit du chemin ----------------------------------
# La règle est celle du préflight (`dest_on_mounted_volume`) : un volume monté
# qui n'est pas le disque système ⇒ mountpoint, le disque système ⇒ local. Le
# cas vérifie aussi que la déduction ne LAISSE RIEN derrière elle dans CFG :
# elle interroge en mountpoint même quand la session lit une configuration ssh.
plan_of() { # $1 = chemin ; $2 = DEST_TRANSPORT déjà configuré
	run_capture env BSNG_LIB_DIR="${BSNG_ROOT}/lib" PLAN_PATH="$1" PLAN_CFG="${2:-}" bash -c '
		set -uo pipefail
		declare -A CFG=()
		for m in util core ui config dest tui-i18n cmd_tui; do
			# shellcheck source=/dev/null
			source "${BSNG_LIB_DIR}/${m}.sh"
		done
		[[ -n ${PLAN_CFG} ]] && CFG[DEST_TRANSPORT]=${PLAN_CFG}
		rc=0
		_tui_init_plan "${PLAN_PATH}" || rc=$?
		printf "%s %s %s\n" "${TUI_INIT_TRANSPORT}" "${rc}" "${CFG[DEST_TRANSPORT]:-}"
	'
}

mkdir -p -- "${TS}/repo"
plan_of "${TS}/repo"
assert_eq "0" "${RC}" "la déduction rend un verdict — ${OUTPUT}"
read -r verdict rc cfg < <(printf '%s\n' "${OUTPUT}")
# Le bac à sable de la suite vit sur le disque système (comme ~/backup depuis
# le lanceur) : c'est « local ». Un répertoire monté ailleurs ne peut pas être
# fabriqué ici, d'où le second contrôle sur un montage que le noyau fournit.
assert_eq "local" "${verdict}" "un chemin du disque système propose local"
assert_eq "0" "${rc}" "le verdict est rendu, pas refusé"
assert_eq "" "${cfg}" "CFG n'est pas laissé en mountpoint"

if [[ -d /dev/shm && -w /dev/shm ]] && command -v findmnt >/dev/null 2>&1; then
	plan_of /dev/shm
	read -r verdict rc _ < <(printf '%s\n' "${OUTPUT}")
	assert_eq "mountpoint" "${verdict}" "un volume monté hors du disque système propose mountpoint"
	assert_eq "0" "${rc}" "le verdict est rendu sur /dev/shm"
fi

plan_of "${TS}/repo" ssh
read -r _ _ cfg < <(printf '%s\n' "${OUTPUT}")
assert_eq "ssh" "${cfg}" "le transport de la session est restauré après la déduction"

# --- 2. l'entrée est au menu, dans les deux modes -------------------------
menu_acts() {
	run_capture env MENU_MODE="$1" BSNG_LIB_DIR="${BSNG_ROOT}/lib" bash -c '
		set -uo pipefail
		declare -A CFG=()
		for m in util core ui config dest tui-i18n cmd_tui; do
			# shellcheck source=/dev/null
			source "${BSNG_LIB_DIR}/${m}.sh"
		done
		[[ ${MENU_MODE} == user ]] && OPT_USER=1
		_tui_icons
		tui_i18n_init
		_tui_menu_entries
		printf "%s\n" "${TUI_MENU_ACTS[@]}"
	'
}

for mode in user system; do
	menu_acts "${mode}"
	assert_eq "0" "${RC}" "le menu se construit (${mode})"
	case " ${OUTPUT//$'\n'/ } " in
	*" init "*) ok "l'entrée init est au menu ${mode}" ;;
	*) fail "init absent du menu ${mode} : ${OUTPUT}" ;;
	esac
done

# --- 3. un centre vide mène à un dépôt initialisé -------------------------
# Le parcours complet, dans un vrai terminal : l'offre, la destination, le
# transport affiché, `init`, puis le menu. Les touches sont envoyées quand le
# DESSIN attendu paraît (jamais à l'horloge : la sonde de terminal de gum prend
# de 0,3 s à 5 s selon la machine).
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

xdg=${TS}/xdg
dest=${TS}/repo-init
log=${TS}/tui-init.log
set +e
(
	wait_log 'No configuration in' "${log}"
	# L'offre elle-même, pas un délai : sur un runner lent, `gum confirm`
	# n'est pas encore à l'écoute 0,6 s après la ligne qui l'annonce, et
	# l'Entrée tombe dans le vide — mesuré en CI, la TUI sortait en 3
	# (configuration manquante) après avoir ignoré l'acceptation.
	wait_log 'Create the configuration and the repository now' "${log}"
	sleep 0.3
	printf '\r' # l'offre : le bouton par défaut est « Yes »
	wait_log 'Repository directory' "${log}"
	sleep 0.4
	# Ctrl-U vide le champ pré-rempli (~/backup) : on ne tape pas par-dessus.
	printf '\025%s\r' "${dest}"
	wait_log 'Initialize the repository now' "${log}"
	sleep 0.4
	printf '\r'
	wait_log 'What do you want to do' "${log}"
	sleep 0.5
	# Sortie de `gum choose` : ESC, répété jusqu'à la sortie. Un ESC DOUBLÉ ne
	# vaut pas deux ESC — c'est « alt+esc », que gum ignore —, et un tour de
	# boucle unique laissait la TUI vivante jusqu'au délai du cas, sur un runner
	# qui met plus de temps à dessiner le menu.
	for _ in $(seq 1 40); do
		printf '\033' 2>/dev/null || break
		sleep 0.25
	done
) | env -u NO_COLOR -u CI LC_ALL=C TERM=xterm-256color \
	HOME="${home}" XDG_CONFIG_HOME="${xdg}" BSNG_TEST_HOME="${home}" \
	timeout 180 script -qec "stty rows 40 cols 120; \"${BSNG_BIN}\" --no-color --user tui" /dev/null \
	>"${log}" 2>&1
rc=${PIPESTATUS[1]}
set -e
assert_eq "0" "${rc}" "la TUI part d'un centre vide et se referme (${rc})"
assert_contains "No configuration in" "$(cat -v "${log}")" "l'écran dit qu'il n'y a pas de configuration"
assert_contains "Create the configuration and the repository now" "$(cat -v "${log}")" \
	"l'offre d'initialiser est posée"
assert_contains "Transport: local" "$(cat -v "${log}")" "le transport déduit est affiché"
assert_contains "What do you want to do" "$(cat -v "${log}")" "la session continue sur le menu"
assert_exists "${xdg}/backupsystemNG/backupsystemNG.conf" "la configuration est créée"
assert_eq "600" "$(stat -c '%a' "${xdg}/backupsystemNG/backupsystemNG.conf" 2>/dev/null)" \
	"la configuration créée est en 600"
assert_exists "${dest}/.backupsystem/identity.json" "l'identité du dépôt est écrite"

# --- 4. refuser l'offre laisse le refus d'avant ---------------------------
xdg_refus=${TS}/xdg-refus
log_refus=${TS}/tui-refus.log
set +e
(
	wait_log 'No configuration in' "${log_refus}"
	wait_log 'Create the configuration and the repository now' "${log_refus}"
	sleep 0.3
	printf 'n' # « No » sur l'offre
	sleep 0.5
	printf '\r'
) | env -u NO_COLOR -u CI LC_ALL=C TERM=xterm-256color \
	HOME="${home}" XDG_CONFIG_HOME="${xdg_refus}" BSNG_TEST_HOME="${home}" \
	timeout 90 script -qec "stty rows 40 cols 120; \"${BSNG_BIN}\" --no-color --user tui" /dev/null \
	>"${log_refus}" 2>&1
rc_refus=${PIPESTATUS[1]}
set -e
assert_eq "3" "${rc_refus}" "refusée, la TUI sort en configuration manquante (${rc_refus})"
assert_contains "configuration file not found" "$(cat -v "${log_refus}")" \
	"le refus est celui d'avant"
assert_contains "run 'backupsystem --user init'" "$(cat -v "${log_refus}")" \
	"le conseil nomme la commande du mode"
assert_missing "${xdg_refus}/backupsystemNG/backupsystemNG.conf" "rien n'est créé quand on refuse"

exit 0
