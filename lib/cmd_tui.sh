# shellcheck enable=all
# shellcheck shell=bash
#
# TUI Gum : menus et actions interactifs. Aucune logique métier ici : chaque
# action appelle la CLI (même processus binaire, mêmes options globales), ce
# qui garantit un comportement identique en ligne de commande et en TUI.
#
# Les textes viennent de lib/tui-i18n.sh (share/backupsystemNG/tui/*.conf) : la
# TUI parle la langue de l'utilisateur, la CLI reste en anglais. Aucune chaîne
# affichée ici n'est écrite en dur.
#
# Les libellés étant traduits, ils ne servent JAMAIS à reconnaître un choix :
# `_tui_choice_index` rend la POSITION de la ligne choisie, et le code décide
# sur ce nombre. Comparer le texte marchait tant qu'il était anglais.
#
# Glyphes Nerd Font activés par défaut ; --ascii ou BSNG_TUI_PLAIN=1 pour un
# terminal sans police patchée.

# --- icônes ---------------------------------------------------------------
_tui_icons() {
	if ((${OPT_ASCII:-0} != 0)) || [[ ${BSNG_TUI_PLAIN:-0} == 1 ]]; then
		TUI_BACKUP="[B]"
		TUI_RESTORE="[R]"
		TUI_SNAPS="[S]"
		TUI_VERIFY="[V]"
		TUI_PRUNE="[X]"
		TUI_ARCHIVE="[A]"
		TUI_CLOUD="[C]"
		TUI_CLOCK="[T]"
		TUI_GEAR="[G]"
		TUI_DOCTOR="[D]"
		TUI_FILE="[F]"
		TUI_REPO="[I]"
		TUI_PLUS="[N]"
		TUI_EXIT="[Q]"
		TUI_SYS="[S]"
		TUI_DATA="[D]"
		TUI_ALL="[*]"
		TUI_CHECK="[+]"
		TUI_ERR="[!]"
		TUI_INFO="[i]"
		TUI_ARROW=">"
		TUI_SHIELD="[*]"
	else
		# Font Awesome (plage PUA stable des Nerd Fonts)
		TUI_BACKUP=$'\uf0c7'  # floppy-o
		TUI_RESTORE=$'\uf019' # download
		TUI_SNAPS=$'\uf0a0'   # hdd-o
		TUI_VERIFY=$'\uf058'  # check-circle
		TUI_PRUNE=$'\uf014'   # trash-o
		TUI_ARCHIVE=$'\uf187' # archive
		TUI_CLOUD=$'\uf0ee'   # cloud-upload
		TUI_CLOCK=$'\uf017'   # clock-o
		TUI_GEAR=$'\uf013'    # gear
		TUI_DOCTOR=$'\uf0fa'  # medkit
		TUI_FILE=$'\uf15b'    # file
		TUI_REPO=$'\uf1c0'    # database
		TUI_PLUS=$'\uf067'    # plus
		TUI_EXIT=$'\uf08b'    # sign-out
		TUI_SYS=$'\uf0a0'     # hdd-o
		TUI_DATA=$'\uf015'    # home
		TUI_ALL=$'\uf00c'     # check
		TUI_CHECK=$'\uf058'   # check-circle
		TUI_ERR=$'\uf071'     # exclamation-triangle
		TUI_INFO=$'\uf05a'    # info-circle
		TUI_ARROW=$'\uf054'   # chevron-right
		# Le glyphe du produit, le même que la CLI au titre d'un run : « ⧉ »,
		# deux carrés accolés — les deux arbres, system et data. ui_glyph ne le
		# rend que s'il est sûr (UTF-8, vrai terminal, police qui le fournit) ;
		# sinon on garde le bouclier, plutôt qu'un carré vide dans l'en-tête.
		TUI_SHIELD=$(ui_glyph 2>/dev/null) || TUI_SHIELD=""
		[[ -n ${TUI_SHIELD} ]] || TUI_SHIELD=$'\uf132'  # shield
	fi
}

# --- primitives -----------------------------------------------------------

# Une ligne de menu : l'icône, deux espaces, le libellé traduit.
tui_item() {
	printf '%s  %s' "$1" "$2"
}

# Arguments tels qu'on pourrait les retaper. Un argument VIDE s'écrit '' — sans
# quoi « --prune-calendar-system  --prune-calendar-data » laisse croire que le
# drapeau n'a pas de valeur et va avaler le suivant. Les valeurs à espaces ou à
# jokers sont entre guillemets, comme dans un shell.
_tui_args_render() {
	local a out=""
	for a in "$@"; do
		case ${a} in
		'') out+="'' " ;;
		*[[:space:]*?[]*) out+="'${a}' " ;;
		*) out+="${a} " ;;
		esac
	done
	printf '%s' "${out% }"
}

# Écran propre : le menu se redessine sous son en-tête, jamais sous la sortie
# de l'action précédente. Séquence ANSI plutôt que `clear` : pas de binaire à
# chercher, et le même effet sur tous les terminaux qui savent effacer.
_tui_clear() {
	printf '\033[2J\033[H'
}

# La couleur d'accent du mode : bleu pour le dépôt du COMPTE (`--user`), rose
# pour la machine (root). Le cadre de l'en-tête ET le curseur des menus la
# suivent — un menu rose sous un cadre bleu jurerait, et deux TUI identiques au
# pixel près pour deux dépôts différents, c'est la confusion qui fait restaurer
# le mauvais. Une seule source, donc : un nouvel élément qui prend l'accent
# l'appelle, et changer teinte = changer ce nombre.
_tui_accent() {
	if user_mode_on; then
		printf '39\n'
	else
		printf '212\n'
	fi
}

_tui_header() {
	local title=$1 colour
	colour=$(_tui_accent)
	# Le titre nomme le mode : une couleur seule ne se lit ni dans un journal ni
	# dans une capture en noir et blanc.
	if user_mode_on; then
		title+=" · --user"
	fi
	gum style --border double --border-foreground "${colour}" --foreground "${colour}" \
		--padding "0 2" --margin "1 0" --bold " ${TUI_SHIELD}  ${title} "
}

_tui_choose() {
	local header=$1 accent
	shift
	accent=$(_tui_accent)
	gum choose --header "${header}" --height 14 \
		--cursor "${TUI_ARROW} " --cursor.foreground "${accent}" \
		--selected.foreground "${accent}" "$@"
}

# Position (0-based) de la ligne choisie dans les libellés passés. -1 si gum a
# rendu autre chose — un libellé traduit ne peut pas être comparé au texte du
# code, seule sa position est stable.
_tui_choice_index() {
	local choice=$1 item
	local -i idx=0
	shift
	for item in "$@"; do
		if [[ ${item} == "${choice}" ]]; then
			printf '%s\n' "${idx}"
			return 0
		fi
		idx=$((idx + 1))
	done
	# Toujours 0 : un appelant ferait `idx=$(...)` sous set -e, et un code de
	# retour non nul y passerait pour un défaut imprévu (piège ERR). C'est -1,
	# la valeur, qui dit « introuvable ».
	printf '%s\n' -1
	return 0
}

_tui_confirm() {
	local question=$1
	local -i default=${2:-0}
	local -a answers=(--affirmative "$(t_t confirm.yes)" --negative "$(t_t confirm.no)")
	if ((default != 0)); then
		gum confirm "${answers[@]}" --default "${question}"
	else
		gum confirm "${answers[@]}" "${question}"
	fi
}

_tui_input() {
	local prompt=$1
	local default=${2:-}
	gum input --prompt "${prompt}" --value "${default}" --width 50
}

# Un calendrier systemd valide ? Même juge que la CLI (systemd-analyze), pour
# que le refus arrive ici, à la frappe, et non après la composition d'une
# commande vouée à l'échec. Sans l'outil, on laisse la CLI trancher.
_tui_calendar_ok() {
	have_cmd systemd-analyze || return 0
	systemd-analyze calendar -- "$1" >/dev/null 2>&1
}

# Saisie d'un calendrier : la valeur est VALIDÉE et redemandée tant qu'elle ne
# l'est pas. Vide = pas de minuterie (ce n'est pas une erreur). La réponse est
# posée dans TUI_CALENDAR, pas sur la sortie : les messages d'aide passent par
# l'écran, et une fonction qui écrit son aide sur stdout ne peut pas être
# capturée par `x=$(...)`.
_tui_calendar_input() {
	local prompt=$1 default=$2 answer
	TUI_CALENDAR=""
	while :; do
		answer=$(_tui_input "${prompt} " "${default}") || return 1
		if [[ -z ${answer} ]]; then
			TUI_CALENDAR=""
			return 0
		fi
		if _tui_calendar_ok "${answer}"; then
			TUI_CALENDAR=${answer}
			return 0
		fi
		_tui_fail "$(t_t schedule.calendar_invalid "${answer}")"
		# La valeur fautive reste dans le champ : on la corrige au lieu de la
		# retaper de zéro.
		default=${answer}
	done
}

# Reprend le premier plan du terminal quand il appartient à un groupe MORT.
# C'est le piège déjà payé par `_dest_tty_exec` (ssh, sudo) : les écritures
# passent — TOSTOP est éteint — mais la lecture suivante reçoit SIGTTIN, le
# processus s'arrête, et plus aucune touche n'arrive. La console affiche alors
# son invite et ne répond plus : c'est exactement « appuyer sur Entrée ne fait
# rien ». On ne vole le terminal qu'à un groupe disparu, jamais au shell de
# l'utilisateur.
_tui_tty_claim() {
	have_cmd python3 || return 0
	python3 - 2>/dev/null <<'PY' || true
import os
import signal

try:
    fd = os.open("/dev/tty", os.O_RDWR)
except OSError:
    raise SystemExit(0)

pgrp = os.getpgrp()
try:
    fg = os.tcgetpgrp(fd)
except OSError:
    raise SystemExit(0)

if fg == pgrp:
    raise SystemExit(0)

# Le groupe de premier plan n'est pas le nôtre : on ne le reprend que s'il a
# disparu. Vivant, il appartient à un vrai travail au premier plan.
if os.path.exists("/proc/%d" % fg):
    raise SystemExit(0)

try:
    with open(os.path.join(os.environ.get("TMPDIR", "/tmp"), "backupsystemNG-tui.log"), "a") as log:
        log.write("reclaimed terminal foreground: dead group %d, ours %d\n" % (fg, pgrp))
except OSError:
    pass

signal.signal(signal.SIGTTOU, signal.SIG_IGN)
try:
    os.tcsetpgrp(fd, pgrp)
except OSError:
    pass
PY
}

# Un gum resté en vie tient le terminal : c'est lui qui reçoit les touches à
# notre place, et la console paraît figée alors que l'invite est bien affichée.
# La TUI n'a jamais deux gum à la fois — au moment d'attendre une touche, tout
# gum de notre groupe de processus est donc un orphelin (son sous-shell est
# mort, il a été reparenté, mais il lit encore le terminal). On le retire.
# $1 = moment, pour le journal de diagnostic.
_tui_reap_gum() {
	local p nous
	nous=$(ps -o pgid= -p "$$" 2>/dev/null | tr -d ' ' || true)
	[[ -n ${nous} ]] || return 0
	for p in $(pgrep -x gum 2>/dev/null || true); do
		[[ $(ps -o pgid= -p "${p}" 2>/dev/null | tr -d ' ') == "${nous}" ]] || continue
		kill -TERM "${p}" 2>/dev/null || continue
		printf 'killed stale gum %s (%s)\n' "${p}" "${1:-?}" \
			>>"${TMPDIR:-/tmp}/backupsystemNG-tui.log" 2>/dev/null || true
	done
}

# Attend une touche. Lue sur le TERMINAL, pas sur l'entrée standard : le run
# lancé juste avant peut l'avoir consommée, et sous sudo (`use_pty` depuis
# 1.9.14) l'entrée passe par un proxy — /dev/tty est ce que l'utilisateur
# frappe, dans tous les cas.
_tui_pause() {
	printf '\n'
	_tui_reap_gum pause
	_tui_tty_claim
	read -r -p "  ${TUI_INFO}  $(t_t tui.press_enter) " _ </dev/tty || true
	printf '\n'
}

_tui_say() {
	gum style --foreground 245 --padding "0 1" "$@"
}

_tui_ok() {
	gum style --foreground 2 --padding "0 1" "${TUI_CHECK}  $*"
}

_tui_fail() {
	gum style --foreground 1 --padding "0 1" "${TUI_ERR}  $*"
}

# Lance la CLI avec les options globales héritées. $1 est une CLÉ de catalogue
# (action.backup…), pas une phrase : c'est elle qui est traduite.
_tui_run() {
	local description
	description=$(t_t "$1")
	shift
	local -i rc=0
	"${TUI_BIN}" "${TUI_ARGS[@]}" "$@" || rc=$?
	# Publié pour les rares actions qui doivent réagir à un échec avant de
	# proposer la suite (l'aperçu d'élagage, par exemple).
	TUI_LAST_RC=${rc}
	if ((rc == 0)); then
		printf '\n'
		_tui_ok "${description}: $(t_t run.done)"
	else
		printf '\n'
		_tui_fail "${description}: $(t_t run.failed "${rc}")"
	fi
	# 0, et pas le code de la commande : la TUI a DÉJÀ dit l'échec, et elle doit
	# revenir au menu. Rendre un code non nul réveillait le piège ERR du point
	# d'entrée (« unexpected failure (code 2, line …): return "${rc}" ») qui
	# terminait la TUI — un `backup --only system` refusé fermait tout.
	return 0
}

# Lance la CLI et affiche sa sortie dans le pager de gum.
_tui_paged() {
	local tmp
	tmp=$(mktemp)
	local -i rc=0
	"${TUI_BIN}" "${TUI_ARGS[@]}" "$@" >"${tmp}" 2>&1 || rc=$?
	TUI_LAST_RC=${rc}
	gum pager <"${tmp}"
	rm -f -- "${tmp}"
	if ((rc != 0)); then
		_tui_fail "$(t_t run.failed "${rc}")"
	fi
	# Même règle que _tui_run : l'échec est dit, le menu reste.
	return 0
}

# --- actions --------------------------------------------------------------

_tui_backup() {
	local choice parts="" tag
	# Deux familles, chacune avec ses métadonnées — qui ne se demandent pas.
	# « All » n'est pas une partie : c'est l'absence de --only.
	# Une famille désactivée n'est PAS proposée : `backup --only system` sur un
	# BACKUP_SYSTEM=false est un refus d'usage (code 2), et la TUI n'a aucune
	# raison de composer une commande vouée au refus.
	local -i sys_on=1 data_on=1
	# En --user la famille système n'existe pas : le mode ne sauvegarde que le
	# home, et `backup --only system` y est un refus d'usage (code 2). On ne
	# propose donc jamais une commande vouée au refus.
	if user_mode_on; then
		sys_on=0
	fi
	is_true "${CFG[BACKUP_SYSTEM]:-true}" || sys_on=0
	is_true "${CFG[BACKUP_DATA]:-true}" || data_on=0
	if ((sys_on == 0)) && ((data_on == 0)); then
		_tui_fail "$(t_t backup.both_off)"
		_tui_pause
		return 0
	elif ((sys_on != 0)) && ((data_on != 0)); then
		local -a choices=(
			"$(tui_item "${TUI_ALL}" "$(t_t backup.all)")"
			"$(tui_item "${TUI_SYS}" "$(t_t backup.system)")"
			"$(tui_item "${TUI_DATA}" "$(t_t backup.data)")"
		)
		choice=$(_tui_choose "$(t_t backup.question)" "${choices[@]}") || return 0
		case $(_tui_choice_index "${choice}" "${choices[@]}") in
		0) parts="" ;;
		1) parts="system" ;;
		2) parts="data" ;;
		*) return 0 ;;
		esac
	elif ((sys_on != 0)); then
		_tui_say "$(t_t backup.only_system)"
		parts="system"
	else
		_tui_say "$(t_t backup.only_data)"
		parts="data"
	fi

	tag=$(_tui_input "$(t_t backup.tag) " "") || return 0

	local -a args=(backup)
	if [[ -n ${parts} ]]; then
		args+=(--only "${parts}")
	fi
	if [[ -n ${tag} ]]; then
		args+=(--tag "${tag}")
	fi
	# CHECKSUMS a trois états : le libellé dit ce que « selon la configuration »
	# veut dire, pour que le choix reste lisible sans ouvrir le fichier.
	local ck
	local -a ck_items=(
		"$(tui_item "${TUI_INFO}" "$(t_t backup.checksums_config "${CFG[CHECKSUMS]:-false}")")"
		"$(tui_item "${TUI_VERIFY}" "$(t_t backup.checksums_all)")"
	)
	ck=$(_tui_choose "$(t_t backup.checksums)" "${ck_items[@]}") || return 0
	case $(_tui_choice_index "${ck}" "${ck_items[@]}") in
	1) args+=(--checksums) ;;
	*) ;;
	esac
	if _tui_confirm "$(t_t backup.dry)"; then
		args+=(--dry-run)
	fi

	_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
	if ! _tui_confirm "$(t_t backup.start)" 1; then
		return 0
	fi
	_tui_run action.backup "${args[@]}"
	_tui_pause
}

# Liste des snapshots des DEUX arbres, pour les SÉLECTEURS de la TUI : lignes
# « famille<TAB>identifiant<TAB>latest », dans l'ordre du CLI. La donnée vient de
# `list --json`, pas d'une relecture du dépôt par la TUI : c'est la CLI qui sait
# ce qu'est un snapshot, et deux façons de le lire finissent toujours par
# diverger (la TUI mesurait chaque arbre par un `du` distant pour un chiffre que
# `list` lit dans le manifeste).
_tui_snapshot_rows() {
	"${TUI_BIN}" "${TUI_ARGS[@]}" list --json 2>/dev/null |
		sed 's/},{/}\n{/g' |
		sed -n 's/.*"id":"\([^"]*\)","family":"\([^"]*\)".*"latest":\([a-z]*\).*/\2\t\1\t\3/p'
}

_tui_restore() {
	local -a rows=()
	ui_ticker_start "$(t_t snapshots.reading)"
	mapfile -t rows < <(_tui_snapshot_rows)
	ui_ticker_stop
	if ((${#rows[@]} == 0)); then
		_tui_fail "$(t_t restore.none)"
		_tui_pause
		return 0
	fi

	local latest_mark
	latest_mark=$(t_t restore.latest)
	local -a items=()
	local row fam id latest label
	local -A latest_of=()
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		# Le CLI a déjà dit lesquels sont « latest » : la TUI ne le redemande pas.
		latest=${row##*$'\t'}
		id=${id%%$'\t'*}
		# `latest` n'est qu'un témoin pour le libellé : la ligne suivante garde
		# l'identifiant SEUL, comme avant l'ajout du troisième champ.
		label=$(tui_item "${TUI_SNAPS}" "${fam}  ${id}")
		if [[ ${id} == "${latest}" ]]; then
			label+=" ${latest_mark}"
		fi
		items+=("${label}")
	done

	local choice
	choice=$(_tui_choose "$(t_t restore.which)" "${items[@]}") || return 0
	row=${choice#*  }
	row=${row%" ${latest_mark}"}
	fam=${row%%  *}
	id=${row##*  }

	# Le menu ne propose que la partie de l'arbre choisi : elle porte son nom.
	local part_choice part
	local -a part_items part_names
	if user_mode_on; then
		# --user restaure la famille data seule : « tout » et « système » y
		# sont refusés (code 2), et le dépôt du compte ne porte que data.
		part_items=("$(tui_item "${TUI_DATA}" "$(t_t restore.data)")")
		part_names=(data)
	elif [[ ${fam} == "data" ]]; then
		part_items=(
			"$(tui_item "${TUI_ALL}" "$(t_t restore.all_data)")"
			"$(tui_item "${TUI_DATA}" "$(t_t restore.data)")"
		)
		part_names=(all data)
	else
		part_items=(
			"$(tui_item "${TUI_ALL}" "$(t_t restore.all_system)")"
			"$(tui_item "${TUI_SYS}" "$(t_t restore.system)")"
		)
		part_names=(all system)
	fi
	part_choice=$(_tui_choose "$(t_t restore.part)" "${part_items[@]}") || return 0
	local -i pidx
	pidx=$(_tui_choice_index "${part_choice}" "${part_items[@]}")
	((pidx >= 0 && pidx < ${#part_names[@]})) || return 0
	part=${part_names[${pidx}]}

	local -a args=(restore --snapshot "${id}" --part "${part}")
	local target=""

	if [[ ${part} == "data" ]]; then
		local -a srcs=()
		mapfile -t srcs < <(config_sources)
		if ((${#srcs[@]} == 0)); then
			_tui_fail "$(t_t restore.no_path)"
			_tui_pause
			return 0
		fi
		if ((${#srcs[@]} > 1)); then
			local src_choice
			src_choice=$(_tui_choose "$(t_t restore.source)" "${srcs[@]}") || return 0
			args+=(--source "${src_choice}")
		fi
	fi

	if [[ ${part} == "all" ]]; then
		_tui_say "$(t_t restore.configured "${CFG[RESTORE_DIR_SYSTEM]}" "${CFG[RESTORE_DIR_DATA]}")"
	else
		case ${part} in
		system) target=${CFG[RESTORE_DIR_SYSTEM]} ;;
		data) target=${CFG[RESTORE_DIR_DATA]} ;;
		*) ;;
		esac
		target=$(_tui_input "$(t_t restore.dir) " "${target}") || return 0
		args+=(--to "${target}")
	fi

	if _tui_confirm "$(t_t restore.mkdir)"; then
		args+=(--mkdir)
	fi

	_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
	if ! _tui_confirm "$(t_t restore.start)"; then
		return 0
	fi
	_tui_run action.restore "${args[@]}"
	_tui_pause
}

# Identifiants des snapshots du dépôt, du plus récent au plus ancien, une fois
# chacun. Même source que le tableau (`list --json`, donc les manifestes) : la
# liste de choix ne peut pas contredire ce que l'utilisateur vient de lire. Un
# run sans --only écrit le MÊME identifiant dans les deux arbres : une entrée,
# et `delete backups ID` l'enlève des deux — comme la CLI sans --part.
#
# Un dépôt vide n'est pas une erreur : la fonction rend 0 et ne dit rien. Sans
# le `|| true`, le `grep` qui ne trouve rien rendait 1, `pipefail` le propageait,
# et un appelant sous `set -e` mourait sur un dépôt sans snapshot.
_tui_snapshot_ids() {
	{
		"${TUI_BIN}" "${TUI_ARGS[@]}" list --json 2>/dev/null |
			grep -o '"id":"[^"]*"' |
			sed -e 's/^"id":"//' -e 's/"$//' |
			sort -ru
	} || true
}

_tui_snapshots() {
	# Rien à redessiner : `list` EST le tableau. La TUI le lance et le page,
	# comme le ferait l'utilisateur au terminal — mêmes colonnes, mêmes
	# chiffres, même message quand il n'y a aucun snapshot.
	_tui_paged list

	# Supprimer un snapshot manquait : la seule voie était l'élagage, qui ne dit
	# pas « celui-là ». La question posée ensuite est celle de la CLI (défaut
	# « non »), donc un Entrée de trop ne supprime rien — et il n'y a pas deux
	# confirmations pour le même geste.
	local -a ids=()
	mapfile -t ids < <(_tui_snapshot_ids)
	if ((${#ids[@]} == 0)); then
		_tui_say "$(t_t snaps.none)"
		_tui_pause
		return 0
	fi
	local picked
	picked=$(_tui_choose "$(t_t snaps.pick)" "${ids[@]}") || {
		_tui_pause
		return 0
	}
	if [[ -z ${picked} ]]; then
		_tui_pause
		return 0
	fi
	# La TUI pose la question, la CLI reçoit `--yes` : c'est la convention de tous
	# les gestes destructeurs d'ici (l'élagage fait pareil), et elle évite un
	# `gum confirm` imbriqué dans le menu qui vient de se fermer.
	if ! _tui_confirm "$(t_t snaps.confirm "${picked}")"; then
		_tui_pause
		return 0
	fi
	_tui_run action.delete_snapshot delete backups "${picked}" --yes
}

_tui_verify() {
	local -a rows=()
	mapfile -t rows < <(_tui_snapshot_rows)
	if ((${#rows[@]} == 0)); then
		_tui_fail "$(t_t verify.none)"
		_tui_pause
		return 0
	fi

	local -a items=()
	local row fam id
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		id=${id%%$'\t'*}
		items+=("$(tui_item "${TUI_SNAPS}" "${fam}  ${id}")")
	done

	local choice
	choice=$(_tui_choose "$(t_t verify.which)" "${items[@]}") || return 0
	row=${choice#*  }
	fam=${row%%  *}
	id=${row##*  }

	# Le contrat de verify : l'intégrité est le DÉFAUT, --health est le contrôle
	# léger. Mais un snapshot ANTÉRIEUR aux empreintes n'a pas de
	# checksums.sha256 : les deux modes d'intégrité refusent alors (code 4), donc
	# on ne les propose pas — on l'explique et on propose le seul qui peut
	# tourner. Même critère que verify : la présence du fichier d'empreintes.
	SNAP_FAMILY=${fam}
	# La présence des empreintes est une donnée que la CLI sait dire
	# (`list --snapshot … --json`) : la TUI la lui demande au lieu d'aller sonder
	# le dépôt elle-même. Même critère que `verify`, une seule source.
	local -i has_sum=0
	case $("${TUI_BIN}" "${TUI_ARGS[@]}" list parts --snapshot "${id}" --part "${fam}" --json 2>/dev/null) in
	*'"checksums":true'*) has_sum=1 ;;
	*) ;;
	esac
	local -a levels=()
	if ((has_sum != 0)); then
		levels=(
			"$(tui_item "${TUI_VERIFY}" "$(t_t verify.integrity)")"
			"$(tui_item "${TUI_VERIFY}" "$(t_t verify.sample)")"
			"$(tui_item "${TUI_INFO}" "$(t_t verify.health)")"
		)
	else
		_tui_say "$(t_t verify.no_checksums)"
		levels=("$(tui_item "${TUI_INFO}" "$(t_t verify.health)")")
	fi
	local mode
	mode=$(_tui_choose "$(t_t verify.level)" "${levels[@]}") || return 0

	# --part dit à verify QUEL arbre il contrôle : deux snapshots peuvent porter
	# le même identifiant.
	local -a args=(verify --snapshot "${id}" --part system)
	[[ ${fam} == "data" ]] && args=(verify --snapshot "${id}" --part data)
	local -i lvl
	lvl=$(_tui_choice_index "${mode}" "${levels[@]}")
	if ((has_sum != 0)); then
		case ${lvl} in
		1) args+=(--sample 200) ;;
		2) args+=(--health) ;;
		*) ;; # 0 : intégrité, le défaut de verify
		esac
	else
		((lvl == 0)) || return 0
		args+=(--health)
	fi

	_tui_run action.verify "${args[@]}"
	_tui_pause
}

_tui_prune() {
	# La politique de rétention vient du FICHIER de configuration : la TUI ne la
	# redemande pas. Huit questions pour recopier des KEEP_* que `prune` lit déjà
	# faisaient croire que le fichier ne s'appliquait pas — et un chiffre tapé là
	# ne survivait pas au run suivant, alors que la configuration est l'état.
	# L'aperçu, lui, reste : c'est le seul moment où l'on voit ce qui va partir.
	_tui_say "$(t_t prune.preview)"
	_tui_paged prune --dry-run --yes
	if ((TUI_LAST_RC != 0)); then
		# Politique absente ou illisible : l'aperçu a déjà dit pourquoi.
		# Demander « appliquer ? » après un refus n'aurait aucun sens.
		_tui_pause
		return 0
	fi
	# Combien de snapshots l'aperçu propose-t-il de supprimer ? Le plan JSON le
	# dit chiffre par chiffre ; le lire dans la grille obligerait à reconnaître
	# une phrase, ce qui casse au premier changement de libellé. Rien à jeter :
	# on ne demande rien — l'aperçu vient de l'expliquer, arbre par arbre.
	local -i doomed
	doomed=$("${TUI_BIN}" "${TUI_ARGS[@]}" prune --dry-run --json 2>/dev/null |
		sed -n 's/.*"to_delete":\([0-9]*\).*/\1/p' | awk '{ s += $1 } END { print s + 0 }')
	if ((doomed == 0)); then
		# Rien à jeter : pas de question sans objet, mais pas de sortie muette
		# non plus. La politique vit dans le fichier, donc c'est là qu'elle se
		# change — c'est la seule action qui reste, et elle est proposée.
		_tui_say "$(t_t prune.nothing)"
		if _tui_confirm "$(t_t prune.edit_policy)"; then
			_tui_run action.config_edit config edit
		fi
		_tui_pause
		return 0
	fi
	if ! _tui_confirm "$(t_t prune.apply)"; then
		return 0
	fi
	_tui_run action.prune prune --yes
	_tui_pause
}

# Répertoire de sortie proposé pour une archive : ARCHIVE_DIR, et rien d'autre.
# Le défaut historique était DESTINATION — faux dans les deux transports : en ssh
# c'est un chemin du serveur, en local c'est la racine du dépôt. Voir
# `_tui_archive` pour le message qui, lui, dit où vit le dépôt.
_tui_archive_default() {
	printf '%s\n' "${CFG[ARCHIVE_DIR]:-}"
}

# La question du répertoire de sortie : elle dit où vit le dépôt quand l'archive
# ne peut pas y aller. En ssh, DESTINATION est un chemin du serveur ; la question
# nomme l'hôte et rappelle que le répertoire est LOCAL.
_tui_archive_question() {
	if [[ -n $(_tui_archive_default) ]] || ! dest_is_remote; then
		t_t archive.output
	else
		t_t archive.output_remote "${CFG[SSH_HOST]:-server}"
	fi
}

# Le répertoire où `archive --test` décompresse : même règle que la CLI
# (~/.cache/testbsng, XDG_CACHE_HOME respecté).
_tui_archive_test_dir() {
	printf '%s\n' "${XDG_CACHE_HOME:-${HOME}/.cache}/testbsng"
}

# Sous-menu d'ARCHIVE : montrer les archives présentes, en créer une, ou en
# tester une (décompression dans ~/.cache/testbsng, avec la clé privée age
# quand l'archive est chiffrée). Le menu ne propose que des actions réelles :
# chacune est une commande CLI (`list archives`, `archive`, `archive --test`).
_tui_archive() {
	local action
	local -a actions=(
		"$(tui_item "${TUI_ARCHIVE}" "$(t_t archive.show)")"
		"$(tui_item "${TUI_PLUS}" "$(t_t archive.create_action)")"
		"$(tui_item "${TUI_VERIFY}" "$(t_t archive.test)")"
	)
	action=$(_tui_choose "$(t_t menu.question)" "${actions[@]}") || return 0
	case $(_tui_choice_index "${action}" "${actions[@]}") in
	0) _tui_archive_show ;;
	1) _tui_archive_create ;;
	2) _tui_archive_test ;;
	*) return 0 ;;
	esac
}

# « Afficher » : `list archives` du dossier de sortie, dans le pager.
_tui_archive_show() {
	_tui_paged list archives
	_tui_pause
}

# « Créer » : le parcours d'origine — un snapshot, un dossier de sortie local,
# confirmation, puis `archive`.
_tui_archive_create() {
	local -a rows=()
	mapfile -t rows < <(_tui_snapshot_rows)
	if ((${#rows[@]} == 0)); then
		_tui_fail "$(t_t archive.none)"
		_tui_pause
		return 0
	fi

	local -a items=()
	local row fam id
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		id=${id%%$'\t'*}
		items+=("$(tui_item "${TUI_SNAPS}" "${fam}  ${id}")")
	done
	local choice
	choice=$(_tui_choose "$(t_t archive.which)" "${items[@]}") || return 0
	row=${choice#*  }
	fam=${row%%  *}
	id=${row##*  }

	# Le champ ne propose QUE ARCHIVE_DIR. DESTINATION ne peut pas servir de
	# défaut : en transport ssh c'est un chemin du SERVEUR — il n'existe pas ici —
	# et même en local c'est la racine du dépôt, où une archive n'a rien à faire
	# (le snapshot suivant la recopierait). Constaté en capture : le champ
	# proposait « /media/diskusb/data/backup/data », le chemin du dépôt distant.
	local out
	out=$(_tui_input "$(_tui_archive_question)" "$(_tui_archive_default)") || return 0
	if [[ -z ${out} ]]; then
		_tui_fail "$(t_t archive.no_output)"
		_tui_pause
		return 0
	fi

	_tui_say "$(t_t archive.preview "${out}/${HOST_SAFE}-${fam}-${id}.tar.zst")"
	if ! _tui_confirm "$(t_t archive.create)"; then
		return 0
	fi
	# --part choisit l'arbre à archiver (les deux peuvent porter le même id).
	local arch_part="system"
	[[ ${fam} == "data" ]] && arch_part="data"
	_tui_run action.archive archive --snapshot "${id}" --part "${arch_part}" --output "${out}"
	_tui_pause
}

# « Tester » : choisit une archive du dossier de sortie, demande la clé privée
# age si elle est chiffrée (`.age`), puis `archive --test` la décompresse dans
# ~/.cache/testbsng. La liste vient de `list archives --json` — la même source
# que le CLI et l'écran « Afficher ».
_tui_archive_test() {
	local out
	out=$(_tui_input "$(_tui_archive_question)" "$(_tui_archive_default)") || return 0
	if [[ -z ${out} ]]; then
		_tui_fail "$(t_t archive.no_output)"
		_tui_pause
		return 0
	fi
	out=${out%/}

	local json
	json=$("${TUI_BIN}" "${TUI_ARGS[@]}" list archives --output "${out}" --json 2>/dev/null) || json=""
	local -a names=()
	mapfile -t names < <(printf '%s\n' "${json}" | grep -o '"name":"[^"]*"' | sed 's/^"name":"//; s/"$//')
	if ((${#names[@]} == 0)); then
		_tui_fail "$(t_t archive.no_archives "${out}")"
		_tui_pause
		return 0
	fi

	local -a items=()
	local name
	for name in "${names[@]}"; do
		items+=("$(tui_item "${TUI_ARCHIVE}" "${name}")")
	done
	local choice
	choice=$(_tui_choose "$(t_t archive.test_which)" "${items[@]}") || return 0
	name=${choice#*  }

	local -a args=(archive --test "${out}/${name}")
	if [[ ${name} == *.age ]]; then
		local defkey=""
		if [[ ${CFG[AGE_KEY]:-} == *.pub ]]; then
			defkey="${CFG[AGE_KEY]%.pub}.key"
		fi
		local key
		key=$(_tui_input "$(t_t archive.key) " "${defkey}") || return 0
		if [[ -z ${key} ]]; then
			_tui_fail "$(t_t archive.key_required)"
			_tui_pause
			return 0
		fi
		args+=(--key "${key}")
	fi

	local target
	target=$(_tui_archive_test_dir)
	_tui_say "$(t_t archive.test_preview "${name}" "${target}")"
	_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
	if ! _tui_confirm "$(t_t archive.test_start)" 1; then
		return 0
	fi
	_tui_run action.archive_test "${args[@]}"
	_tui_pause
}

_tui_push() {
	local remote
	remote=$(_tui_input "$(t_t push.remote) " "${CFG[RCLONE_REMOTE]:-}") || return 0
	if [[ -z ${remote} ]]; then
		_tui_fail "$(t_t push.no_remote)"
		_tui_pause
		return 0
	fi

	local dir
	dir=${CFG[ARCHIVE_DIR]:-${DEST_RAW}}
	# La liste vient de `list archives --json` — la même source que « Afficher »
	# et que le choix de « Tester ». Un `find` sur `*.tar.zst` oubliait les
	# archives chiffrées (`.tar.zst.age`), que `push` accepte pourtant : on
	# proposait au choix tout sauf ce qu'on venait de chiffrer.
	local json
	json=$("${TUI_BIN}" "${TUI_ARGS[@]}" list archives --output "${dir}" --json 2>/dev/null) || json=""
	local -a archives=()
	mapfile -t archives < <(printf '%s\n' "${json}" | grep -o '"name":"[^"]*"' | sed 's/^"name":"//; s/"$//')
	if ((${#archives[@]} == 0)); then
		_tui_fail "$(t_t push.none "${dir}")"
		_tui_pause
		return 0
	fi

	local -a items=()
	local archive
	for archive in "${archives[@]}"; do
		items+=("$(tui_item "${TUI_ARCHIVE}" "${archive}")")
	done
	local choice
	choice=$(_tui_choose "$(t_t push.which)" "${items[@]}") || return 0
	archive=${choice#*  }

	_tui_say "$(t_t push.upload "${archive}" "${remote}")"
	if ! _tui_confirm "$(t_t push.start)"; then
		return 0
	fi
	_tui_run action.push push --archive "${dir}/${archive}" --remote "${remote}"
	_tui_pause
}

# Choix MULTIPLE (gum choose --no-limit) : un retrait « tout ou rien » ne laisse
# pas dire « celles-ci ». Renvoie les lignes choisies, une par ligne ; rien à
# l'écran n'est écrit si l'utilisateur annule (code non nul d'Esc).
_tui_choose_many() {
	local header=$1 accent
	shift
	accent=$(_tui_accent)
	gum choose --no-limit --header "${header}" --height 14 \
		--cursor "${TUI_ARROW} " --cursor.foreground "${accent}" \
		--selected.foreground "${accent}" "$@"
}

# Les unités de CETTE configuration réellement installées, dans l'ordre des
# travaux : c'est la liste que la TUI montre, et rien d'autre ne peut être
# retiré depuis elle. Les noms d'avant le marqueur de mode en font partie —
# ils tournent encore, donc ils doivent pouvoir se retirer.
_tui_schedule_units() {
	local unit_dir unit
	unit_dir=$(schedule_unit_dir) || return 0
	while IFS= read -r unit; do
		[[ -n ${unit} ]] || continue
		[[ -e ${unit_dir}/${unit}.timer || -e ${unit_dir}/${unit}.service ]] || continue
		printf '%s\n' "${unit}"
	done < <(schedule_known_units)
}

_tui_schedule() {
	local action
	local -a actions=(
		"$(tui_item "${TUI_CLOCK}" "$(t_t schedule.status)")"
		"$(tui_item "${TUI_INFO}" "$(t_t schedule.show)")"
		"$(tui_item "${TUI_CLOCK}" "$(t_t schedule.install)")"
		"$(tui_item "${TUI_PRUNE}" "$(t_t schedule.remove_some)")"
		"$(tui_item "${TUI_PRUNE}" "$(t_t schedule.remove)")"
	)
	action=$(_tui_choose "$(t_t schedule.title)" "${actions[@]}") || return 0

	case $(_tui_choice_index "${action}" "${actions[@]}") in
	0)
		_tui_paged schedule status
		;;
	1)
		_tui_paged schedule show
		;;
	2)
		# On MONTRE d'abord ce que le fichier propose, puis on demande s'il faut
		# l'appliquer ou le corriger. Demander des calendriers avant de les avoir
		# montrés obligeait à connaître son fichier par cœur — et laissait croire
		# que la TUI travaillait avec ses propres horaires.
		_tui_say "$(t_t schedule.current)"
		_tui_paged schedule install --dry-run
		if ((TUI_LAST_RC != 0)); then
			_tui_pause
			return 0
		fi
		# Ce plan a-t-il quelque chose à faire ? Le JSON dit combien de
		# minuteries seraient installées ET combien d'unités seraient retirées :
		# zéro des deux, il n'y a rien à appliquer — et demander « installer ? »
		# pour ne rien installer était exactement le défaut de l'élagage. Un
		# plan vide qui retirerait des unités, lui, reste une action.
		local plan
		# Pas de `head -1` : couper la sortie du binaire lui envoie un SIGPIPE,
		# et avec pipefail l'affectation échoue — la TUI s'arrêtait là.
		plan=$("${TUI_BIN}" "${TUI_ARGS[@]}" schedule install --dry-run --json 2>/dev/null) || plan=""
		local -i timers=0 removals=0
		timers=$(printf '%s' "${plan}" | sed -n 's/.*"timers":\([0-9]*\).*/\1/p')
		removals=$(printf '%s' "${plan}" | sed -n 's/.*"removals":\([0-9]*\).*/\1/p')
		[[ ${timers} =~ ^[0-9]+$ ]] || timers=0
		[[ ${removals} =~ ^[0-9]+$ ]] || removals=0
		local -a args=(schedule install)
		local -i modify=0
		if ((timers == 0 && removals == 0)); then
			# Le fichier ne propose rien : demander « utiliser ces calendriers ? »
			# n'aurait pas de suite. On propose la SAISIE — sinon la seule issue
			# était de quitter la TUI et d'éditer le fichier à la main, ce qui
			# est exactement ce qu'un menu interactif doit éviter.
			if _tui_confirm "$(t_t schedule.none_ask)"; then
				modify=1
			else
				_tui_pause
				return 0
			fi
		elif ! _tui_confirm "$(t_t schedule.use)"; then
			modify=1
		fi
		if ((modify != 0)); then
			# Correction à la main : la valeur du fichier est le défaut, et un
			# champ laissé VIDE veut dire « pas de minuterie pour ce travail » —
			# même convention que la configuration et que les drapeaux nommés.
			# L'exemple une fois, puis chaque champ validé : sans ça, un champ
			# « type something » acceptait n'importe quoi et la commande partait.
			_tui_say "$(t_t schedule.calendar_hint)"
			if user_mode_on; then
				# Le mode du compte n'a que la famille data, et pas d'unité
				# d'archive : le gabarit du compte ne nomme ni les calendriers
				# système ni ARCHIVE_CALENDAR, en poser un ici serait une
				# promesse que la configuration ne tient pas.
				local c_bdata c_pdata
				_tui_calendar_input "$(t_t schedule.ask_backup_data)" "${CFG[SCHEDULE_DATA_CALENDAR]:-}" || return 0
				c_bdata=${TUI_CALENDAR}
				_tui_calendar_input "$(t_t schedule.ask_prune_data)" "${CFG[PRUNE_DATA_CALENDAR]:-}" || return 0
				c_pdata=${TUI_CALENDAR}
				args+=(
					--backup-calendar-data "${c_bdata}"
					--prune-calendar-data "${c_pdata}"
				)
			else
				local c_bsys c_bdata c_psys c_pdata c_arch
				_tui_calendar_input "$(t_t schedule.ask_backup_system)" "${CFG[SCHEDULE_SYSTEM_CALENDAR]:-}" || return 0
				c_bsys=${TUI_CALENDAR}
				_tui_calendar_input "$(t_t schedule.ask_backup_data)" "${CFG[SCHEDULE_DATA_CALENDAR]:-}" || return 0
				c_bdata=${TUI_CALENDAR}
				_tui_calendar_input "$(t_t schedule.ask_prune_system)" "${CFG[PRUNE_SYSTEM_CALENDAR]:-}" || return 0
				c_psys=${TUI_CALENDAR}
				_tui_calendar_input "$(t_t schedule.ask_prune_data)" "${CFG[PRUNE_DATA_CALENDAR]:-}" || return 0
				c_pdata=${TUI_CALENDAR}
				_tui_calendar_input "$(t_t schedule.ask_archive)" "${CFG[ARCHIVE_CALENDAR]:-}" || return 0
				c_arch=${TUI_CALENDAR}
				args+=(
					--backup-calendar-system "${c_bsys}"
					--backup-calendar-data "${c_bdata}"
					--prune-calendar-system "${c_psys}"
					--prune-calendar-data "${c_pdata}"
				)
				# Le couple archive + push n'a pas de drapeau « vide » : c'est
				# --no-archive qui le retire.
				if [[ -z ${c_arch} ]]; then
					args+=(--no-archive)
				else
					args+=(--archive-calendar "${c_arch}")
				fi
			fi
		fi
		_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
		if ! _tui_confirm "$(t_t schedule.start)"; then
			return 0
		fi
		_tui_run action.schedule "${args[@]}"
		;;
	3)
		# « celles-ci » : la liste des unités installées, choix multiple, puis la
		# même confirmation que le retrait complet — un retrait partiel reste un
		# retrait, et rien ne le défait.
		local -a installed=()
		mapfile -t installed < <(_tui_schedule_units)
		if ((${#installed[@]} == 0)); then
			_tui_say "$(t_t schedule.no_units)"
			_tui_pause
			return 0
		fi
		local picked
		picked=$(_tui_choose_many "$(t_t schedule.pick_remove)" "${installed[@]}") || return 0
		[[ -n ${picked} ]] || return 0
		local -a args=(schedule remove)
		local unit
		while IFS= read -r unit; do
			[[ -n ${unit} ]] || continue
			args+=(--timer "${unit}")
		done <<<"${picked}"
		_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
		if ! _tui_confirm "$(t_t schedule.confirm_remove_some)"; then
			return 0
		fi
		_tui_run action.schedule_remove "${args[@]}"
		;;
	4)
		if ! _tui_confirm "$(t_t schedule.confirm_remove)"; then
			return 0
		fi
		_tui_run action.schedule_remove schedule remove
		;;
	*) return 0 ;;
	esac
	_tui_pause
}

# Ce que reçoit CHAQUE commande relancée : le mode d'abord — une TUI ouverte en
# --user ne doit pas redevenir un lanceur root —, puis le fichier en service.
# En --user le fichier est TOUJOURS nommé : une relance sans --config
# retomberait sur /etc, que le mode interdit.
_tui_args_reset() {
	local -a args=()
	if user_mode_on; then
		args+=(--user)
	fi
	if user_mode_on || [[ -n ${OPT_CONFIG:-} ]]; then
		args+=(--config "${TUI_CONF}")
	fi
	if ((${OPT_CONFIG_DIR_SET:-0} != 0)); then
		args+=(--config-dir "${BSNG_CONFIG_DIR}")
	fi
	TUI_ARGS=("${args[@]}")
}

# Applique un fichier de configuration à toute la session : les commandes
# lancées ensuite le portent, et l'en-tête dit lequel est en service. La langue
# de la TUI en vient aussi, donc elle se recharge ici — une configuration
# française bascule l'interface en français au moment du chargement.
_tui_conf_set() {
	TUI_CONF=$1
	OPT_CONFIG=${TUI_CONF}
	_tui_args_reset
	ctx_load
	tui_i18n_init
}

# Quel fichier de configuration ? Le défaut d'abord, les autres .conf du même
# répertoire ensuite, puis un chemin saisi. Le contrôle passe par la CLI : une
# configuration invalide sortirait la TUI sur son piège d'erreur, donc elle est
# refusée AVANT de prendre la main, et le message dit sur quoi on reste.
_tui_config_load() {
	local dir defaut f
	dir=$(dirname -- "${TUI_CONF}")
	defaut="${dir}/backupsystemNG.conf"
	local -a items=() files=()
	items+=("$(tui_item "${TUI_FILE}" "$(t_t config.file_default)")")
	files+=("${defaut}")
	for f in "${dir}"/*.conf; do
		[[ -f ${f} && ${f} != "${defaut}" ]] || continue
		items+=("$(tui_item "${TUI_FILE}" "$(basename -- "${f}")")")
		files+=("${f}")
	done
	local choice idx
	choice=$(_tui_choose "$(t_t config.file_title)" "${items[@]}" "$(tui_item "${TUI_ARROW}" "$(t_t config.file_other)")") || return 0
	idx=$(_tui_choice_index "${choice}" "${items[@]}" "$(tui_item "${TUI_ARROW}" "$(t_t config.file_other)")")
	((idx >= 0)) || return 0
	local cible
	if ((idx == ${#files[@]})); then
		cible=$(_tui_input "$(t_t config.file_path) " "${TUI_CONF}") || return 0
		[[ -n ${cible} ]] || return 0
	else
		cible=${files[${idx}]}
	fi
	if [[ ! -f ${cible} ]]; then
		_tui_fail "$(t_t config.file_missing "${cible}")"
		return 0
	fi
	local sortie rc=0
	# Le contrôle passe par la CLI, dans le mode de la session : en --user, un
	# fichier vérifié hors du mode serait relu autrement par les commandes qui
	# le prendront en service.
	local -a cargs=(--config "${cible}")
	if user_mode_on; then
		cargs=(--user --config "${cible}")
	fi
	sortie=$("${TUI_BIN}" "${cargs[@]}" config check 2>&1) || rc=$?
	if ((rc != 0)); then
		printf '%s\n' "${sortie}" | gum pager
		_tui_fail "$(t_t config.file_refused "$(basename -- "${cible}")" "$(basename -- "${TUI_CONF}")")"
		return 0
	fi
	_tui_conf_set "${cible}"
	_tui_ok "$(t_t config.file_loaded "${cible}")"
}

# Vérifie la destination choisie pour un fichier neuf. Renseigne TUI_NEW_* :
# destination normalisée, hôte/chemin ssh, et le texte du verdict dans
# TUI_NEW_REASON (succès ou cause du refus, déjà traduit). Rend 0 si la
# destination est là, 1 sinon — sans rien écrire.
TUI_NEW_DEST=""
TUI_NEW_SSH_HOST=""
TUI_NEW_SSH_PATH=""
TUI_NEW_REASON=""
_tui_config_new_check() { # $1 = transport, $2 = saisie de destination
	local transport=$1 dest=$2
	TUI_NEW_DEST="" TUI_NEW_SSH_HOST="" TUI_NEW_SSH_PATH=""
	TUI_NEW_REASON=""
	case ${transport} in
	local | mountpoint)
		if [[ -z ${dest} ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_empty)
			return 1
		fi
		if [[ ${dest} == "/" ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_root)
			return 1
		fi
		if ! is_abs "${dest}"; then
			TUI_NEW_REASON=$(t_t config.new_dest_abs "${dest}")
			return 1
		fi
		if [[ ${transport} == mountpoint ]]; then
			# Même juge que le préflight, sans laisser CFG modifié derrière.
			local saved=${CFG[DEST_TRANSPORT]:-} rc=0
			CFG[DEST_TRANSPORT]=mountpoint
			dest_on_mounted_volume "${dest}" || rc=$?
			if [[ -n ${saved} ]]; then
				CFG[DEST_TRANSPORT]=${saved}
			else
				unset 'CFG[DEST_TRANSPORT]'
			fi
			case ${rc} in
			0) ;;
			2)
				TUI_NEW_REASON=$(t_t config.new_dest_mounttable "${dest}")
				return 1
				;;
			*)
				TUI_NEW_REASON=$(t_t config.new_dest_notmounted "${dest}")
				return 1
				;;
			esac
		fi
		if [[ ! -e ${dest} ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_missing "${dest}")
			return 1
		fi
		if [[ ! -d ${dest} ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_notdir "${dest}")
			return 1
		fi
		TUI_NEW_DEST=${dest}
		TUI_NEW_REASON=$(t_t config.new_dest_ok "${dest}")
		return 0
		;;
	ssh)
		if [[ ${dest} != *:* ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_ssh_format "${dest}")
			return 1
		fi
		local host=${dest%%:*} path=${dest#*:}
		if [[ -z ${host} || -z ${path} || ${host} == -* || ${host} == *[[:space:]]* ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_ssh_format "${dest}")
			return 1
		fi
		if [[ ${path} == "/" ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_root)
			return 1
		fi
		if ! is_abs "${path}" || [[ ${path} == *[[:space:]]* || ${path} == *"'"* ||
			/${path}/ == */./* || /${path}/ == */../* ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_ssh_path "${path}")
			return 1
		fi
		if ! have_cmd ssh; then
			TUI_NEW_REASON=$(t_t config.new_dest_ssh_nocmd)
			return 1
		fi
		local errf err="" rc=0
		errf=$(mktemp)
		ssh -n -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes \
			-o StrictHostKeyChecking=yes -- "${host}" "test -d $(printf '%q' "${path}")" \
			2>"${errf}" || rc=$?
		if ((rc == 0)); then
			rm -f -- "${errf}"
			TUI_NEW_SSH_HOST=${host}
			TUI_NEW_SSH_PATH=${path}
			TUI_NEW_DEST="${host}:${path}"
			TUI_NEW_REASON=$(t_t config.new_dest_ok "${TUI_NEW_DEST}")
			return 0
		fi
		err=$(tail -n 1 -- "${errf}" 2>/dev/null) || err=""
		rm -f -- "${errf}"
		if ((rc == 1)) && [[ -z ${err} ]]; then
			TUI_NEW_REASON=$(t_t config.new_dest_ssh_missing "${host}" "${path}")
		else
			[[ -n ${err} ]] || err="ssh exit ${rc}"
			TUI_NEW_REASON=$(t_t config.new_dest_ssh_fail "${host}" "${err}")
		fi
		return 1
		;;
	*)
		TUI_NEW_REASON=$(t_t config.new_transport)
		return 1
		;;
	esac
}

# Créer un fichier de configuration NEUF : le gabarit livré (celui du mode),
# le transport et la destination choisis (testés avant d'ouvrir), puis
# l'éditeur. `config edit` fait exactement cela quand le fichier manque — la
# TUI n'avait aucun moyen de le lui demander, « Modifier » ne visant que le
# fichier en service et « Charger » refusant un chemin absent.
#
# Un NOM plutôt qu'un chemin : le répertoire de configuration est celui que
# « Charger » liste et celui où `init` écrit. Un chemin absolu reste pris tel
# quel — une configuration peut vivre ailleurs — mais l'usage courant est un nom.
_tui_config_new() {
	local dir name file
	dir=$(dirname -- "${TUI_CONF}")
	name=$(_tui_input "$(t_t config.new_name "${dir}") " "") || return 1
	[[ -n ${name} ]] || return 1
	case ${name} in
	/*) file=${name} ;;
	*) file=${dir}/${name} ;;
	esac
	# « Charger » ne liste que les .conf : sans suffixe, le fichier qu'on vient
	# de créer serait invisible à l'écran suivant.
	[[ ${file} == *.conf ]] || file+=.conf
	if [[ -e ${file} ]]; then
		# « Nouveau » qui ouvrirait un fichier existant serait « Modifier » sous
		# un autre nom : il laisserait croire à une création, et n'en serait pas
		# une.
		_tui_fail "$(t_t config.new_exists "${file}")"
		return 1
	fi
	# Transport : trois choix explicites, la liste du vocabulaire de la config.
	local -a transports=(
		"$(tui_item "${TUI_DATA}" "$(t_t config.new_transport_local)")"
		"$(tui_item "${TUI_SYS}" "$(t_t config.new_transport_mountpoint)")"
		"$(tui_item "${TUI_CLOUD}" "$(t_t config.new_transport_ssh)")"
	)
	local choice idx transport
	choice=$(_tui_choose "$(t_t config.new_transport)" "${transports[@]}") || return 1
	idx=$(_tui_choice_index "${choice}" "${transports[@]}")
	case ${idx} in
	0) transport=local ;;
	1) transport=mountpoint ;;
	2) transport=ssh ;;
	*) return 1 ;;
	esac
	local dest defaut=""
	if [[ ${transport} == ssh ]]; then
		dest=$(_tui_input "$(t_t config.new_destination_ssh) " "") || return 1
	else
		defaut=${CFG[DESTINATION]:-}
		dest=$(_tui_input "$(t_t config.new_destination) " "${defaut}") || return 1
	fi
	if ! _tui_config_new_check "${transport}" "${dest}"; then
		_tui_fail "${TUI_NEW_REASON}"
		return 1
	fi
	_tui_ok "${TUI_NEW_REASON}"
	# Les arguments de la commande, reconstruits avec le fichier VISÉ : la
	# ligne affichée ne doit pas porter deux « --config » (la session en porte
	# un, en --user et dès qu'un fichier a été chargé).
	local -a base=()
	user_mode_on && base+=(--user)
	if ((${OPT_CONFIG_DIR_SET:-0} != 0)); then
		base+=(--config-dir "${BSNG_CONFIG_DIR}")
	fi
	base+=(--config "${file}")
	local -a cargs=("${base[@]}" --transport "${transport}")
	if [[ ${transport} == ssh ]]; then
		cargs+=(--ssh-host "${TUI_NEW_SSH_HOST}" --ssh-path "${TUI_NEW_SSH_PATH}")
	else
		cargs+=(--destination "${TUI_NEW_DEST}")
	fi
	_tui_say "$(t_t tui.command) $(_tui_args_render "${cargs[@]}" config edit)"
	_tui_run action.config_new "${cargs[@]}" config edit
	((TUI_LAST_RC == 0)) || return 1
	[[ -r ${file} ]] || return 1
	# Charger le fichier neuf bascule la session dessus : c'est le geste
	# suivant, mais il se DEMANDE — la réponse par défaut est « non », on ne
	# déplace pas la session sans l'avoir dit.
	if ! _tui_confirm "$(t_t config.new_load "${name}")" 0; then
		return 0
	fi
	_tui_conf_set "${file}"
	return 0
}

_tui_config() {
	local action
	local -a actions=(
		"$(tui_item "${TUI_INFO}" "$(t_t config.show)")"
		"$(tui_item "${TUI_VERIFY}" "$(t_t config.check)")"
		"$(tui_item "${TUI_GEAR}" "$(t_t config.edit)")"
		"$(tui_item "${TUI_PLUS}" "$(t_t config.new_file)")"
		"$(tui_item "${TUI_FILE}" "$(t_t config.file_load)")"
	)
	action=$(_tui_choose "$(t_t config.title) · $(basename -- "${TUI_CONF}")" "${actions[@]}") || return 0

	case $(_tui_choice_index "${action}" "${actions[@]}") in
	0) _tui_paged config show ;;
	1) _tui_run action.config_check config check ;;
	2) _tui_run action.config_edit config edit ;;
	3) _tui_config_new || true ;; # refus annoncé à l'écran, menu conservé
	4) _tui_config_load ;;
	*) return 0 ;;
	esac
	_tui_pause
}

_tui_doctor() {
	_tui_paged doctor
	_tui_pause
}

# --- init ------------------------------------------------------------------
# « Initialiser un dépôt » : la seule chose qu'un compte neuf — ou une machine
# neuve — ne pouvait pas faire sans quitter l'interface. `init` écrit la
# configuration ET l'identité du dépôt ; il ne demande qu'une destination, le
# reste des clés vient du gabarit livré.
#
# Le transport se DÉDUIT du chemin, il ne se demande pas : celui qui désigne un
# disque monté ne pense pas « mountpoint », et lui poser la question
# l'obligerait à connaître un vocabulaire interne pour une réponse que le
# préflight sait calculer. La règle est la sienne (`dest_on_mounted_volume`),
# donc la proposition ne peut pas diverger du contrôle qui suivra.
#
# Résultat dans TUI_INIT_* (globaux, comme TUI_CALENDAR), code 1 quand la table
# de montage est illisible : l'appelant le dit, plutôt que de proposer un
# transport au hasard.
TUI_INIT_TRANSPORT=""
TUI_INIT_MOUNT=""
TUI_INIT_FSTYPE=""
_tui_init_plan() { # $1 = destination proposée
	local saved=${CFG[DEST_TRANSPORT]:-} rc=0
	TUI_INIT_TRANSPORT="" TUI_INIT_MOUNT="" TUI_INIT_FSTYPE=""
	# Le verdict de `dest_on_mounted_volume` ne parle QUE du mode mountpoint :
	# avec une configuration en ssh ou en local, il répondrait 0 sans rien
	# mesurer. La question posée ici est celle d'un dépôt neuf, donc mountpoint.
	CFG[DEST_TRANSPORT]=mountpoint
	dest_on_mounted_volume "$1" || rc=$?
	if [[ -n ${saved} ]]; then
		CFG[DEST_TRANSPORT]=${saved}
	else
		unset 'CFG[DEST_TRANSPORT]'
	fi
	TUI_INIT_MOUNT=${DEST_MOUNT_TARGET:-}
	TUI_INIT_FSTYPE=${DEST_MOUNT_FSTYPE:-}
	case ${rc} in
	0) TUI_INIT_TRANSPORT=mountpoint ;;
	1) TUI_INIT_TRANSPORT=local ;;
	*) return 1 ;;
	esac
	return 0
}

# L'écran. Rend 0 quand la configuration attendue existe désormais (init réussi,
# session rechargée), 1 sinon : l'appelant du démarrage s'en sert pour laisser
# `ctx_load` dire pourquoi, avec le conseil que la CLI donne déjà.
_tui_init() {
	local dest defaut
	defaut=${CFG[DESTINATION]:-}
	# En --user, un dépôt dans le home est le cas courant et ne demande aucun
	# disque : c'est un point de départ qu'on peut proposer. En mode système, le
	# dépôt va sur un volume, et aucun chemin ne s'improvise.
	if [[ -z ${defaut} ]] && user_mode_on; then
		defaut="$(user_home)/backup"
	fi
	dest=$(_tui_input "$(t_t init.destination) " "${defaut}") || return 1
	[[ -n ${dest} ]] || return 1
	if ! _tui_init_plan "${dest}"; then
		local cmd=backupsystem
		user_mode_on && cmd="backupsystem --user"
		_tui_fail "$(t_t init.no_mounttable "${cmd}")"
		return 1
	fi
	if [[ ${TUI_INIT_TRANSPORT} == mountpoint ]]; then
		_tui_say "$(t_t init.transport_mounted "${TUI_INIT_TRANSPORT}" "${TUI_INIT_MOUNT}" "${TUI_INIT_FSTYPE}")"
	else
		_tui_say "$(t_t init.transport_local "${TUI_INIT_TRANSPORT}")"
	fi
	local -a args=(init --destination "${dest}" --transport "${TUI_INIT_TRANSPORT}")
	_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
	if ! _tui_confirm "$(t_t init.start)" 1; then
		return 1
	fi
	_tui_run action.init "${args[@]}"
	((TUI_LAST_RC == 0)) || return 1
	[[ -e ${TUI_CONF} ]] || return 1
	# La session vient de gagner sa configuration : les commandes relancées et
	# la langue de l'interface en dépendent, d'où le rechargement complet.
	_tui_conf_set "${TUI_CONF}"
	return 0
}

# Entrées et actions du menu, dans DEUX tableaux globaux : le menu s'en sert,
# et le cas 140 les lit directement — un pty capturé ne garde pas le dessin de
# `gum choose` (il redessine en place), donc « l'entrée push n'est pas dans le
# journal » n'y prouverait rien. En --user, `push` n'est pas ouvert au mode et
# la ligne disparaît ; des deux tableaux parallèles, aucun `case ${idx}` ne se
# décale.
TUI_MENU_ITEMS=()
TUI_MENU_ACTS=()
_tui_menu_entries() {
	TUI_MENU_ITEMS=()
	TUI_MENU_ACTS=()
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_BACKUP}" "$(t_t menu.backup)")")
	TUI_MENU_ACTS+=(backup)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_RESTORE}" "$(t_t menu.restore)")")
	TUI_MENU_ACTS+=(restore)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_SNAPS}" "$(t_t menu.snapshots)")")
	TUI_MENU_ACTS+=(snapshots)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_VERIFY}" "$(t_t menu.verify)")")
	TUI_MENU_ACTS+=(verify)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_PRUNE}" "$(t_t menu.prune)")")
	TUI_MENU_ACTS+=(prune)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_ARCHIVE}" "$(t_t menu.archive)")")
	TUI_MENU_ACTS+=(archive)
	if ! user_mode_on; then
		TUI_MENU_ITEMS+=("$(tui_item "${TUI_CLOUD}" "$(t_t menu.push)")")
		TUI_MENU_ACTS+=(push)
	fi
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_CLOCK}" "$(t_t menu.schedule)")")
	TUI_MENU_ACTS+=(schedule)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_REPO}" "$(t_t menu.init)")")
	TUI_MENU_ACTS+=(init)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_GEAR}" "$(t_t menu.config)")")
	TUI_MENU_ACTS+=(config)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_DOCTOR}" "$(t_t menu.doctor)")")
	TUI_MENU_ACTS+=(doctor)
	TUI_MENU_ITEMS+=("$(tui_item "${TUI_EXIT}" "$(t_t menu.quit)")")
	TUI_MENU_ACTS+=(quit)
}

# --- boucle principale ----------------------------------------------------
_tui_menu() {
	_tui_menu_entries
	while true; do
		# Écran propre à chaque retour : sans cela le menu s'empile sous la
		# sortie de l'action précédente et l'utilisateur ne voit plus l'en-tête.
		# Et le premier plan est repris avant de dessiner : un run qui a laissé
		# le terminal à un groupe mort figerait le menu suivant.
		_tui_tty_claim
		_tui_clear
		_tui_header "${BSNG_APP} ${BSNG_VERSION} — ${HOST_SAFE} · $(basename -- "${TUI_CONF}")"
		local choice idx
		choice=$(_tui_choose "$(t_t menu.question)" "${TUI_MENU_ITEMS[@]}") || break
		idx=$(_tui_choice_index "${choice}" "${TUI_MENU_ITEMS[@]}")
		((idx >= 0)) || continue
		case ${TUI_MENU_ACTS[${idx}]} in
		backup) _tui_backup ;;
		restore) _tui_restore ;;
		snapshots) _tui_snapshots ;;
		verify) _tui_verify ;;
		prune) _tui_prune ;;
		archive) _tui_archive ;;
		push) _tui_push ;;
		schedule) _tui_schedule ;;
		init) _tui_init || true ; _tui_pause ;; # annuler un init n'arrête pas la TUI
		config) _tui_config ;;
		doctor) _tui_doctor ;;
		quit) break ;;
		*) ;;
		esac
	done
	_tui_say "$(t_t tui.goodbye)"
}

# --- point d'entrée -------------------------------------------------------
cmd_tui() {
	if [[ ! -t 0 || ! -t 1 ]]; then
		die "${EX_USAGE}" "the TUI requires an interactive terminal (stdin and stdout)."
	fi
	# gum est la seule dépendance de la TUI, et elle n'est pas dans le socle :
	# un message sans piste laissait l'utilisateur devant « missing command: gum ».
	# Le paquet s'appelle « gum » partout (Arch, Debian 13, Fedora, Alpine) ;
	# on nomme la commande d'installation la plus courante, pas une seule distro.
	need_cmd gum "install it first: pacman -S gum, apt install gum, or dnf install gum"

	# pkexec remplace le processus par une TUI root : c'est le chemin d'un run
	# système lancé par un compte. En --user il n'y a rien à élever — la TUI
	# pilote les commandes du compte, et les élever les ferait écrire dans le
	# dépôt de root.
	if ((EUID != 0)) && ! user_mode_on && [[ ${BSNG_TESTING:-0} != 1 ]]; then
		local -a re=("${BSNG_BIN_DIR}/backupsystem")
		if [[ -n ${OPT_CONFIG:-} ]]; then
			re+=(--config "$(realpath -m -- "${OPT_CONFIG}")")
		fi
		if ((${OPT_CONFIG_DIR_SET:-0} != 0)); then
			re+=(--config-dir "${BSNG_CONFIG_DIR}")
		fi
		if ((${OPT_NO_COLOR:-0} != 0)); then
			re+=(--no-color)
		fi
		if ((${OPT_ASCII:-0} != 0)); then
			re+=(--ascii)
		fi
		re+=(tui)
		if ! have_cmd pkexec; then
			die "${EX_CONFIG}" "the TUI must run as root (pkexec not found)."
		fi
		exec pkexec "${re[@]}"
	fi

	# TUI_BIN et TUI_ARGS avant ctx_load : la TUI est la porte d'entrée d'un
	# compte neuf (lanceur de bureau), et l'offre d'initialisation a besoin des
	# deux pour relancer la CLI dans le bon mode.
	TUI_BIN=$(schedule_binary)
	# Le fichier en service : celui qu'on a passé, sinon le défaut du
	# répertoire de configuration (le centre du compte, en --user). C'est lui
	# que le menu « configuration » affiche, et celui que les commandes
	# relanceront après un chargement.
	TUI_CONF=${OPT_CONFIG:-${BSNG_CONFIG_DIR}/backupsystemNG.conf}
	_tui_args_reset

	_tui_icons
	# Centre vide : `ctx_load` mourait sur « configuration file not found »,
	# donc le lanceur de bureau ouvrait un terminal, affichait une erreur, et
	# se refermait — sans aucune action possible. `init` est donc proposé ici,
	# une fois, et SEULEMENT quand le fichier manque : une configuration
	# présente mais invalide reste refusée avant de prendre la main, comme
	# avant.
	#
	# Refus (ou échec) : on laisse `ctx_load` dire pourquoi, avec le conseil
	# que la CLI donne déjà — un seul message, donc, et il nomme la commande.
	local -i pret=0
	if [[ ! -e ${TUI_CONF} ]]; then
		# Faute de configuration, la langue est celle de la locale.
		tui_i18n_init
		_tui_say "$(t_t init.missing "${TUI_CONF}")"
		if _tui_confirm "$(t_t init.offer)" 1; then
			_tui_init && pret=1
		fi
	fi
	((pret != 0)) || ctx_load
	# Les catalogues après ctx_load : TUI_LANGUAGE vient de la configuration —
	# celle qu'on vient peut-être de créer.
	tui_i18n_init
	_tui_menu
	return "${EX_OK}"
}
