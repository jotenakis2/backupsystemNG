# shellcheck enable=all
# shellcheck shell=bash
#
# config : consultation, vérification et modification de la configuration.

cmd_config() {
	local action=${ARGS[0]:-show}

	case ${action} in
	path)
		printf '%s\n' "$(config_file_path)"
		return "${EX_OK}"
		;;
	show)
		config_load
		local -a keys=(
			ARCHIVE_DIR BACKUP_FULL BACKUP_METADATA CHECKSUMS
			DESTINATION EMAIL EXCLUDE_BUILD_DIRS EXCLUDE_FULL EXCLUDE_HOME
			FULL_SOURCE KEEP_DAILY KEEP_LAST
			KEEP_MONTHLY KEEP_WEEKLY LOG_EXCLUSIONS LOG_GROUP MAIL_COMMAND MIN_FREE NICENESS RCLONE_REMOTE
			RESTORE_DIR_ROOT RESTORE_DIR_SPECIFIC RSYNC_ARGS_FULL
			RSYNC_ARGS_SPECIFIC SOURCES UMASK
		)
		local key
		for key in "${keys[@]}"; do
			ui_kv "${key}" "${CFG[${key}]:-}"
		done
		return "${EX_OK}"
		;;
	check)
		config_load
		if config_validate relaxed >/dev/null; then
			ui_ok "configuration valide : $(config_file_path)"
			return "${EX_OK}"
		fi
		ui_err "configuration invalide : $(config_file_path)"
		config_validate relaxed || true
		# sortie directe : un 'return' non nul déclencherait le piège ERR
		exit "${EX_CONFIG}"
		;;
	get)
		local key=${ARGS[1]:-}
		[[ -n ${key} ]] || die "${EX_USAGE}" "clé manquante (config get CLE)"
		config_load
		config_is_known "${key}" || die "${EX_USAGE}" "clé inconnue : ${key}"
		printf '%s\n' "${CFG[${key}]:-}"
		return "${EX_OK}"
		;;
	set)
		local key=${ARGS[1]:-}
		local value=${ARGS[2]:-}
		[[ -n ${key} ]] || die "${EX_USAGE}" "clé manquante (config set CLE VALEUR)"
		require_root
		config_is_known "${key}" || die "${EX_USAGE}" "clé inconnue : ${key}"
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "${key}=\"${value}\" dans $(config_file_path)"
			return "${EX_OK}"
		fi
		config_set "${key}" "${value}"
		ui_ok "${key} mis à jour dans $(config_file_path)"
		return "${EX_OK}"
		;;
	edit)
		require_root
		local editor=${EDITOR:-vi}
		have_cmd "${editor}" || die "${EX_CONFIG}" "éditeur introuvable : ${editor}"
		"${editor}" "$(config_file_path)"
		return "${EX_OK}"
		;;
	*)
		die "${EX_USAGE}" "action inconnue : ${action} (path, show, check, get, set, edit)"
		;;
	esac
}
