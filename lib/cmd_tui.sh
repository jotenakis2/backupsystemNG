# shellcheck enable=all
# shellcheck shell=bash
#
# TUI Gum : menus et actions interactifs. Aucune logique métier ici : chaque
# action appelle la CLI (même processus binaire, mêmes options globales), ce
# qui garantit un comportement identique en ligne de commande et en TUI.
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

_tui_confirm() {
	local question=$1
	local -i default=${2:-0}
	if ((default != 0)); then
		gum confirm --affirmative "Yes" --negative "No" --default "${question}"
	else
		gum confirm --affirmative "Yes" --negative "No" "${question}"
	fi
}

_tui_input() {
	local prompt=$1
	local default=${2:-}
	gum input --prompt "${prompt}" --value "${default}" --width 50
}

_tui_pause() {
	printf '\n'
	read -r -p "  ${TUI_INFO}  Press Enter to return to the menu… " _ || true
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

# Lance la CLI avec les options globales héritées.
_tui_run() {
	local description=$1
	shift
	local -i rc=0
	"${TUI_BIN}" "${TUI_ARGS[@]}" "$@" || rc=$?
	if ((rc == 0)); then
		printf '\n'
		_tui_ok "${description}: done"
	else
		printf '\n'
		_tui_fail "${description}: failed (code ${rc})"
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
	gum pager <"${tmp}"
	rm -f -- "${tmp}"
	if ((rc != 0)); then
		_tui_fail "command failed (code ${rc})"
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
		_tui_fail "both families are disabled (BACKUP_SYSTEM=false, BACKUP_DATA=false)"
		_tui_pause
		return 0
	elif ((sys_on != 0)) && ((data_on != 0)); then
		choice=$(_tui_choose "What should be backed up?" \
			"${TUI_ALL}  All (system + data)" \
			"${TUI_SYS}  System" \
			"${TUI_DATA}  Data") || return 0
		case ${choice#*  } in
		"All (system + data)") parts="" ;;
		"System") parts="system" ;;
		"Data") parts="data" ;;
		*) return 0 ;;
		esac
	elif ((sys_on != 0)); then
		_tui_say "Only the system family is enabled in this configuration."
		parts="system"
	else
		_tui_say "Only the data family is enabled in this configuration."
		parts="data"
	fi

	tag=$(_tui_input "Tag (optional): " "") || return 0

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
	ck=$(_tui_choose "SHA-256 checksums?" \
		"${TUI_INFO}  Per the configuration (${CFG[CHECKSUMS]:-false})" \
		"${TUI_VERIFY}  All, for this run (--checksums)") || return 0
	case ${ck#*  } in
	"All, for this run (--checksums)") args+=(--checksums) ;;
	esac
	if _tui_confirm "Dry run only (--dry-run)?"; then
		args+=(--dry-run)
	fi

	_tui_say "Command: backupsystem ${TUI_ARGS[*]:+${TUI_ARGS[*]} }${args[*]}"
	if ! _tui_confirm "Start the backup?" 1; then
		return 0
	fi
	_tui_run "backup" "${args[@]}"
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
	mapfile -t rows < <(_tui_snapshot_rows)
	if ((${#rows[@]} == 0)); then
		_tui_fail "no snapshot to restore"
		_tui_pause
		return 0
	fi

	local -a items=()
	local row fam id latest label
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		# Pose explicite : le « latest » annoncé est celui de CET arbre.
		SNAP_FAMILY=${fam}
		latest=$(snap_latest) || latest=""
		label="${TUI_SNAPS}  ${fam}  ${id}"
		if [[ ${id} == "${latest}" ]]; then
			label+=" (latest)"
		fi
		items+=("${label}")
	done

	local choice
	choice=$(_tui_choose "Which snapshot to restore?" "${items[@]}") || return 0
	row=${choice#*  }
	row=${row% (latest)}
	fam=${row%%  *}
	id=${row##*  }

	# Le menu ne propose que la partie de l'arbre choisi : elle porte son nom.
	local part_choice part
	if [[ ${fam} == "data" ]]; then
		part_choice=$(_tui_choose "Which part to restore?" \
			"${TUI_ALL}  All (data)" \
			"${TUI_DATA}  Data") || return 0
		case ${part_choice#*  } in
		"All (data)") part="all" ;;
		"Data") part="data" ;;
		*) return 0 ;;
		esac
	else
		part_choice=$(_tui_choose "Which part to restore?" \
			"${TUI_ALL}  All (system)" \
			"${TUI_SYS}  System") || return 0
		case ${part_choice#*  } in
		"All (system)") part="all" ;;
		"System") part="system" ;;
		*) return 0 ;;
		esac
	fi

	local -a args=(restore --snapshot "${id}" --part "${part}")
	local target=""

	if [[ ${part} == "data" ]]; then
		local -a srcs=()
		mapfile -t srcs < <(config_sources)
		if ((${#srcs[@]} == 0)); then
			_tui_fail "no data path configured"
			_tui_pause
			return 0
		fi
		if ((${#srcs[@]} > 1)); then
			local src_choice
			src_choice=$(_tui_choose "Which source?" "${srcs[@]}") || return 0
			args+=(--source "${src_choice}")
		fi
	fi

	if [[ ${part} == "all" ]]; then
		_tui_say "Restoring to the configured directories (${CFG[RESTORE_DIR_SYSTEM]}, ${CFG[RESTORE_DIR_DATA]})"
	else
		case ${part} in
		system) target=${CFG[RESTORE_DIR_SYSTEM]} ;;
		data) target=${CFG[RESTORE_DIR_DATA]} ;;
		esac
		target=$(_tui_input "Restore directory: " "${target}") || return 0
		args+=(--to "${target}")
	fi

	if _tui_confirm "Create the restore directory if it is missing?"; then
		args+=(--mkdir)
	fi

	_tui_say "Command: backupsystem ${TUI_ARGS[*]:+${TUI_ARGS[*]} }${args[*]}"
	if ! _tui_confirm "Restore now?"; then
		return 0
	fi
	_tui_run "restore" "${args[@]}"
	_tui_pause
}

_tui_snapshots() {
	local -a rows=() listing=()
	mapfile -t listing < <(_tui_snapshot_rows)
	local row fam id status size files mark latest
	for row in "${listing[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		# Pose explicite : manifeste, taille et latest de CET arbre.
		SNAP_FAMILY=${fam}
		latest=$(snap_latest) || latest=""
		status=$(snap_manifest_get "${id}" STATUS) || status="?"
		size=$(snap_size_bytes "${id}") || size=0
		files=$(snap_manifest_get "${id}" FILES) || files="?"
		mark=""
		if [[ ${id} == "${latest}" ]]; then
			mark="yes"
		fi
		rows+=("${fam},${id},${status},$(fmt_bytes "${size}"),${files},${mark}")
	done

	if ((${#rows[@]} == 0)); then
		_tui_say "No snapshot in ${SNAP_ROOT} (system, data)"
		_tui_pause
		return 0
	fi

	# Tableau en TEXTE, pas `gum table` : celui-ci est un SÉLECTEUR interactif
	# (flèches, ENTER) qui redessine en boucle et ne rend la ligne choisie qu'à
	# ENTER — l'en-tête s'affichait seul, puis les lignes en CSV sortaient après
	# la touche. Un affichage n'a rien à demander.
	local out
	out=$(mktemp) || {
		_tui_fail "cannot create a temporary file"
		_tui_pause
		return 0
	}
	{
		printf '%-7s %-34s %-8s %9s %6s  %s\n' FAMILY SNAPSHOT STATUS SIZE FILES LATEST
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
		_tui_fail "no snapshot to verify"
		_tui_pause
		return 0
	fi

	local -a items=()
	local row fam id
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		items+=("${TUI_SNAPS}  ${fam}  ${id}")
	done

	local choice
	choice=$(_tui_choose "Which snapshot to verify?" "${items[@]}") || return 0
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
			"${TUI_VERIFY}  Integrity: SHA-256 checksums"
			"${TUI_VERIFY}  Integrity, 200 checksums"
			"${TUI_INFO}  Structure + readability (--health)"
		)
	else
		_tui_say "No checksums.sha256 in this snapshot: only the readability check can run."
		levels=("${TUI_INFO}  Structure + readability (--health)")
	fi
	local mode
	mode=$(_tui_choose "Which check level?" "${levels[@]}") || return 0

	# --part dit à verify QUEL arbre il contrôle : deux snapshots peuvent porter
	# le même identifiant.
	local -a args=(verify --snapshot "${id}" --part system)
	[[ ${fam} == "data" ]] && args=(verify --snapshot "${id}" --part data)
	case ${mode#*  } in
	"Integrity, 200 checksums") args+=(--sample 200) ;;
	"Structure + readability (--health)") args+=(--health) ;;
	esac

	_tui_run "verification" "${args[@]}"
	_tui_pause
}

_tui_prune() {
	# Une politique par arbre : demander un seul jeu de compteurs reviendrait à
	# appliquer au système la fréquence des données, ce que la v3 corrige.
	local -a policy=()
	local fam last daily weekly monthly famu
	for fam in system data; do
		famu=${fam^^}
		last=$(_tui_input "Keep the last N ${fam} snapshots: " "${CFG[KEEP_${famu}_LAST]}") || return 0
		daily=$(_tui_input "Keep one ${fam} snapshot per day over N days: " "${CFG[KEEP_${famu}_DAILY]}") || return 0
		weekly=$(_tui_input "Keep one ${fam} snapshot per week over N weeks: " "${CFG[KEEP_${famu}_WEEKLY]}") || return 0
		monthly=$(_tui_input "Keep one ${fam} snapshot per month over N months: " "${CFG[KEEP_${famu}_MONTHLY]}") || return 0
		policy+=(
			"--keep-${fam}-last" "${last}"
			"--keep-${fam}-daily" "${daily}"
			"--keep-${fam}-weekly" "${weekly}"
			"--keep-${fam}-monthly" "${monthly}"
		)
	done

	_tui_say "Deletion preview:"
	_tui_paged prune "${policy[@]}" --dry-run --yes
	if ! _tui_confirm "Apply these deletions?"; then
		return 0
	fi
	_tui_run "prune" prune "${policy[@]}" --yes
	_tui_pause
}

_tui_archive() {
	local -a rows=()
	mapfile -t rows < <(_tui_snapshot_rows)
	if ((${#rows[@]} == 0)); then
		_tui_fail "no snapshot to archive"
		_tui_pause
		return 0
	fi

	local -a items=()
	local row fam id
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		items+=("${TUI_SNAPS}  ${fam}  ${id}")
	done
	local choice
	choice=$(_tui_choose "Which snapshot to archive?" "${items[@]}") || return 0
	row=${choice#*  }
	fam=${row%%  *}
	id=${row##*  }

	local out
	out=$(_tui_input "Output directory: " "${CFG[ARCHIVE_DIR]:-${DEST_RAW}}") || return 0

	_tui_say "Archive: ${out}/${HOST_SAFE}-${fam}-${id}.tar.zst"
	if ! _tui_confirm "Create the archive?"; then
		return 0
	fi
	# --part choisit l'arbre à archiver (les deux peuvent porter le même id).
	local arch_part="system"
	[[ ${fam} == "data" ]] && arch_part="data"
	_tui_run "archive" archive --snapshot "${id}" --part "${arch_part}" --output "${out}"
	_tui_pause
}

_tui_push() {
	local remote
	remote=$(_tui_input "rclone remote: " "${CFG[RCLONE_REMOTE]:-}") || return 0
	if [[ -z ${remote} ]]; then
		_tui_fail "no rclone remote configured"
		_tui_pause
		return 0
	fi

	local dir
	dir=${CFG[ARCHIVE_DIR]:-${DEST_RAW}}
	local -a archives=()
	mapfile -t archives < <(find "${dir}" -maxdepth 1 -type f -name '*.tar.zst' -printf '%f\n' 2>/dev/null | sort)
	if ((${#archives[@]} == 0)); then
		_tui_fail "no archive in ${dir} (use Archive first)"
		_tui_pause
		return 0
	fi

	local -a items=()
	local archive
	for archive in "${archives[@]}"; do
		items+=("${TUI_ARCHIVE}  ${archive}")
	done
	local choice
	choice=$(_tui_choose "Which archive to upload?" "${items[@]}") || return 0
	archive=${choice#*  }

	_tui_say "Uploading ${archive} to ${remote}"
	if ! _tui_confirm "Start the transfer?"; then
		return 0
	fi
	_tui_run "transfer" push --archive "${dir}/${archive}" --remote "${remote}"
	_tui_pause
}

_tui_schedule() {
	local action
	action=$(_tui_choose "systemd scheduling" \
		"${TUI_CLOCK}  Timer status" \
		"${TUI_INFO}  Unit preview" \
		"${TUI_CLOCK}  Install / update" \
		"${TUI_PRUNE}  Remove the schedule") || return 0

	case ${action#*  } in
	"Timer status")
		_tui_paged schedule status
		;;
	"Unit preview")
		_tui_paged schedule show
		;;
	"Install / update")
		local time
		time=$(_tui_input "Daily time (HH:MM): " "02:00") || return 0
		local prune
		prune=$(_tui_input "Prune (OnCalendar): " "Sun *-*-* 04:00:00") || return 0
		# Archive + push : le seul couple qui suppose ARCHIVE_DIR,
		# RCLONE_REMOTE et rclone — donc une question, pas un défaut.
		local arch
		arch=$(_tui_input "Archive + push (OnCalendar, empty = none): " "") || return 0
		local -a args=(schedule install --daily "${time}" --prune-calendar "${prune}")
		[[ -z ${arch} ]] || args+=(--archive-calendar "${arch}")
		if _tui_confirm "Without scheduled pruning?"; then
			args+=(--no-prune)
		fi
		_tui_say "Command: backupsystem ${TUI_ARGS[*]:+${TUI_ARGS[*]} }${args[*]}"
		if ! _tui_confirm "Install the schedule?"; then
			return 0
		fi
		_tui_run "schedule" "${args[@]}"
		;;
	"Remove the schedule")
		if ! _tui_confirm "Disable and remove the backupsystemNG timers?"; then
			return 0
		fi
		_tui_run "schedule removal" schedule remove
		;;
	esac
	_tui_pause
}

_tui_config() {
	local action
	action=$(_tui_choose "Configuration" \
		"${TUI_INFO}  Show" \
		"${TUI_VERIFY}  Check" \
		"${TUI_GEAR}  Edit") || return 0

	case ${action#*  } in
	"Show")
		_tui_paged config show
		;;
	"Check")
		_tui_run "configuration check" config check
		;;
	"Edit")
		_tui_run "configuration edit" config edit
		;;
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
		"${TUI_BACKUP}  Backup"
		"${TUI_RESTORE}  Restore"
		"${TUI_SNAPS}  Snapshots"
		"${TUI_VERIFY}  Verify"
		"${TUI_PRUNE}  Prune"
		"${TUI_ARCHIVE}  Archive"
		"${TUI_CLOUD}  Upload to the cloud"
		"${TUI_CLOCK}  Scheduling"
		"${TUI_GEAR}  Configuration"
		"${TUI_DOCTOR}  Diagnostic"
		"${TUI_EXIT}  Quit"
	)
	while true; do
		_tui_header "${BSNG_APP} ${BSNG_VERSION} — ${HOST_SAFE}"
		local choice
		choice=$(_tui_choose "What do you want to do?" "${items[@]}") || break
		case ${choice#*  } in
		"Backup") _tui_backup ;;
		"Restore") _tui_restore ;;
		"Snapshots") _tui_snapshots ;;
		"Verify") _tui_verify ;;
		"Prune") _tui_prune ;;
		"Archive") _tui_archive ;;
		"Upload to the cloud") _tui_push ;;
		"Scheduling") _tui_schedule ;;
		"Configuration") _tui_config ;;
		"Diagnostic") _tui_doctor ;;
		"Quit") break ;;
		*) ;;
		esac
	done
	_tui_say "Goodbye."
}

# --- point d'entrée -------------------------------------------------------
cmd_tui() {
	if [[ ! -t 0 || ! -t 1 ]]; then
		die "${EX_USAGE}" "the TUI requires an interactive terminal (stdin and stdout)."
	fi
	need_cmd gum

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
	_tui_menu
	return "${EX_OK}"
}
