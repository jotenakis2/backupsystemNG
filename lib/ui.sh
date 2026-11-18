# shellcheck enable=all
# shellcheck shell=bash
#
# Sortie utilisateur : couleurs, tags, confirmations, tableaux.
# Aucun état global n'est figé ici : ui_init() est rappelé après le parsing
# des options pour tenir compte de --no-color / --json / --quiet.

C_RESET=""
C_RED=""
C_GREEN=""
C_YELLOW=""
C_BLUE=""
C_DIM=""
C_BOLD=""
UI_TTY=0

ui_init() {
	UI_TTY=0
	if [[ -t 1 ]]; then
		UI_TTY=1
	fi
	local color=1
	if ((${OPT_NO_COLOR:-0} != 0)) || [[ -n ${NO_COLOR:-} ]] || [[ ${TERM:-} == dumb ]] || ((UI_TTY == 0)); then
		color=0
	fi
	if ((color == 1)); then
		C_RESET=$'\033[0m'
		C_RED=$'\033[31m'
		C_GREEN=$'\033[32m'
		C_YELLOW=$'\033[33m'
		C_BLUE=$'\033[34m'
		C_DIM=$'\033[2m'
		C_BOLD=$'\033[1m'
	else
		C_RESET=""
		C_RED=""
		C_GREEN=""
		C_YELLOW=""
		C_BLUE=""
		C_DIM=""
		C_BOLD=""
	fi
}

# Appelé avant le parsing, pour pouvoir signaler une erreur d'option.
ui_init_early() {
	OPT_NO_COLOR=0
	ui_init
}

# Affiche un message préfixé, avec le tag coloré.
# $1 couleur, $2 tag, $3... message
ui_tagged() {
	local color=$1 tag=$2
	shift 2
	local msg=$*
	printf '%s%s%s %s\n' "${color}" "${tag}" "${C_RESET}" "${msg}"
}

ui_say() {
	if ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	printf '%s\n' "$*"
}

ui_info() {
	ui_tagged "${C_BLUE}" "[INFO]" "$@"
}

ui_ok() {
	ui_tagged "${C_GREEN}" "[ OK ]" "$@"
}

ui_warn() {
	ui_tagged "${C_YELLOW}" "[WARN]" "$@"
}

# Avertissement destiné à la sortie d'erreur : un diagnostic qui accompagne
# une sortie machine (--json) ne doit jamais la corrompre. Respecte --quiet.
ui_warn_err() {
	if ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	ui_tagged "${C_YELLOW}" "[WARN]" "$@" >&2
}

ui_err() {
	ui_tagged "${C_RED}" "[ERR ]" "$@" >&2
}

ui_step() {
	ui_tagged "${C_BOLD}" ">>>" "$@"
}

ui_dry() {
	ui_tagged "${C_YELLOW}" "[DRY ]" "$@"
}

ui_debug() {
	if ((${OPT_VERBOSE:-0} != 0)); then
		ui_tagged "${C_DIM}" "[DBG ]" "$@"
	fi
}

# Question oui/non. En mode non interactif sans --yes : refus (jamais de
# boucle infinie sur stdin).
# Retourne 0 si accepté.
ui_confirm() {
	local question=$1
	if ((${OPT_YES:-0} != 0)); then
		ui_info "${question} → oui (--yes)"
		return 0
	fi
	if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
		ui_warn "${question} → refusé : exécution non interactive, utiliser --yes"
		return 1
	fi
	local answer
	while :; do
		printf '%s[ ? ]%s %s [oui/non] ' "${C_YELLOW}" "${C_RESET}" "${question}"
		IFS= read -r answer || return 1
		answer=${answer,,}
		case ${answer} in
		o | ou | oui | y | yes) return 0 ;;
		n | non | no) return 1 ;;
		'') return 1 ;;
		esac
	done
}

# Aligne deux colonnes grossièrement, sans dépendance externe.
ui_kv() {
	if ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	local key=$1 value=$2
	printf '  %s %s\n' "$(ui_pad "${key}" 22)" "${value}"
}

# Texte complété à droite jusqu'à `width` caractères visuels (et non octets :
# voir display_width).
ui_pad() {
	local text=$1
	local -i width=$2 pad
	pad=$((width - $(display_width "${text}")))
	if ((pad < 0)); then
		pad=0
	fi
	printf '%s%*s' "${text}" "${pad}" ''
}

# Texte ramené à `width` caractères visuels, tronqué avec « … » s'il est plus
# long, puis complété : les colonnes restent alignées quel que soit le chemin
# affiché.
ui_fit() {
	local text=$1
	local -i width=$2
	local -i len
	len=$(display_width "${text}")
	if ((len > width)); then
		text="${text:0:width-1}…"
		len=${width}
	fi
	printf '%s%*s' "${text}" "$((width - len))" ''
}
