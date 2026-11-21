# shellcheck enable=all
# shellcheck shell=bash
#
# delete : suppressions explicites, toujours confirmées, toujours cantonnées
# à leur racine. Aucune suppression n'est un effet de bord d'une sauvegarde.

# Refuse les chemins système comme cible de vidage (RESTORE_DIR_*).
_delete_critical_path() {
	local path
	path=$(realpath -m -- "$1")
	case ${path} in
	/ | /bin | /boot | /dev | /etc | /home | /lib | /lib64 | /opt | /proc | /root | /run | /sbin | /srv | /sys | /usr | /var) return 0 ;;
	esac
	# refuser aussi tout parent direct d'un répertoire système
	local critical
	for critical in /etc /home /root /usr /var /boot /dev /proc /sys /run; do
		if [[ ${critical} == "${path}/"* ]]; then
			return 0
		fi
	done
	return 1
}

_delete_entries() {
	local dir=$1
	[[ -d ${dir} ]] || return 0
	local entry
	while IFS= read -r entry; do
		[[ -n ${entry} ]] || continue
		# un échec est rendu à l'appelant, il ne tue pas la boucle (piège ERR)
		local rrc=0
		_safe_rm_tree "${entry}" "${dir}" || rrc=$?
		((rrc == 0)) || log_warn_row "suppression incomplète" "${entry} (code ${rrc})"
	done < <(find "${dir}" -mindepth 1 -maxdepth 1)
}

delete_backups() {
	ui_info "suppression de tous les snapshots de $(dest_path "${DEST_REPO}")"
	ui_confirm "Supprimer ${DEST_REPO} ?" || die "${EX_CANCELLED}" "suppression annulée."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "rm -rf ${DEST_REPO}"
		return 0
	fi
	local rrc=0
	_safe_rm_tree "${DEST_REPO}" "${DEST_RAW}" || rrc=$?
	((rrc == 0)) || die "${EX_BACKUP}" "suppression impossible : ${DEST_REPO} (code ${rrc})"
	log_ok "snapshots supprimés : ${DEST_REPO}"
}

delete_part() {
	local part=$1
	local -a ids=()
	mapfile -t ids < <(snap_list)
	if ((${#ids[@]} == 0)); then
		ui_info "aucun snapshot"
		return 0
	fi
	ui_info "suppression de la partie '${part}' dans $(plural "${#ids[@]}" snapshot)"
	ui_confirm "Supprimer la partie '${part}' de tous les snapshots ?" || die "${EX_CANCELLED}" "suppression annulée."
	local id
	for id in "${ids[@]}"; do
		local target
		target=$(snap_dir "${id}")/${part}
		if [[ -d ${target} ]]; then
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry "rm -rf ${target}"
			else
				local rrc=0
				_safe_rm_tree "${target}" "${SNAP_ROOT}" || rrc=$?
				((rrc == 0)) || die "${EX_BACKUP}" "suppression impossible : ${target} (code ${rrc})"
			fi
		fi
	done
	log_ok "partie '${part}' supprimée"
}

delete_restore() {
	local -a dirs=("${CFG[RESTORE_DIR_ROOT]}" "${CFG[RESTORE_DIR_SPECIFIC]}")
	local dir
	for dir in "${dirs[@]}"; do
		[[ -d ${dir} ]] || continue
		if _delete_critical_path "${dir}"; then
			die "${EX_PREFLIGHT}" "dossier de restauration refusé (chemin système) : '${dir}'. Corriger RESTORE_DIR_* dans la configuration."
		fi
	done
	ui_info "suppression du contenu des dossiers de restauration"
	for dir in "${dirs[@]}"; do
		[[ -d ${dir} ]] && ui_say "  ${dir}"
	done
	ui_confirm "Vider ces dossiers ?" || die "${EX_CANCELLED}" "suppression annulée."
	for dir in "${dirs[@]}"; do
		[[ -d ${dir} ]] || continue
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "vider ${dir}"
			continue
		fi
		_delete_entries "${dir}"
	done
	log_ok "dossiers de restauration vidés"
}

delete_logs() {
	repo_dir_exists "$(repo_rel "${LOG_DIR}")" || {
		ui_info "aucun log"
		return 0
	}
	ui_info "suppression des logs dans ${LOG_DIR}"
	ui_confirm "Supprimer tous les logs ?" || die "${EX_CANCELLED}" "suppression annulée."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "vider ${LOG_DIR}"
		return 0
	fi
	_delete_entries "${LOG_DIR}"
	log_ok "logs supprimés"
}

delete_config() {
	local dir
	dir=$(dirname -- "$(config_file_path)")
	[[ -d ${dir} ]] || {
		ui_info "aucune configuration"
		return 0
	}
	# On ne vide pas un répertoire : on retire les fichiers de l'outil. --config
	# est global et libre ; « delete config » sur /etc/foo.conf vidait /etc.
	if _delete_critical_path "${dir}"; then
		die "${EX_USAGE}" "répertoire système, suppression refusée : ${dir}"
	fi
	local -a known=()
	local name
	for name in "$(basename -- "$(config_file_path)")" \
		backupsystemNG.conf exclude-full.txt exclude-specific.txt exclude-home.txt mail.conf; do
		[[ -f ${dir}/${name} ]] || continue
		in_array "${name}" "${known[@]}" || known+=("${name}")
	done
	if ((${#known[@]} == 0)); then
		ui_info "aucun fichier de ${BSNG_APP} dans ${dir}"
		return 0
	fi
	ui_info "suppression de $(plural "${#known[@]}" "fichier" "fichiers") de configuration dans ${dir}"
	ui_confirm "Supprimer la configuration de ${BSNG_APP} ?" || die "${EX_CANCELLED}" "suppression annulée."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "suppression de ${known[*]}"
		return 0
	fi
	for name in "${known[@]}"; do
		rc=0
		_safe_rm_tree "${dir}/${name}" "${dir}" || rc=$?
		((rc == 0)) || die "${EX_BACKUP}" "suppression impossible : ${dir}/${name}"
	done
	# le répertoire n'est retiré que s'il est vide (il peut contenir autre chose)
	rmdir -- "${dir}" 2>/dev/null || true
	log_ok "configuration supprimée"
}

cmd_delete() {
	require_root
	local what=${ARGS[0]:-}
	if [[ -z ${what} ]]; then
		die "${EX_USAGE}" "cible manquante : backups, specific, full, meta, restore, logs, config, all"
	fi

	# 'config' ne charge pas la configuration : elle peut être justement
	# cassée, et c'est le cas où l'on veut pouvoir la supprimer.
	case ${what} in
	backups | specific | full | meta | all)
		ctx_load
		dest_verify_identity
		;;
	restore | logs) ctx_load ;;
	config) ;;
	*) die "${EX_USAGE}" "cible inconnue : ${what}" ;;
	esac

	case ${what} in
	backups) delete_backups ;;
	specific) delete_part specific ;;
	full) delete_part full ;;
	meta) delete_part meta ;;
	restore) delete_restore ;;
	logs) delete_logs ;;
	config) delete_config ;;
	all)
		delete_backups
		delete_logs
		delete_config
		;;
	esac
	return "${EX_OK}"
}
