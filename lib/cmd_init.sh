# shellcheck enable=all
# shellcheck shell=bash
#
# init : crée la configuration, les listes d'exclusion et l'identité de la
# destination. Idempotent : ne remplace jamais un fichier existant sans --force.

cmd_init() {
	require_root
	need_cmd rsync
	need_cmd findmnt
	need_cmd flock

	local conf_dir=${BSNG_CONFIG_DIR}
	local conf_file=${OPT_CONFIG:-${BSNG_CONFIG_FILE}}

	ui_step "initialisation de ${BSNG_APP}"

	if [[ ! -d ${conf_dir} ]]; then
		mkdir -p -- "${conf_dir}"
		chmod 750 -- "${conf_dir}"
		log_info "répertoire de configuration créé : ${conf_dir}"
	fi

	# --- fichiers de configuration -------------------------------------
	local template_dir=${BSNG_SHARE_DIR:-}
	if [[ -z ${template_dir} || ! -d ${template_dir} ]]; then
		die "${EX_CONFIG}" "gabarits introuvables (share/backupsystemNG/templates)."
	fi

	local name src dst
	for name in backupsystemNG.conf exclude-full.txt exclude-home.txt; do
		src=${template_dir}/${name}
		dst=${conf_dir}/${name}
		if [[ ${name} == "backupsystemNG.conf" && -n ${OPT_CONFIG:-} ]]; then
			dst=${conf_file}
		fi
		if [[ ! -f ${src} ]]; then
			die "${EX_CONFIG}" "gabarit absent : ${src}"
		fi
		if [[ -f ${dst} ]] && ((${OPT_FORCE:-0} == 0)); then
			log_info "conserve l'existant : ${dst}"
			continue
		fi
		install -m 644 -- "${src}" "${dst}"
		log_info "fichier créé : ${dst}"
	done
	chmod 600 -- "${conf_file}" 2>/dev/null || true

	# --- destination ---------------------------------------------------
	config_load "${conf_file}"
	config_validate

	# les listes d'exclusion doivent suivre le répertoire de configuration
	local exfile
	for exfile in EXCLUDE_FULL EXCLUDE_HOME; do
		local current=${CFG[${exfile}]:-}
		local wanted
		case ${exfile} in
		EXCLUDE_FULL) wanted=${conf_dir}/exclude-full.txt ;;
		EXCLUDE_HOME) wanted=${conf_dir}/exclude-home.txt ;;
		esac
		if [[ ! -f ${current} && -f ${wanted} ]]; then
			config_set "${exfile}" "${wanted}" "${conf_file}"
			log_info "${exfile} pointe vers ${wanted}"
		fi
	done
	config_load "${conf_file}"

	if [[ -n ${OPT_DESTINATION:-} ]]; then
		config_set DESTINATION "${OPT_DESTINATION}" "${conf_file}"
		config_load "${conf_file}"
		config_validate
	fi

	DEST_RAW=${CFG[DESTINATION]}
	DEST_RAW=${DEST_RAW%/}
	DEST_META=${DEST_RAW}/.backupsystem
	HOST_RAW=$(uname -n)
	HOST_SAFE=$(sanitize_host "${HOST_RAW}")
	DEST_REPO=${DEST_RAW}/${HOST_SAFE}
	SNAP_ROOT=${DEST_REPO}/snapshots
	LOG_DIR=${DEST_META}/logs

	if [[ ! -d ${DEST_RAW} ]]; then
		if [[ -n ${OPT_DESTINATION:-} || ${OPT_FORCE:-0} -ne 0 ]]; then
			mkdir -p -- "${DEST_RAW}" || die "${EX_PREFLIGHT}" "impossible de créer ${DEST_RAW}"
		else
			die "${EX_PREFLIGHT}" "destination absente : ${DEST_RAW}. Monter le volume, ou relancer avec --destination pour la créer."
		fi
	fi
	if [[ ! -w ${DEST_RAW} ]]; then
		die "${EX_PREFLIGHT}" "destination non inscriptible : ${DEST_RAW}"
	fi

	# --- empreinte du système de fichiers ---------------------------------
	dest_fs_read "${DEST_RAW}" || die "${EX_PREFLIGHT}" "impossible de déterminer le système de fichiers de ${DEST_RAW}."
	local kind="mounted"
	if [[ ${DEST_FS_MOUNT} == "/" ]]; then
		if ((${OPT_ALLOW_LOCAL:-0} == 0)); then
			die "${EX_PREFLIGHT}" "destination sur le système de fichiers racine (${DEST_RAW} → /). Monter le volume attendu, ou assumer explicitement une sauvegarde locale avec --allow-local."
		fi
		kind="local"
	fi

	if dest_is_initialized && ((${OPT_REINIT:-0} == 0)); then
		# l'identité existante doit correspondre, sinon --reinit est requis
		dest_verify_identity
		log_info "destination déjà initialisée : identité et système de fichiers conservés"
	else
		local force=0
		if dest_is_initialized; then
			force=1
		fi
		dest_write_identity "${DEST_META}" "${kind}" "${force}"
	fi

	mkdir -p -- "${LOG_DIR}" "${SNAP_ROOT}"
	chmod 700 -- "${DEST_META}" "${LOG_DIR}" 2>/dev/null || true

	# --- récapitulatif -------------------------------------------------
	ui_ok "initialisation terminée"
	ui_kv "configuration" "${conf_file}"
	ui_kv "destination" "${DEST_RAW}"
	ui_kv "hôte" "${HOST_SAFE}"
	ui_kv "snapshots" "${SNAP_ROOT}"
	ui_say ""
	ui_say "Prochaines étapes :"
	ui_say "  1. ajuster ${conf_file} (sources, exclusions, rétention)"
	ui_say "  2. backupsystem doctor"
	ui_say "  3. backupsystem backup --dry-run"
	ui_say "  4. backupsystem backup"
	return "${EX_OK}"
}
