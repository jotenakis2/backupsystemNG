# shellcheck enable=all
# shellcheck shell=bash
#
# init : crée la configuration, les listes d'exclusion et l'identité de la
# destination. Idempotent : ne remplace jamais un fichier existant sans --force.

# Exécute une action d'initialisation, ou l'annonce en --dry-run.
_init_do() {
	local description=$1
	shift
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "${description}"
		return 0
	fi
	"$@"
}

cmd_init() {
	require_root
	# `init` écrit la configuration : c'est l'endroit pour convertir une fois un
	# ancien DEST_TRANSPORT=local (voir config_migrate_transport).
	export BSNG_CONFIG_MIGRATE=1
	need_cmd rsync
	need_cmd findmnt
	need_cmd flock

	local conf_dir=${BSNG_CONFIG_DIR}
	local conf_file=${OPT_CONFIG:-${BSNG_CONFIG_FILE}}
	local -i dry=${OPT_DRY_RUN:-0}

	# Destination déjà configurée : la changer n'est pas une initialisation mais
	# un déplacement du dépôt (l'ancien devient orphelin, `latest`, `list` et
	# `restore` pointent ailleurs). Lu AVANT la création du fichier : après, on
	# ne saurait plus distinguer « première configuration » de « remplacement ».
	local preexisting_dest=""
	if [[ -f ${conf_file} ]]; then
		preexisting_dest=$(sed -n 's/^[[:space:]]*DESTINATION="\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' \
			-- "${conf_file}" 2>/dev/null | head -1) || preexisting_dest=""
	fi

	ui_step "initialisation de ${BSNG_APP}"

	if [[ ! -d ${conf_dir} ]]; then
		if ((dry == 0)); then
			mkdir -p -- "${conf_dir}"
			chmod 750 -- "${conf_dir}"
		fi
		log_info "répertoire de configuration à créer : ${conf_dir}"
	fi

	# --- fichiers de configuration -------------------------------------
	local template_dir=${BSNG_SHARE_DIR:-}
	if [[ -z ${template_dir} || ! -d ${template_dir} ]]; then
		die "${EX_CONFIG}" "gabarits introuvables (share/backupsystemNG/templates)."
	fi

	# Migration : l'ancienne liste « exclude-home.txt » est reprise sous son
	# nouveau nom, contenu compris — les motifs ajoutés à la main sont du travail
	# de l'utilisateur, pas un fichier par défaut à écraser.
	if [[ -f ${conf_dir}/exclude-home.txt && ! -f ${conf_dir}/exclude-specific.txt ]]; then
		if ((dry != 0)); then
			ui_dry "migration de exclude-home.txt vers exclude-specific.txt"
		else
			cp -p -- "${conf_dir}/exclude-home.txt" "${conf_dir}/exclude-specific.txt" 2>/dev/null &&
				log_info "liste d'exclusions renommée : exclude-specific.txt (contenu de exclude-home.txt conservé)"
		fi
	fi

	local name src dst
	for name in backupsystemNG.conf exclude-full.txt exclude-specific.txt; do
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
		if ((dry != 0)); then
			ui_dry "création de ${dst}"
			continue
		fi
		install -m 644 -- "${src}" "${dst}"
		log_info "fichier créé : ${dst}"
	done
	if ((dry == 0)); then
		chmod 600 -- "${conf_file}" 2>/dev/null || true
	fi

	if ((dry != 0)) && [[ ! -f ${conf_file} ]]; then
		ui_dry "lecture de ${conf_file} (inexistant en simulation)"
		log_ok "simulation terminée : aucun fichier écrit"
		return "${EX_OK}"
	fi

	# --- destination ---------------------------------------------------
	config_load "${conf_file}"
	config_validate

	# les listes d'exclusion doivent suivre le répertoire de configuration
	local exfile
	for exfile in EXCLUDE_FULL EXCLUDE_SPECIFIC; do
		local current=${CFG[${exfile}]:-}
		local wanted
		case ${exfile} in
		EXCLUDE_FULL) wanted=${conf_dir}/exclude-full.txt ;;
		EXCLUDE_SPECIFIC) wanted=${conf_dir}/exclude-specific.txt ;;
		esac
		if [[ ! -f ${current} && -f ${wanted} ]]; then
			_init_do "configuration de ${exfile} vers ${wanted}" config_set "${exfile}" "${wanted}" "${conf_file}"
			log_info "${exfile} pointe vers ${wanted}"
		fi
	done
	if ((dry == 0)); then
		config_load "${conf_file}"
	fi

	if [[ -n ${OPT_DESTINATION:-} ]]; then
		# Un système de fichiers virtuel (proc, sysfs, devtmpfs…) n'est pas un
		# disque : y écrire des sauvegardes n'a aucun sens et pollue l'arbre
		# système. Constaté en VM : `init --destination /dev` était accepté et
		# réécrivait la configuration vers un dossier inutilisable.
		if [[ -d ${OPT_DESTINATION} ]]; then
			local fs_type=''
			fs_type=$(findmnt -n -o FSTYPE -T "${OPT_DESTINATION}" 2>/dev/null) || fs_type=''
			case ${fs_type} in
				proc | sysfs | devtmpfs | devpts | cgroup | cgroup2 | tracefs | debugfs | securityfs | pstore | bpf | autofs | configfs | fusectl)
					die "${EX_CONFIG}" "destination refusée : ${OPT_DESTINATION} est sur un système de fichiers virtuel (${fs_type})"
					;;
			esac
		fi
		if ((dry == 0)) && [[ -n ${preexisting_dest} ]] &&
			[[ ${preexisting_dest%/} != "${OPT_DESTINATION%/}" ]]; then
			ui_confirm "Remplacer la destination ${preexisting_dest} par ${OPT_DESTINATION} ?" ||
				die "${EX_CANCELLED}" "destination inchangée : ${preexisting_dest}"
		fi
		if ((dry == 0)); then
			# Valider AVANT d'écrire : une destination refusée ne doit pas laisser
			# la configuration dans un état invalide. Constaté en VM : `init
			# --destination /` sortait en erreur mais avait déjà écrit
			# DESTINATION="/", et tous les appels suivants échouaient ensuite.
			local staged=${conf_file}.stage.$$
			local errs=''
			if ! cp -- "${conf_file}" "${staged}" 2>/dev/null; then
				die "${EX_CONFIG}" "impossible de préparer une copie de travail : ${conf_file}"
			fi
			if ! errs=$( (config_set DESTINATION "${OPT_DESTINATION}" "${staged}" \
				&& config_load "${staged}" && config_validate) 2>&1 ); then
				rm -f -- "${staged}"
				[[ -n ${errs} ]] && printf '%s\n' "${errs}" >&2
				die "${EX_CONFIG}" "destination refusée : ${OPT_DESTINATION} (configuration inchangée)"
			fi
			cp -- "${staged}" "${conf_file}"
			rm -f -- "${staged}"
			config_load "${conf_file}"
			log_info "destination configurée : ${OPT_DESTINATION}"
		else
			CFG[DESTINATION]="${OPT_DESTINATION}"
		fi
	fi

	if [[ -n ${OPT_TRANSPORT:-} ]]; then
		# Le transport décrit la destination, comme son empreinte : il se fixe à
		# l'initialisation, et la validation se fait sur une copie de travail pour
		# qu'un refus ne laisse pas une configuration incohérente derrière lui.
		if ((dry == 0)); then
			local tstage=${conf_file}.stage.$$
			local terrs=''
			cp -- "${conf_file}" "${tstage}" 2>/dev/null ||
				die "${EX_CONFIG}" "impossible de préparer une copie de travail : ${conf_file}"
			if ! terrs=$( (config_set DEST_TRANSPORT "${OPT_TRANSPORT}" "${tstage}" \
				&& config_load "${tstage}" && config_validate) 2>&1 ); then
				rm -f -- "${tstage}"
				[[ -n ${terrs} ]] && printf '%s\n' "${terrs}" >&2
				die "${EX_CONFIG}" "transport refusé : ${OPT_TRANSPORT} (configuration inchangée)"
			fi
			cp -- "${tstage}" "${conf_file}"
			rm -f -- "${tstage}"
			config_load "${conf_file}"
			log_info "transport configuré : ${CFG[DEST_TRANSPORT]}"
		else
			CFG[DEST_TRANSPORT]=${OPT_TRANSPORT}
		fi
	fi

	DEST_RAW=${CFG[DESTINATION]}
	# ssh sans DESTINATION : la destination est la racine du serveur, et il n'y a
	# aucune vue locale à créer ni à interroger.
	DEST_NO_LOCAL=0
	if [[ -z ${DEST_RAW} ]] && dest_is_remote; then
		DEST_RAW=$(dest_remote_root)
		DEST_NO_LOCAL=1
	fi
	DEST_RAW=${DEST_RAW%/}
	DEST_META=${DEST_RAW}/.backupsystem
	HOST_RAW=$(uname -n)
	HOST_SAFE=$(sanitize_host "${HOST_RAW}")
	DEST_REPO=${DEST_RAW}/${HOST_SAFE}
	SNAP_ROOT=${DEST_REPO}/snapshots
	LOG_DIR=${DEST_META}/logs

	# En ssh, le chemin local n'est qu'une étiquette : le dépôt appartient au
	# serveur. On ne le crée pas et on ne teste pas son écriture — c'est
	# exactement ce qui permet à DESTINATION de désigner un chemin absent.
	if [[ -z ${CFG[DESTINATION]:-} ]] || ! dest_is_remote; then
		if [[ ! -d ${DEST_RAW} ]]; then
			if [[ -n ${OPT_DESTINATION:-} || ${OPT_FORCE:-0} -ne 0 ]]; then
				_init_do "création de ${DEST_RAW}" mkdir -p -- "${DEST_RAW}"
			else
				die "${EX_PREFLIGHT}" "destination absente : ${DEST_RAW}. Monter le volume, ou relancer avec --destination pour la créer."
			fi
		fi
		if [[ -d ${DEST_RAW} && ! -w ${DEST_RAW} ]]; then
			die "${EX_PREFLIGHT}" "destination non inscriptible : ${DEST_RAW}"
		fi
	fi

	# --- empreinte du système de fichiers ---------------------------------
	local fs_mount="" fs_uuid="" fs_device=""
	# en ssh l'empreinte vient du serveur (dest_fs_read interroge findmnt à
	# distance) : le chemin local n'a pas besoin d'exister.
	if [[ -d ${DEST_RAW} ]] || dest_is_remote; then
		dest_fs_read "${DEST_RAW}" || die "${EX_PREFLIGHT}" "impossible de déterminer le système de fichiers de ${DEST_RAW}."
		fs_mount=${DEST_FS_MOUNT}
		fs_uuid=${DEST_FS_UUID}
		fs_device=${DEST_FS_DEVICE}
	fi
	# Le transport déclaré décide de ce qu'on exige ici. « mountpoint » promet un
	# volume monté : on le vérifie AVANT d'écrire l'identité, sinon un NAS absent
	# donnerait un dépôt « initialisé » sur le disque système.
	local kind="mounted"
	case ${CFG[DEST_TRANSPORT]:-mountpoint} in
	local)
		kind="local"
		if [[ ${fs_mount} == "/" ]]; then
			log_warn "destination sur le système de fichiers racine (${DEST_RAW} → /) : une panne du disque système emporte la sauvegarde avec lui"
		fi
		;;
	mountpoint)
		dest_expect_mounted "${DEST_RAW}"
		;;
	esac

	if dest_is_initialized && ((${OPT_REINIT:-0} == 0)); then
		# l'identité existante doit correspondre, sinon --reinit est requis
		dest_verify_identity
		log_info "destination déjà initialisée : identité et système de fichiers conservés"
	else
		local force=0
		if dest_is_initialized; then
			force=1
		fi
		if ((dry != 0)); then
			ui_dry "écriture de l'identité (${kind}, uuid ${fs_uuid:-aucun}, ${fs_device:-?} sur ${fs_mount:-?})"
		else
			dest_write_identity "${DEST_META}" "${kind}" "${force}"
		fi
	fi

	if ((dry == 0)); then
		if dest_is_remote; then
			# les dossiers du dépôt se créent SUR le serveur, par le transport
			local d
			for d in "${DEST_META}" "${LOG_DIR}" "${SNAP_ROOT}"; do
				repo_mkdir "${d}" 700 ||
					die "${EX_BACKUP}" "dossier du dépôt impossible : $(dest_path "${d}")"
			done
		else
			mkdir -p -- "${LOG_DIR}" "${SNAP_ROOT}"
			chmod 700 -- "${DEST_META}" "${LOG_DIR}" "${DEST_REPO}" "${SNAP_ROOT}" 2>/dev/null || true
			log_share "${LOG_DIR}"
		fi
	fi

	# --- récapitulatif -------------------------------------------------
	if ((dry != 0)); then
		log_ok "simulation terminée : aucun fichier écrit"
		return "${EX_OK}"
	fi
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
