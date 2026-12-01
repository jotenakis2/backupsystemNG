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
# Largeur du terminal, échec si l'on n'écrit pas dans un terminal : un journal,
# un pager ou un fichier ne doivent jamais voir de retour à la ligne ajouté.
_ui_cols() {
	local c=""
	# La largeur RÉELLE du terminal d'abord : COLUMNS peut être héritée d'un
	# shell parent (exportée) et ne plus correspondre à la fenêtre. Une valeur
	# trop grande fait alors sauter le repli, et le terminal coupe la ligne à
	# la dure — au lieu de la replier sous la colonne des valeurs.
	if [[ -t 1 ]]; then
		c=$(tput cols 2>/dev/null) || c=""
	fi
	[[ ${c} =~ ^[0-9]+$ ]] || c=${COLUMNS:-}
	[[ ${c} =~ ^[0-9]+$ ]] || return 1
	printf '%s' "${c}"
}

# Replie un texte sur la largeur donnée ; les lignes suivantes sont indentées de
# « indent ». Coupe de préférence après un « / » (un chemin reste lisible),
# sinon après une espace, sinon à la limite.
_ui_fold() {
	local text=$1
	local -i avail=$2 indent=$3 first=1
	local cut piece
	[[ ${avail} -ge 10 ]] || avail=10
	while [[ -n ${text} ]]; do
		if ((first == 0)); then
			printf '%*s' "${indent}" ''
		fi
		first=0
		if ((${#text} <= avail)); then
			printf '%s\n' "${text}"
			return 0
		fi
		cut=${text:0:avail}
		piece=""
		if [[ ${cut} == */* ]]; then
			piece=${cut%/*}/
			((${#piece} > 12)) || piece=""
		fi
		if [[ -z ${piece} ]]; then
			if [[ ${cut} == *' '* ]]; then
				piece=${cut% *}
			else
				piece=${cut}
			fi
		fi
		printf '%s\n' "${piece}"
		text=${text:${#piece}}
		[[ ${text} == ' ' ]] || true
		text=${text# }
	done
	return 0
}

# Largeur fixe des étiquettes : [ERROR] compte un caractère de plus que
# [INFO] et [WARN]. Sans largeur commune, chaque ligne d'erreur
# décalerait la colonne du message d'un cran.
UI_TAG_WIDTH=7
# Colonne des libellés partagée par le contexte du run, les bilans et
# `config show` : 48 caractères, de quoi tenir le plus long libellé de l'outil
# (« artefacts de compilation exclus (CACHEDIR.TAG) », 46) sans que ui_fit ne
# le tronque. Toutes les colonnes se mesurent en caractères visuels (ui_pad).
UI_LABELW=${UI_LABELW:-48}

# Certaines polices à ligatures transforment « [INFO] » en un glyphe unique.
# "plain" écrit l'étiquette nue, "bracket" la garde entre crochets.
ui_tag_style() {
	local s=${CFG[UI_TAG_STYLE]:-plain}
	[[ ${s} == bracket ]] && printf 'bracket' || printf 'plain'
}

# Normalise et complète une étiquette sur la largeur fixe. Accepte « INFO » ou
# « [INFO] » indifféremment : les appelants n'ont pas à connaître le style.
ui_tag_pad() {
	local tag=$1 pad
	tag=${tag#[} tag=${tag%]}
	# étiquette vide (bloc libellé/valeur) : on ne met surtout pas de crochets
	# autour de rien, ça donnait « [      ] ».
	if [[ -n ${tag// /} ]] && [[ $(ui_tag_style) == bracket ]]; then
		tag="[${tag}]"
	fi
	pad=$((UI_TAG_WIDTH - ${#tag}))
	((pad < 0)) && pad=0
	printf '%s%*s' "${tag}" "${pad}" ""
}

# Une ligne d'avancement est en cours de dessin : toute sortie de texte doit
# l'effacer d'abord, sinon elle s'accolle derrière elle. Le cas réel : une
# fonction exécutée PAR le suivi (relevé des exclusions) écrit un log_info
# depuis le sous-shell, pendant que le parent dessine.
UI_SPINNER_ACTIVE=${UI_SPINNER_ACTIVE:-0}
_ui_clear_pending() {
	if ((UI_SPINNER_ACTIVE != 0)); then
		printf '\r\033[K'
	fi
}

# Ligne vide de séparation, qui respecte --quiet et --json : un saut de ligne
# écrit en dur casserait une sortie machine.
ui_blank() {
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		printf '\n'
	fi
}

ui_tagged() {
	local color=$1 tag=$2
	shift 2
	local msg=$*
	local cols
	_ui_clear_pending
	tag=$(ui_tag_pad "${tag}")
	printf '%s%s%s ' "${color}" "${tag}" "${C_RESET}"
	if cols=$(_ui_cols) && ((${#msg} > cols - ${#tag} - 1)); then
		_ui_fold "${msg}" $((cols - ${#tag} - 1)) $((${#tag} + 1))
	else
		printf '%s\n' "${msg}"
	fi
}

ui_say() {
	if ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	printf '%s\n' "$*"
}

# Titre d'un run : gras + couleur. Aucun caractère n'est ajouté, donc hors TTY
# ou en --no-color (C_BOLD et C_BLUE vides) la ligne reste exactement le texte,
# et le journal, qui passe par _log_file, ne reçoit jamais d'échappement.
# Glyphe du produit — « ⧉ », deux carrés accolés : les deux arbres, system et
# data, côte à côte.
#
# Il n'est PAS dans toutes les polices. Mesuré sur la machine de l'auteur :
# cinq familles installées le fournissent, et aucune n'est celle du terminal
# (Maple Mono NF) — le glyphe vient donc d'un repli fontconfig. Sur un système
# qui n'en a aucune, le terminal dessine un carré vide à chaque titre : un
# défaut visible en permanence, pire que pas de glyphe du tout. On décide donc
# une fois par run, et le défaut est le silence :
#   - locale UTF-8, sinon le caractère n'a pas de sens ;
#   - pour un titre affiché dans un terminal : un vrai terminal, pas `dumb` et
#     pas `linux` (la console noyau n'a aucun repli de police, le carré y est
#     garanti) ;
#   - une police fournit le caractère, demandé à fontconfig — 8 ms mesurés, une
#     seule fois par run. Sans fontconfig (serveur), on ne parie pas.
UI_GLYPH_FONT=""   # "" = pas encore demandé, 1 = oui, 0 = non

_ui_glyph_font() {
	if [[ -n ${UI_GLYPH_FONT} ]]; then
		[[ ${UI_GLYPH_FONT} == 1 ]]
		return
	fi
	UI_GLYPH_FONT=0
	if command -v fc-list >/dev/null 2>&1; then
		local found
		# Surtout pas « fc-list | grep -q » : grep sort au premier résultat,
		# fc-list reçoit SIGPIPE, et `pipefail` rendrait la réponse fausse.
		found=$(fc-list ':charset=29C9' family 2>/dev/null) || found=""
		[[ -n ${found} ]] && UI_GLYPH_FONT=1
	fi
	[[ ${UI_GLYPH_FONT} == 1 ]]
}

# $1 = console (défaut) : le titre s'affiche dans un terminal.
#      desktop : le titre part à un service de notification, qui a ses propres
#      polices — la condition « vrai terminal » ne s'applique pas.
# N'écrit rien du tout quand le glyphe n'est pas sûr.
ui_glyph() {
	case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
	*UTF-8* | *utf8* | *UTF8*) ;;
	*) return 0 ;;
	esac
	if [[ ${1:-console} == console ]]; then
		((UI_TTY != 0)) || return 0
		case ${TERM:-} in "" | dumb | linux) return 0 ;; *) ;; esac
	fi
	_ui_glyph_font || return 0
	printf '%s' '⧉'
	return 0
}

ui_title() {
	if ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	local mark
	mark=$(ui_glyph)
	printf '%s%s%s%s\n' "${C_BOLD}${C_BLUE}" "${mark:+${mark} }" "$*" "${C_RESET}"
}

ui_info() {
	# --quiet : « n'émet rien sur la sortie standard ». Les lignes d'erreur
	# (ui_err) restent visibles : elles vont sur la sortie d'erreur.
	((${OPT_QUIET:-0} != 0)) && return 0
	ui_tagged "${C_BLUE}" "[INFO]" "$@"
}

ui_ok() {
	# même étiquette que l'information : seule la couleur distingue le succès
	((${OPT_QUIET:-0} != 0)) && return 0
	ui_tagged "${C_GREEN}" "[INFO]" "$@"
}

ui_warn() {
	((${OPT_QUIET:-0} != 0)) && return 0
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
	ui_tagged "${C_RED}" "[ERROR]" "$@" >&2
}

ui_dry() {
	((${OPT_QUIET:-0} != 0)) && return 0
	# Étiquette « DEBUG », même couleur que [INFO] : c'est un plan, pas un
	# avertissement, et le jaune le faisait passer pour une alerte.
	ui_tagged "${C_BLUE}" "DEBUG" "$@"
}

# Plan en deux colonnes : un chemin annoncé par une simulation commence à la
# même colonne que les valeurs du bloc de contexte, pas au bout d'une phrase
# dont la longueur dépend du libellé.
ui_dry_row() {
	((${OPT_QUIET:-0} != 0)) && return 0
	ui_row "${C_BLUE}" "DEBUG" "$1" "$2"
}

# Trace de --verbose : même étiquette que la simulation, même couleur. Le
# journal de run, lui, écrit « DEBUG » depuis toujours (log_debug).
ui_debug() {
	if ((${OPT_VERBOSE:-0} != 0)); then
		ui_tagged "${C_BLUE}" "DEBUG" "$@"
	fi
}

# Question oui/non. En mode non interactif sans --yes : refus (jamais de
# boucle infinie sur stdin).
# Retourne 0 si accepté.
ui_confirm() {
	local question=$1 default=${2:-}
	if ((${OPT_YES:-0} != 0)); then
		# Deux colonnes : la décision est une VALEUR. « Delete 1 snapshot from
		# /…/snapshots/data? → yes (--yes) » se lisait comme une question posée
		# à personne — c'est en réalité l'enregistrement d'une réponse venue du
		# drapeau, et le libellé doit le dire.
		# Sans le « ? » : la ligne enregistre une décision prise, elle ne la pose
		# pas à nouveau.
		log_info_row "confirmed (--yes)" "${question%\?}"
		return 0
	fi
	if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
		ui_warn "${question} → refused: non-interactive run, use --yes"
		return 1
	fi
	# Le défaut est écrit en CAPITALES, comme dans la réponse par défaut d'un
	# shell : on voit ce que fait un « Entrée » sans avoir à le deviner.
	local hint="[yes/no]"
	case ${default} in
	yes) hint="[YES/no]" ;;
	no) hint="[yes/NO]" ;;
	*) : ;;
	esac
	local answer
	# Une ligne vide avant, et la question en GRAS : dans un bloc de lignes
	# alignées, une question qui attend une réponse doit sauter aux yeux — et
	# pas se confondre avec la ligne de résultat qui la précède.
	ui_blank
	while :; do
		printf '%s%s[ ? ] %s %s%s ' \
			"${C_BOLD}" "${C_YELLOW}" "${question}" "${hint}" "${C_RESET}"
		IFS= read -r answer || return 1
		answer=${answer,,}
		case ${answer} in
		o | ou | oui | y | yes) return 0 ;;
		n | non | no) return 1 ;;
		'')
			[[ ${default} == yes ]] && return 0
			return 1
			;;
			*) ;;
		esac
	done
}

# ui_type_confirm QUESTION MOT — confirmation par MOT À RECOPIER.
#
# `--yes` ne l'ignore pas, et c'est le but : une ceinture pour la commande
# destructive qui ne se rattrape pas (vider le dépôt). Un « oui » réflexe, ou
# un `--yes` oublié dans un script, ne suffit donc pas ; il faut recopier le mot
# affiché. Sur une entrée non interactive, la réponse manque : refus.
ui_type_confirm() {
	local question=$1 word=$2 answer
	if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
		ui_warn "${question} → refused: non-interactive run"
		return 1
	fi
	# Même règle que ui_confirm : ligne vide avant, question en gras.
	ui_blank
	printf '%s%s[ ? ] %s (type %s)%s ' \
		"${C_BOLD}" "${C_YELLOW}" "${question}" "${word}" "${C_RESET}"
	IFS= read -r answer || return 1
	[[ ${answer} == "${word}" ]] && return 0
	ui_warn "answer does not match: nothing was deleted."
	return 1
}

# Aligne deux colonnes grossièrement, sans dépendance externe.
# Une ligne « étiquette + libellé + valeur » sur une grille unique : la valeur
# commence toujours à la même colonne, et se replie à cette colonne si elle
# dépasse la largeur du terminal. Un libellé trop long est tronqué avec « … ».
ui_row() {
	local color=$1 tag=$2 label=$3 value=$4
	((${OPT_QUIET:-0} != 0)) && return 0
	_ui_clear_pending
	local -i labelw=${UI_LABELW}
	local label_cell
	label_cell=$(ui_pad "$(ui_fit "${label}" "${labelw}")" "${labelw}")
	local -i indent=$(( UI_TAG_WIDTH + 1 + labelw + 1 ))
	local cols
	printf '%s%s%s %s ' "${color}" "$(ui_tag_pad "${tag}")" "${C_RESET}" "${label_cell}"
	if cols=$(_ui_cols) && [[ -n ${value} ]] && ((${#value} > cols - indent)); then
		_ui_fold "${value}" $((cols - indent)) "${indent}"
	else
		printf '%s\n' "${value}"
	fi
	return 0
}

ui_kv() {
	# --json veut des données, pas une grille : un consommateur qui reçoit des
	# lignes alignées avant son objet n'a rien à en faire. Les autres lignes du
	# même genre (log_info_row, log_title, ui_blank) respectent déjà --json ;
	# celle-ci ne le faisait pas, et le bloc de `schedule install --json`
	# sortait avant le JSON.
	if ((${OPT_QUIET:-0} != 0 || ${OPT_JSON:-0} != 0)); then
		return 0
	fi
	local key=$1 value=$2
	# Même grille que le bloc de contexte du run (étiquette vide : 7 colonnes).
	ui_row "" "      " "${key}" "${value}"
}

# Ramène un texte multi-lignes à UNE ligne propre à afficher.
#
# Une sortie de commande capturée arrive avec ses sauts de ligne, mais aussi ses
# retours chariot : ssh et rsync en émettent. Un CR au milieu d'une ligne de
# rapport renvoie le curseur en colonne 0 et la suite RÉÉCRIT le début — constaté
# sur `doctor`, où « [ERROR] ssh transport » s'affichait «  ERROR] ssh transport ».
# Ce n'était pas le terminal de l'utilisateur : c'était son rapport qui se
# réécrivait par-dessus lui-même.
ui_one_line() {
	local text=$1
	# Les séquences ANSI sont retirées ENTIÈRES, avant que l'octet ESC ne soit
	# effacé : sinon il resterait « [31m », qui s'affiche et casse la colonne.
	local esc=$'\033' colour
	while [[ ${text} =~ ${esc}\[[0-9\;]*[[:alpha:]] ]]; do
		colour=${BASH_REMATCH[0]}
		text=${text//"${colour}"/}
	done
	text=${text//$'\r'/ }          # CR : le coupable, il ne doit jamais ressortir
	text=${text//$'\n'/ }          # saut de ligne
	text=${text//$'\t'/ }          # tabulation : casse la grille
	text=$(printf '%s' "${text}" | tr -d '\000-\010\013-\037\177')
	while [[ ${text} == ' '* ]]; do text=${text# }; done
	while [[ ${text} == *' ' ]]; do text=${text% }; done
	text=${text//  / }             # espaces doublés par les remplacements
	while [[ ${text} == ' '* ]]; do text=${text# }; done
	while [[ ${text} == *' ' ]]; do text=${text% }; done
	printf '%s' "${text}"
}

# Dernière ligne non vide d'une sortie capturée, nettoyée pour l'affichage.
#
# La vraie cause est en DERNIER : un serveur peut précéder ses messages d'une
# bannière de connexion (`####...`), et un rapport qui prend la première ligne
# annonce « unreachable: ######## ». On garde la dernière — celle qui dit
# pourquoi.
ui_last_line() {
	local text=$1 line last=""
	while IFS= read -r line; do
		line=$(ui_one_line "${line}")
		[[ -n ${line} ]] && last=${line}
	done <<<"${text}"
	printf '%s' "${last}"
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

# Exécute une commande longue en affichant son avancement à l'écran et, si
# PROGRESS_FILE est défini, dans un fichier de progression volatile.
# À l'écran seulement sur un terminal, et pas en --quiet / --json / --progress /
# TERM=dumb. Le fichier de progression, lui, est écrit dans tous ces cas : c'est
# ce qui permet de suivre un run lancé par un timer.
# La commande hérite de stdout/stderr : c'est à l'appelant de les rediriger.
# Retourne le code de la commande.

# Exécute une commande sous la ligne d'avancement et rend sa sortie standard.
# Sans cela, une commande dont on veut le texte (un assistant distant, par
# exemple) ne peut pas être décorée : elle tourne dans une substitution de
# commande, sans rien à l'écran, et le run paraît figé pendant des minutes.
# Le tube porte la sortie de la COMMANDE, pas celle de la ligne d'avancement :
# rediriger la fonction entière cachait la ligne elle-même dans le fichier, et
# le calcul d'empreintes restait muet à l'écran pour la deuxième fois.
ui_spin_capture() { # $1=libellé $2=fichier recevant la sortie, puis la commande
	local label=$1 out=$2
	shift 2
	local rc=0
	ui_run_with_spinner "${label}" _ui_capture_to "${out}" "$@" || rc=$?
	return "${rc}"
}

# Exécute une commande en gardant sa sortie standard pour l'appelant.
_ui_capture_to() {
	local f=$1
	shift
	"$@" >"${f}"
}

# Dessinateur d'avancement pour un travail qui ne peut PAS tourner dans un
# sous-shell : ses résultats atterrissent dans des variables du shell courant
# (doctor empile ses lignes puis les imprime d'un coup, largeur alignée). Le
# travail reste donc au premier plan ; seul le chrono tourne à côté. Le
# dessinateur s'arrête de lui-même quand le parent disparaît, sinon un `die`
# laisserait un compteur tourner indéfiniment sur le terminal.
UI_TICKER_PID=""
ui_ticker_start() { # $1=libellé
	UI_TICKER_PID=""
	((UI_TTY != 0)) || return 0
	((${OPT_QUIET:-0} == 0)) || return 0
	((${OPT_JSON:-0} == 0)) || return 0
	((${OPT_PROGRESS:-0} == 0)) || return 0
	[[ ${TERM:-} != dumb ]] || return 0
	local label=$1
	UI_SPINNER_ACTIVE=1
	# Une ligne du MÊME tableau que les autres : étiquette INFO, libellé dans sa
	# colonne, chrono dans la colonne des valeurs (en rouge : c'est le seul
	# élément qui bouge). Chaque trame commence par « \r\033[K » — sans cet
	# effacement, la première s'ajoutait au libellé déjà écrit et le compteur
	# clignotait (il apparaissait, disparaissait, revenait).
	local -i labelw=${UI_LABELW}
	local cell tag
	cell=$(ui_pad "$(ui_fit "${label}" "${labelw}")" "${labelw}")
	tag=$(ui_tag_pad "[INFO]")
	printf '\r\033[K%s%s%s %s %s%7ds%s' \
		"${C_BLUE}" "${tag}" "${C_RESET}" "${cell}" "${C_RED}" 0 "${C_RESET}"
	(
		# La trame 0 est déjà écrite par le père : on attend la seconde suivante
		# avant de redessiner, sinon le premier compteur s'affiche deux fois.
		local -i t=1
		# Le veilleur est `$$`, le PID du CLI lui-même. `$PPID` désignait le
		# PARENT du CLI : dans un sous-shell bash, `$$` garde la valeur du shell
		# principal et `$PPID` celle du grand-parent (vérifié). Un CLI tué ou
		# sorti laissait donc son compteur dessiner toutes les secondes tant que
		# ce parent vivait — la TUI continuait d'afficher « INFO reading (data
		# tree) » pendant des minutes après la fin de la commande.
		# La trame appartient au compteur : il l'efface en partant, même quand
		# c'est un TERM qui l'arrête — MAIS seulement si le CLI vit encore.
		# Après sa mort, l'écran ne lui appartient plus : le père a déjà posé la
		# ligne suivante (« Press Enter to return to the menu… », par exemple),
		# et un effacement tardif l'emporterait, laissant la TUI attendre une
		# touche sans rien demander.
		trap 'kill -0 "$$" 2>/dev/null && printf "\r\033[K"' EXIT
		while kill -0 "$$" 2>/dev/null; do
			sleep 1
			# Une seconde a passé : le CLI peut avoir fini ENTRE-TEMPS. Le
			# revérifier AVANT de dessiner, sinon la dernière trame arrive après
			# le verdict et reste affichée sous « verification: done ».
			kill -0 "$$" 2>/dev/null || break
			printf '\r\033[K%s%s%s %s %s%7ds%s' \
				"${C_BLUE}" "${tag}" "${C_RESET}" "${cell}" "${C_RED}" "${t}" "${C_RESET}"
			t=$((t + 1))
		done
	) &
	UI_TICKER_PID=$!
	return 0
}

ui_ticker_stop() {
	[[ -n ${UI_TICKER_PID:-} ]] || return 0
	kill "${UI_TICKER_PID}" 2>/dev/null || true
	wait "${UI_TICKER_PID}" 2>/dev/null || true
	UI_TICKER_PID=""
	printf '\r\033[K'
	UI_SPINNER_ACTIVE=0
	return 0
}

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
	local -i elapsed=0 rc=0 prev_t=-1 bytes shown_bytes=0 shown_rate=0 num_t=-1
	local -i p_xfr=-1 p_xfr_prev=-1 p_xfr_t=-1 p_xfr_rate=0
	local -i p_bytes=0 p_bytes_prev=0 p_bytes_t=-1 p_bytes_rate=0 p_bytes_shown=0
	local -i p_xfr_shown=0 log_off=0
	if [[ ${PROGRESS_FLOW_FROM:-} == rsync && -n ${PROGRESS_RSYNC_LOG:-} ]]; then
		log_off=$(( $(stat -c %s -- "${PROGRESS_RSYNC_LOG}" 2>/dev/null || printf 0) + 1 ))
	fi
	# Compteur : fichiers écrits par rsync, relu localement depuis son journal.
	local -i entries=0 shown_entries=0 shown_erate=0 ent_t=-1
	local state
	# Dernière durée affichée : la ligne n'est redessinée que lorsque le chrono
	# (ou un compteur, rafraîchi au même moment) change. Pas de glyphe animé :
	# une ligne qui avance déjà par ses valeurs et son chrono n'a pas besoin
	# qu'on la fasse tourner, et dix redessins par seconde pour une frame
	# n'ajoutaient rien.
	local -i drawn=-1
	# SECONDS est remis à zéro le temps de la mesure, puis rendu à sa valeur
	# d'origine augmentée de la durée : les appelants qui chronomètrent avec
	# SECONDS ne voient pas de recul.
	local -i start=${SECONDS}
	SECONDS=0
	# La sortie d'erreur est capturée : sans cela, chaque message du serveur
	# (motd, avertissement rsync) traverse la ligne du spinner et la casse.
	local errf=""
	if ((decorate != 0)); then
		errf=$(mktemp)
		# le sous-shell hérite du drapeau : une ligne écrite depuis la commande
		# efface d'abord la ligne en cours au lieu de s'y accoler
		UI_SPINNER_ACTIVE=1
		# STDIN DÉTACHÉ : un enfant lancé en tâche de fond qui lit le terminal
		# (ssh recopie son entrée standard vers la commande distante) reçoit
		# SIGTTIN et s'arrête — état T. Tout le pipeline s'arrête alors avec lui,
		# et la sauvegarde paraît figée : 32 minutes d'attente, 3 secondes de CPU.
		"$@" 2>"${errf}" </dev/null &
	else
		"$@" </dev/null &
	fi
	local pid=$!
	# Le signal doit ATTEINDRE l'enfant : lancé en tâche de fond, il a SIGINT
	# ignoré (règle de bash pour les processus en arrière-plan). Sans ce
	# relais, un Ctrl-C quittait le script en laissant le ssh — et le calcul
	# d'empreintes côté serveur — tourner dans son coin.
	local prev_int prev_term
	prev_int=$(trap -p INT)
	prev_term=$(trap -p TERM)
	# Le relais tue l'enfant, rend son trap à l'appelant, puis se renvoie le
	# signal : la sortie reste celle que le programme avait prévue.
	# shellcheck disable=SC2064 # pid et les traps sont figés ici, c'est voulu
	# Guillemets simples : le corps est évalué à l'arrivée du signal, pas ici.
	# `pid`, `prev_int` et `prev_term` sont des locales de cette fonction, donc
	# visibles du trap (portée dynamique).
	trap 'kill -TERM "${pid}" 2>/dev/null; eval "${prev_int:-trap - INT}"; kill -INT $$' INT
	trap 'kill -TERM "${pid}" 2>/dev/null; eval "${prev_term:-trap - TERM}"; kill -TERM $$' TERM
	# Afficher au moins une fois, même si la commande rend la main tout de
	# suite : sinon un transfert court ne montre rien du tout.
	while :; do
		elapsed=${SECONDS}
		# Compteurs rafraîchis une fois par seconde : lecture de /proc, donc
		# gratuite, mais dix fois par seconde serait dix fois pour rien.
		if ((num_t < 0 || elapsed > num_t)); then
			# Débit lu chez rsync lui-même quand l'appelant le demande
			# (--info=progress2) : /proc ne voit ni splice ni copy_file_range, et
			# une restauration passait donc pour un transfert nul.
			if [[ ${PROGRESS_FLOW_FROM:-} == rsync && -n ${PROGRESS_RSYNC_LOG:-} ]]; then
				local p_last p_pct p_rate
				p_last=$(tail -c "+${log_off}" -- "${PROGRESS_RSYNC_LOG}" 2>/dev/null |
					tail -c 800 | tr '\r' '\n' | grep -E '[0-9]+%' | tail -1) || p_last=""
				if [[ -n ${p_last} ]]; then
					# On ne reprend PAS le pourcentage de rsync : avec la récursion
					# incrémentale, `to-chk` grandit quand de nouveaux fichiers sont
					# découverts, et le pourcentage redescend. On lit les OCTETS
					# CUMULÉS transférés (premier champ, monotone) et on calcule
					# nous-mêmes le pourcentage et le débit.
					# Les séparateurs de milliers suivent la LOCALE : « 61,524,669B »
					# en anglais, « 61.524.669B » en français. On prend donc le
					# premier champ et on retire les deux formes.
					p_bytes=$(printf '%s' "${p_last}" | awk '{print $1}' |
						tr -d 'B,.') || p_bytes=""
					if [[ ${p_bytes} =~ ^[0-9]+$ ]]; then
						((p_bytes < p_bytes_shown)) && p_bytes=${p_bytes_shown}
						if ((p_bytes_t >= 0 && elapsed > p_bytes_t && p_bytes >= p_bytes_prev)); then
							p_bytes_rate=$(((p_bytes - p_bytes_prev) / (elapsed - p_bytes_t)))
						fi
						p_bytes_prev=${p_bytes}
						p_bytes_t=${elapsed}
						p_bytes_shown=${p_bytes}
						local p_pct=""
						if [[ ${PROGRESS_TOTAL_BYTES:-0} =~ ^[0-9]+$ ]] && ((${PROGRESS_TOTAL_BYTES:-0} > 0)); then
							p_pct="$(((p_bytes * 100) / ${PROGRESS_TOTAL_BYTES:-1}))% · "
						fi
						PROGRESS_FLOW_TEXT="${p_pct}$(fmt_bytes "${p_bytes}" 2) · $(fmt_bytes "${p_bytes_rate}")/s"
					fi
					# Même ligne : « (xfr#1223, to-chk=0/1864) ». Le différentiel
					# d'une seconde à l'autre donne le files/s — utile quand le
					# transfert fait beaucoup d'allers-retours courts.
					if [[ ${PROGRESS_COUNT_FROM:-} == rsync ]]; then
					p_xfr=$(printf '%s' "${p_last}" | grep -oE 'xfr#[0-9]+' | tail -1 |
						tr -dc '0-9') || p_xfr=""
					if [[ ${p_xfr} =~ ^[0-9]+$ ]]; then
						((p_xfr < p_xfr_shown)) && p_xfr=${p_xfr_shown}
						p_xfr_shown=${p_xfr}
						if ((p_xfr_t >= 0 && elapsed > p_xfr_t && p_xfr >= p_xfr_prev)); then
							p_xfr_rate=$(((p_xfr - p_xfr_prev) / (elapsed - p_xfr_t)))
						fi
						p_xfr_prev=${p_xfr}
						p_xfr_t=${elapsed}
						local x_grp x_word="files done"
						x_grp=$(_fmt_thousands "${p_xfr}")
						((p_xfr == 1)) && x_word="file done"
						PROGRESS_COUNT_TEXT="${x_grp} ${x_word} · ${p_xfr_rate}/s"
					fi
					fi
				fi
			fi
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
			if [[ -n ${PROGRESS_COUNT_FILE:-} && -r ${PROGRESS_COUNT_FILE} ]]; then
				entries=$(rsync_written_files "${PROGRESS_COUNT_FILE}")
				if ((ent_t >= 0 && elapsed > ent_t && entries >= shown_entries)); then
					shown_erate=$(((entries - shown_entries) / (elapsed - ent_t)))
				fi
				shown_entries=${entries}
				ent_t=${elapsed}
			fi
		fi
		state=$(fmt_duration "${elapsed}")
		if ((decorate != 0)) && ((elapsed != drawn)); then
			drawn=${elapsed}
			# même préfixe que les autres lignes ([INFO], 6 caractères) : la
			# colonne du libellé reste alignée avec le reste de la sortie.
			# Largeurs fixes sur les nombres : la ligne ne tremble pas.
			# indicateur en fin de ligne : il ne décale plus le libellé, donc la
			# colonne reste stable d'un caractère d'animation à l'autre.
			# Même grille que les lignes libellé/valeur (étiquette sur 30) : la
			# deuxième colonne démarre au même endroit partout. L'indicateur
			# ferme la ligne, il ne décale donc rien.
			# UI_SPIN_BYTES=0 : l'étape n'a pas de débit qui veuille dire quoi que
			# ce soit (collecte de métadonnées) — seul le chrono compte.
			local count_cell="" flow_cell
			# Zéro fichier TERMINÉ pendant qu'un gros fichier passe : le compteur
			# n'a rien à dire, et « 0 files » se lit comme un gel. On n'affiche
			# donc la cellule qu'à partir du premier fichier terminé.
			if [[ -n ${PROGRESS_COUNT_TEXT:-} ]]; then
				count_cell=${PROGRESS_COUNT_TEXT}
			elif [[ -n ${PROGRESS_COUNT_FILE:-} ]] && ((shown_entries > 0)); then
				local grp word="files done"
				grp=$(_fmt_thousands "${shown_entries}")
				((shown_entries == 1)) && word="file done"
				# « done » n'est pas décoratif : le compteur ne voit un fichier
				# qu'une fois TERMINÉ. Pendant le premier gros fichier il valait
				# « 0 files » alors que des Gio circulaient, ce qui se lisait comme
				# un gel.
				count_cell=$(printf '%s %s · %s/s' "${grp}" "${word}" "${shown_erate}")
			fi
			# Deux formes : complète (« … écrits · …/s ») et courte, sans le mot.
			# Sur un terminal étroit, la courte garde les chiffres au lieu de tout perdre.
			local flow_short=""
			if ((${UI_SPIN_BYTES:-1} == 0)); then
				flow_cell=""
				flow_short=""
			elif [[ -n ${PROGRESS_FLOW_TEXT:-} ]]; then
				flow_cell=$(printf '%10s' "${PROGRESS_FLOW_TEXT}")
				flow_short=${flow_cell}
			elif ((shown_bytes == 0 && elapsed >= 5)); then
				# Rien ne circule. Pendant une SAUVEGARDE c'est normal : un
				# instantané dédupliqué ne copie rien, et « links » le dit.
				# Pendant une RESTAURATION, il n'y a pas de déduplication à
				# annoncer — afficher « links » y était un contresens.
				flow_cell=$(printf '%10s' "${UI_SPIN_ZERO_TEXT:-}")
				flow_short=${flow_cell}
			else
				flow_cell=$(printf '%10s written · %s/s' "$(fmt_bytes "${shown_bytes}" 2)" "$(fmt_bytes "${shown_rate}")")
				flow_short=$(printf '%10s · %s/s' "$(fmt_bytes "${shown_bytes}" 2)" "$(fmt_bytes "${shown_rate}")")
			fi
			# La ligne doit tenir dans le terminal : au-delà, elle passe à la ligne
			# et le retour chariot n'efface que la dernière — les restes s'empilent.
			# On sacrifie dans l'ordre : octets, puis largeur du libellé, puis entrées.
			# Le libellé est calé sur la même colonne que le bloc de contexte : une
			# seule grille pour tout le run, sinon les chiffres flottent à gauche.
			# Largeurs FIXES des deux cellules : prises sur le contenu courant, elles
			# changeraient de largeur à chaque changement de valeur et feraient danser
			# toutes les colonnes de droite (1 086 entrées · 1/s, puis · 12/s).
			local -i cols avail fixed labelw=${UI_LABELW} wc=33 wf
			local count_ok=1 flow_mode=2 # 2 : complète, 1 : courte, 0 : absente
			((${UI_SPIN_BYTES:-1} == 0)) && flow_mode=0
			[[ -n ${count_cell} ]] || count_ok=0
			cols=$(_ui_cols 2>/dev/null) || cols=0
			((cols > 0)) || cols=100
			avail=$((cols - 1))
			fixed=$((UI_TAG_WIDTH + 1 + 1 + 7 + 1 + 1))
			while :; do
				# largeur FIXE : prise sur le contenu, la colonne de droite danserait
				# à chaque changement de valeur (0 B, puis 160.00 KiB)
				case ${flow_mode} in
				2 | 1) wf=28 ;;
				*) wf=0 ;;
				esac
				local -i need=$((fixed + labelw))
				((count_ok)) && need=$((need + wc + 1))
				((flow_mode > 0)) && need=$((need + wf + 1))
				((need <= avail)) && break
				if ((flow_mode == 2 && wf > 0 && ${#flow_short} < ${#flow_cell})); then
					flow_mode=1
				elif ((flow_mode > 0)); then
					flow_mode=0
				elif ((labelw > 16)); then
					labelw=$((labelw - 4))
				elif ((count_ok)); then
					count_ok=0
				else
					break
				fi
			done
			((flow_mode == 1)) && flow_cell=${flow_short}
			printf '\r%s%s%s %s' "${C_BLUE}" "$(ui_tag_pad "[INFO]")" "${C_RESET}" \
				"$(ui_pad "$(ui_fit "${label}" "${labelw}")" "${labelw}")"
			((count_ok)) && printf ' %s' "$(ui_pad "${count_cell}" "${wc}")"
			((flow_mode > 0)) && printf ' %s' "$(ui_pad "${flow_cell}" "${wf}")"
			printf ' %s%7s%s\033[K' "${C_RED}" "${state}" "${C_RESET}"
		fi
		# toutes les 5 s : trace dans le fichier de progression
		if [[ -n ${progress} ]] && ((prev_t < 0 || elapsed - prev_t >= 5)); then
			# Même information que l'écran : un run dédupliqué n'écrit presque
			# aucun octet, et « 0 B/s » ferait croire à un gel dans le journal.
			local pcount="-" pflow grp
			# Le compte peut venir de rsync (xfr#) quand l'appelant le demande.
			[[ -n ${PROGRESS_COUNT_TEXT:-} ]] && pcount=${PROGRESS_COUNT_TEXT}
			if [[ -n ${PROGRESS_COUNT_FILE:-} ]] && ((shown_entries > 0)); then
				local word="files done"
				grp=$(_fmt_thousands "${shown_entries}")
				((shown_entries == 1)) && word="file done"
				# Même vocabulaire qu'à l'écran : un fichier n'est compté qu'une
				# fois terminé. À zéro, la colonne reste vide plutôt que
				# d'annoncer « 0 files » pendant tout le transfert d'un gros
				# fichier.
				pcount=$(printf '%s %s · %s/s' "${grp}" "${word}" "${shown_erate}")
			fi
			if [[ -n ${PROGRESS_FLOW_TEXT:-} ]]; then
				pflow=${PROGRESS_FLOW_TEXT}
			elif ((shown_bytes == 0 && elapsed >= 5)); then
				pflow=${UI_SPIN_ZERO_TEXT:-}
			else
				pflow="$(fmt_bytes "${shown_bytes}" 2) written · $(fmt_bytes "${shown_rate}")/s"
			fi
			# Colonnes de largeur FIXE, et les mêmes sur les trois formes de
			# ligne (en cours, terminée). Sans cela, un débit long
			# (« 101.12 KiB written · 102.4 KiB/s ») décalait la dernière colonne,
			# et les lignes « finished » n'avaient pas la même grille.
			# Largeurs mesurées sur les cas extrêmes : 32 (libellé le plus long),
			# 34 (« 600 626 files done · 9999/s » au plus large), 40 (« 1024.00 MiB written ·
			# 1024.0 MiB/s »).
			# `ui_pad` compte les CARACTÈRES, pas les octets : « … » et « · » en
			# font trois et deux, et un padding en octets décalait la colonne
			# d'une ligne à l'autre.
			printf '%s | %s | %s | %s | %s\n' \
				"$(now_local)" "$(ui_fit "${label}" 32)" \
				"$(ui_pad "${pcount}" 34)" "$(ui_pad "${pflow}" 40)" "${state}" \
				>>"${progress}" 2>/dev/null || true
			prev_t=${elapsed}
		fi
		kill -0 "${pid}" 2>/dev/null || break
		sleep 0.1
	done
	wait "${pid}" || rc=$?
	if ((decorate != 0)); then
		printf '\r\033[K'
		UI_SPINNER_ACTIVE=0
	fi
	if [[ -n ${progress} ]]; then
		# `--info=progress2` ne compte que les octets ÉCRITS : les liens durs
		# recréés ne sont jamais transférés, donc le rapport au total mesuré
		# plafonne (87 % sur un arbre système complet, 2 Gio de liens durs).
		# Le transfert est fini et réussi : la dernière ligne doit le dire à
		# 100 %, sinon elle se lit comme un run interrompu.
		local fin_flow="-"
		if ((rc == 0)) && [[ ${PROGRESS_FLOW_FROM:-} == rsync ]] &&
			[[ ${PROGRESS_TOTAL_BYTES:-0} =~ ^[0-9]+$ ]] && ((${PROGRESS_TOTAL_BYTES:-0} > 0)); then
			local -i fin_avg=0
			((elapsed > 0 && p_bytes_shown > 0)) && fin_avg=$((p_bytes_shown / elapsed))
			fin_flow="100%"
			((${p_bytes_shown:-0} > 0)) && fin_flow+=" · $(fmt_bytes "${p_bytes_shown}" 2) · $(fmt_bytes "${fin_avg}")/s"
		fi
		printf '%s | %s | %s | %s | %s\n' \
			"$(now_local)" "$(ui_fit "${label}" 32)" \
			"$(ui_pad "-" 34)" "$(ui_pad "${fin_flow}" 40)" \
			"finished: code ${rc} after ${state}" >>"${progress}" 2>/dev/null || true
	fi
	SECONDS=$((start + elapsed))
	# Les traps de l'appelant reprennent la main : le suivant ne doit pas
	# hériter du relais de cet appel.
	eval "${prev_int:-trap - INT}"
	eval "${prev_term:-trap - TERM}"
	if [[ -n ${errf} ]]; then
		if [[ -s ${errf} ]]; then
			# La sortie d'erreur de l'enfant contient la bannière de pam_motd de
			# la session ssh : elle est faite de lignes « # » et n'a rien à faire
			# au milieu du récapitulatif d'un transfert. Le reste passe — mais pas
			# les lignes VIDES qui restent après ce filtrage : elles sortaient
			# comme une ligne blanche au milieu du bloc de vérification.
			grep -v '^#' -- "${errf}" 2>/dev/null |
				grep -v '^[[:space:]]*$' || true
		fi
		rm -f -- "${errf}"
	fi
	return "${rc}"
}
