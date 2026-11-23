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
# [INFO], [ OK ] et [WARN]. Sans largeur commune, chaque ligne d'erreur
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
ui_title() {
	if ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	printf '%s%s%s\n' "${C_BOLD}${C_BLUE}" "$*" "${C_RESET}"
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

ui_step() {
	((${OPT_QUIET:-0} != 0)) && return 0
	ui_tagged "${C_BOLD}" ">>>" "$@"
}

ui_dry() {
	((${OPT_QUIET:-0} != 0)) && return 0
	# Étiquette « DEBUG », même couleur que [INFO] : c'est un plan, pas un
	# avertissement, et le jaune le faisait passer pour une alerte.
	ui_tagged "${C_BLUE}" "DEBUG" "$@"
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
	local question=$1
	if ((${OPT_YES:-0} != 0)); then
		ui_info "${question} → yes (--yes)"
		return 0
	fi
	if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
		ui_warn "${question} → refused: non-interactive run, use --yes"
		return 1
	fi
	local answer
	while :; do
		printf '%s[ ? ]%s %s [yes/no] ' "${C_YELLOW}" "${C_RESET}" "${question}"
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
	if ((${OPT_QUIET:-0} != 0)); then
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
# Séparateur de milliers, sans fork : 41340 → 41 340. La boucle sed utilisée
# avant réinsérait une espace à chaque passe (« 4 1 340 »), parce que le motif
# n'était pas ancré à droite.
_fmt_thousands() {
	local n=${1:-0} out=""
	[[ ${n} =~ ^[0-9]+$ ]] || { printf '%s' "${n}"; return 0; }
	while ((${#n} > 3)); do
		out=" ${n: -3}${out}"
		n=${n:0:${#n}-3}
	done
	printf '%s%s' "${n}" "${out}"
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
			local count_cell="" flow_cell
			if [[ -n ${PROGRESS_COUNT_FILE:-} ]]; then
				local grp word="files"
				grp=$(_fmt_thousands "${shown_entries}")
				((shown_entries == 1)) && word="file"
				# contenu laissé à sa longueur naturelle : la colonne est tenue par
				# ui_pad, pas par des largeurs internes qui laissent des trous
				# Le compteur commence à la même colonne que les valeurs du bloc de
				# contexte : une seule grille pour tout le run.
				count_cell=$(printf '%s %s · %s/s' "${grp}" "${word}" "${shown_erate}")
			fi
			# Deux formes : complète (« … écrits · …/s ») et courte, sans le mot.
			# Sur un terminal étroit, la courte garde les chiffres au lieu de tout perdre.
			local flow_short=""
			if ((shown_bytes == 0 && elapsed >= 5)); then
				# rien ne circule : snapshot dédupliqué, seul le nombre de fichiers compte
				flow_cell=$(printf '%10s' "links")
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
			local -i cols avail fixed labelw=${UI_LABELW} wc=28 wf
			local count_ok=1 flow_mode=2 # 2 : complète, 1 : courte, 0 : absente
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
			printf ' %7s\033[K' "${state}"
		fi
		# toutes les 5 s : trace dans le fichier de progression
		if [[ -n ${progress} ]] && ((prev_t < 0 || elapsed - prev_t >= 5)); then
			# Même information que l'écran : un run dédupliqué n'écrit presque
			# aucun octet, et « 0 B/s » ferait croire à un gel dans le journal.
			local pcount="" pflow grp
			if [[ -n ${PROGRESS_COUNT_FILE:-} ]]; then
				grp=$(_fmt_thousands "${shown_entries}")
				pcount=$(printf '%s files · %s/s' "${grp}" "${shown_erate}")
			fi
			if ((shown_bytes == 0 && elapsed >= 5)); then
				pflow="links"
			else
				pflow="$(fmt_bytes "${shown_bytes}" 2) written · $(fmt_bytes "${shown_rate}")/s"
			fi
			printf '%s | %s | %s | %s | %s\n' \
				"$(now_local)" "$(ui_pad "$(ui_fit "${label}" 30)" 30)" \
				"$(ui_pad "${pcount}" 26)" "$(ui_pad "${pflow}" 18)" "${state}" \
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
		printf '%s | %-42s | finished: code %d after %s\n' \
			"$(now_local)" "${label}" "${rc}" "${state}" >>"${progress}" 2>/dev/null || true
	fi
	SECONDS=$((start + elapsed))
	if [[ -n ${errf} ]]; then
		if [[ -s ${errf} ]]; then
			cat -- "${errf}"
		fi
		rm -f -- "${errf}"
	fi
	return "${rc}"
}
