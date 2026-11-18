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

# Frames du spinner : braille quand le terminal est en UTF-8 (rendu lisse,
# 10 frames), ASCII sinon — pas de « ? » sur une console non UTF-8.
ui_spinner_frames() {
	case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
	*[Uu][Tt][Ff]-8* | *[Uu][Tt][Ff]8*)
		printf '%s\n' '⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏'
		;;
	*)
		printf '%s\n' '|' '/' '-' '\'
		;;
	esac
}

# Exécute une commande longue en affichant son avancement à l'écran et, si
# PROGRESS_FILE est défini, dans un fichier de progression volatile.
# À l'écran seulement sur un terminal, et pas en --quiet / --json / --progress /
# TERM=dumb. Le fichier de progression, lui, est écrit dans tous ces cas : c'est
# ce qui permet de suivre un run lancé par un timer.
# La commande hérite de stdout/stderr : c'est à l'appelant de les rediriger.
# Retourne le code de la commande.
ui_run_with_spinner() {
	local label=$1
	shift
	local -i decorate=0
	if ((UI_TTY != 0)) && ((${OPT_QUIET:-0} == 0)) && ((${OPT_JSON:-0} == 0)) &&
		((${OPT_PROGRESS:-0} == 0)) && [[ ${TERM:-} != dumb ]]; then
		decorate=1
	fi
	local progress=${PROGRESS_FILE:-}
	# chemin absolu uniquement : un fichier de progression n'a rien à faire
	# dans un chemin relatif hérité du répertoire courant
	if [[ -n ${progress} && ${progress} != /* ]]; then
		progress=""
	fi
	if ((decorate == 0)) && [[ -z ${progress} ]]; then
		"$@"
		return
	fi
	local -a frames=()
	mapfile -t frames < <(ui_spinner_frames)
	local -i nframes=${#frames[@]}
	local -i i=0 elapsed=0 rc=0 prev_t=-1 bytes shown_bytes=0 shown_rate=0 num_t=-1
	local state
	# SECONDS est remis à zéro le temps de la mesure, puis rendu à sa valeur
	# d'origine augmentée de la durée : les appelants qui chronomètrent avec
	# SECONDS ne voient pas de recul.
	local -i start=${SECONDS}
	SECONDS=0
	"$@" &
	local pid=$!
	# Afficher au moins une fois, même si la commande rend la main tout de
	# suite : sinon un transfert court ne montre rien du tout.
	while :; do
		elapsed=${SECONDS}
		# Compteurs rafraîchis une fois par seconde : lecture de /proc, donc
		# gratuite, mais dix fois par seconde serait dix fois pour rien.
		if ((num_t < 0 || elapsed > num_t)); then
			bytes=$(proc_write_bytes "${pid}") || bytes=0
			# compteur monotone : une fois le processus terminé, /proc ne répond
			# plus et le total retomberait à zéro
			if ((bytes < shown_bytes)); then
				bytes=${shown_bytes}
			fi
			if ((num_t >= 0 && elapsed > num_t && bytes >= shown_bytes)); then
				shown_rate=$(((bytes - shown_bytes) / (elapsed - num_t)))
			fi
			shown_bytes=${bytes}
			num_t=${elapsed}
		fi
		state=$(fmt_duration "${elapsed}")
		if ((decorate != 0)); then
			# même préfixe que les autres lignes ([INFO], 6 caractères) : la
			# colonne du libellé reste alignée avec le reste de la sortie.
			# Largeurs fixes sur les nombres : la ligne ne tremble pas.
			printf '\r%s[INFO]%s %s%s%s %s %10s %11s/s %7s\033[K' \
				"${C_BLUE}" "${C_RESET}" "${C_DIM}" "${frames[i % nframes]}" "${C_RESET}" \
				"$(ui_fit "${label}" 40)" "$(fmt_bytes "${shown_bytes}" 2)" "$(fmt_bytes "${shown_rate}")" "${state}"
		fi
		# toutes les 5 s : trace dans le fichier de progression
		if [[ -n ${progress} ]] && ((prev_t < 0 || elapsed - prev_t >= 5)); then
			printf '%s | %s | %8s écrits | %9s/s | %s\n' \
				"$(now_local)" "$(ui_fit "${label}" 42)" "$(fmt_bytes "${shown_bytes}" 2)" "$(fmt_bytes "${shown_rate}")" "${state}" \
				>>"${progress}" 2>/dev/null || true
			prev_t=${elapsed}
		fi
		i=$((i + 1))
		kill -0 "${pid}" 2>/dev/null || break
		sleep 0.1
	done
	wait "${pid}" || rc=$?
	if ((decorate != 0)); then
		printf '\r\033[K'
	fi
	if [[ -n ${progress} ]]; then
		printf '%s | %-42s | terminé : code %d après %s\n' \
			"$(now_local)" "${label}" "${rc}" "${state}" >>"${progress}" 2>/dev/null || true
	fi
	SECONDS=$((start + elapsed))
	return "${rc}"
}
