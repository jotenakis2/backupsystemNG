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
		TUI_EXIT=$'\uf08b'    # sign-out
		TUI_SYS=$'\uf0a0'     # hdd-o
		TUI_DATA=$'\uf015'    # home
		TUI_ALL=$'\uf00c'     # check
		TUI_CHECK=$'\uf058'   # check-circle
		TUI_ERR=$'\uf071'     # exclamation-triangle
		TUI_INFO=$'\uf05a'    # info-circle
		TUI_ARROW=$'\uf054'   # chevron-right
		TUI_SHIELD=$'\uf132'  # shield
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

_tui_header() {
	local title=$1
	gum style --border double --border-foreground 212 --foreground 212 \
		--padding "0 2" --margin "1 0" --bold " ${TUI_SHIELD}  ${title} "
}

_tui_choose() {
	local header=$1
	shift
	gum choose --header "${header}" --height 14 \
		--cursor "${TUI_ARROW} " --cursor.foreground 212 --selected.foreground 212 "$@"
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

_tui_pause() {
	printf '\n'
	read -r -p "  ${TUI_INFO}  $(t_t tui.press_enter) " _ || true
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

# Liste des snapshots des DEUX arbres : lignes « famille<TAB>identifiant »,
# system puis data, du plus récent au plus ancien dans chaque arbre. Pose
# SNAP_FAMILY pour chaque arbre lu (les manifestes en dépendent).
_tui_snapshot_rows() {
	local fam id
	for fam in "${SNAP_FAMILIES[@]}"; do
		SNAP_FAMILY=${fam}
		while IFS= read -r id; do
			[[ -n ${id} ]] || continue
			printf '%s\t%s\n' "${fam}" "${id}"
		done < <(snap_order_newest_first)
	done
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
		# Pose explicite : le « latest » annoncé est celui de CET arbre — résolu
		# une fois par arbre, pas une fois par snapshot.
		SNAP_FAMILY=${fam}
		if [[ -z ${latest_of[${fam}]:-} ]]; then
			latest_of[${fam}]=$(snap_latest) || latest_of[${fam}]=""
		fi
		latest=${latest_of[${fam}]}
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
	if [[ ${fam} == "data" ]]; then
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

_tui_snapshots() {
	local -a rows=() listing=()
	# Le listing interroge le DÉPÔT (ssh : un aller-retour par snapshot) : sans
	# une ligne qui bouge, l'écran reste sur le titre et la TUI paraît figée —
	# vécu, une minute de silence avant que le tableau n'apparaisse.
	ui_ticker_start "$(t_t snapshots.reading)"
	mapfile -t listing < <(_tui_snapshot_rows)
	ui_ticker_stop
	local row fam id status size files mark latest
	# `latest` ne dépend que de l'ARBRE : une résolution par famille, pas une par
	# snapshot (chacune relisait le dépôt pour un chiffre identique).
	local -A latest_of=()
	for row in "${listing[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		SNAP_FAMILY=${fam}
		if [[ -z ${latest_of[${fam}]:-} ]]; then
			latest_of[${fam}]=$(snap_latest) || latest_of[${fam}]=""
		fi
		latest=${latest_of[${fam}]}
		status=$(snap_manifest_get "${id}" STATUS) || status="?"
		# La taille vient du MANIFESTE (`SIZE_BYTES`, écrit par le run), pas
		# d'un `du` distant par snapshot : c'est ce `du` qui faisait la minute
		# d'attente, et `list` lit déjà cette clé.
		size=$(snap_manifest_get "${id}" SIZE_BYTES) || size=""
		[[ ${size} =~ ^[0-9]+$ ]] || size=0
		files=$(snap_manifest_get "${id}" FILES) || files="?"
		mark=""
		if [[ ${id} == "${latest}" ]]; then
			mark="yes"
		fi
		rows+=("${fam},${id},${status},$(fmt_bytes "${size}"),${files},${mark}")
	done

	if ((${#rows[@]} == 0)); then
		_tui_say "$(t_t snapshots.none "${SNAP_ROOT}")"
		_tui_pause
		return 0
	fi

	# Tableau en TEXTE, pas `gum table` : celui-ci est un SÉLECTEUR interactif
	# (flèches, ENTER) qui redessine en boucle et ne rend la ligne choisie qu'à
	# ENTER — l'en-tête s'affichait seul, puis les lignes en CSV sortaient après
	# la touche. Un affichage n'a rien à demander.
	local out
	out=$(mktemp) || {
		_tui_fail "$(t_t snapshots.tmp)"
		_tui_pause
		return 0
	}
	{
		printf '%-7s %-34s %-8s %9s %6s  %s\n' \
			"$(t_t snapshots.col_family)" "$(t_t snapshots.col_snapshot)" \
			"$(t_t snapshots.col_status)" "$(t_t snapshots.col_size)" \
			"$(t_t snapshots.col_files)" "$(t_t snapshots.col_latest)"
		local f i st sz fl mk
		for row in "${rows[@]}"; do
			IFS=, read -r f i st sz fl mk <<<"${row}"
			printf '%-7s %-34s %-8s %9s %6s  %s\n' \
				"${f}" "${i}" "${st}" "${sz}" "${fl}" "${mk}"
		done
	} >"${out}"
	gum pager <"${out}" || true
	rm -f -- "${out}"
	_tui_pause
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
	local -i has_sum=0
	if repo_file_exists "$(snap_rel "${id}")/checksums.sha256"; then
		has_sum=1
	fi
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

_tui_archive() {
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
		items+=("$(tui_item "${TUI_SNAPS}" "${fam}  ${id}")")
	done
	local choice
	choice=$(_tui_choose "$(t_t archive.which)" "${items[@]}") || return 0
	row=${choice#*  }
	fam=${row%%  *}
	id=${row##*  }

	local out
	out=$(_tui_input "$(t_t archive.output) " "${CFG[ARCHIVE_DIR]:-${DEST_RAW}}") || return 0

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
	local -a archives=()
	mapfile -t archives < <(find "${dir}" -maxdepth 1 -type f -name '*.tar.zst' -printf '%f\n' 2>/dev/null | sort)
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

_tui_schedule() {
	local action
	local -a actions=(
		"$(tui_item "${TUI_CLOCK}" "$(t_t schedule.status)")"
		"$(tui_item "${TUI_INFO}" "$(t_t schedule.show)")"
		"$(tui_item "${TUI_CLOCK}" "$(t_t schedule.install)")"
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
		_tui_say "$(t_t tui.command) $(_tui_args_render "${TUI_ARGS[@]}" "${args[@]}")"
		if ! _tui_confirm "$(t_t schedule.start)"; then
			return 0
		fi
		_tui_run action.schedule "${args[@]}"
		;;
	3)
		if ! _tui_confirm "$(t_t schedule.confirm_remove)"; then
			return 0
		fi
		_tui_run action.schedule_remove schedule remove
		;;
	*) return 0 ;;
	esac
	_tui_pause
}

_tui_config() {
	local action
	local -a actions=(
		"$(tui_item "${TUI_INFO}" "$(t_t config.show)")"
		"$(tui_item "${TUI_VERIFY}" "$(t_t config.check)")"
		"$(tui_item "${TUI_GEAR}" "$(t_t config.edit)")"
	)
	action=$(_tui_choose "$(t_t config.title)" "${actions[@]}") || return 0

	case $(_tui_choice_index "${action}" "${actions[@]}") in
	0) _tui_paged config show ;;
	1) _tui_run action.config_check config check ;;
	2) _tui_run action.config_edit config edit ;;
	*) return 0 ;;
	esac
	_tui_pause
}

_tui_doctor() {
	_tui_paged doctor
	_tui_pause
}

# --- boucle principale ----------------------------------------------------
_tui_menu() {
	local -a items=(
		"$(tui_item "${TUI_BACKUP}" "$(t_t menu.backup)")"
		"$(tui_item "${TUI_RESTORE}" "$(t_t menu.restore)")"
		"$(tui_item "${TUI_SNAPS}" "$(t_t menu.snapshots)")"
		"$(tui_item "${TUI_VERIFY}" "$(t_t menu.verify)")"
		"$(tui_item "${TUI_PRUNE}" "$(t_t menu.prune)")"
		"$(tui_item "${TUI_ARCHIVE}" "$(t_t menu.archive)")"
		"$(tui_item "${TUI_CLOUD}" "$(t_t menu.push)")"
		"$(tui_item "${TUI_CLOCK}" "$(t_t menu.schedule)")"
		"$(tui_item "${TUI_GEAR}" "$(t_t menu.config)")"
		"$(tui_item "${TUI_DOCTOR}" "$(t_t menu.doctor)")"
		"$(tui_item "${TUI_EXIT}" "$(t_t menu.quit)")"
	)
	while true; do
		_tui_header "${BSNG_APP} ${BSNG_VERSION} — ${HOST_SAFE}"
		local choice idx
		choice=$(_tui_choose "$(t_t menu.question)" "${items[@]}") || break
		idx=$(_tui_choice_index "${choice}" "${items[@]}")
		((idx >= 0)) || continue
		case ${idx} in
		0) _tui_backup ;;
		1) _tui_restore ;;
		2) _tui_snapshots ;;
		3) _tui_verify ;;
		4) _tui_prune ;;
		5) _tui_archive ;;
		6) _tui_push ;;
		7) _tui_schedule ;;
		8) _tui_config ;;
		9) _tui_doctor ;;
		10) break ;;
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

	if ((EUID != 0)) && [[ ${BSNG_TESTING:-0} != 1 ]]; then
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

	ctx_load
	TUI_BIN=$(schedule_binary)
	TUI_ARGS=()
	if [[ -n ${OPT_CONFIG:-} ]]; then
		TUI_ARGS+=(--config "${OPT_CONFIG}")
	fi
	if ((${OPT_CONFIG_DIR_SET:-0} != 0)); then
		TUI_ARGS+=(--config-dir "${BSNG_CONFIG_DIR}")
	fi

	_tui_icons
	# Les catalogues après ctx_load : TUI_LANGUAGE vient de la configuration.
	tui_i18n_init
	_tui_menu
	return "${EX_OK}"
}
