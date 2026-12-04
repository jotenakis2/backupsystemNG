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

# Crée le groupe nommé par LOG_GROUP s'il manque. Sans sudo : `init` exige déjà
# root, et c'est le seul endroit d'où le poser pour un transport local ou
# mountpoint — `server-setup` ne couvre que le ssh. Sans cette création, la
# configuration est refusée (3) et l'utilisateur se voit renvoyer à un
# `groupadd` manuel qu'aucune sortie ne lui donne.
# Création du groupe impossible. En root c'est fatal : le remède est actionnable
# (« sudo groupadd … »). Hors root il n'y a AUCUN remède — la suite de tests, un
# run non privilégié, la CI : on le dit en WARN et on continue, sinon `init`
# échoue sur une machine où tout le reste fonctionne. La validation applique la
# même règle (un groupe absent n'est refusé qu'en root), donc la configuration
# reste utilisable ; les journaux restent en root:root 0600 en attendant.
# Pose _INIT_GROUP_PENDING pour que la validation tolère ce seul motif.
_init_group_giveup() {
	local group=$1 message=$2
	if ((EUID == 0)); then
		die "${EX_CONFIG}" "${message}"
	fi
	log_warn_row "log group not created" "${group}: run 'sudo backupsystem init' as root to create it"
	_INIT_GROUP_PENDING=1
	return 1
}

# Pose _INIT_GROUP_PENDING=1 quand une SIMULATION ne peut pas le créer : la
# validation doit alors tolérer ce seul refus, sinon le plan meurt avant d'être
# affiché.
_init_ensure_log_group() {
	_INIT_GROUP_PENDING=0
	local group=${CFG[LOG_GROUP]:-}
	[[ -n ${group} ]] || return 0
	getent group "${group}" >/dev/null 2>&1 && return 0
	# Le nom finit dans une commande root : il est revalidé ici, la validation
	# de la configuration n'ayant pas encore eu lieu.
	if ! [[ ${group} =~ ^[a-z_][a-z0-9_-]{0,30}$ ]]; then
		die "${EX_CONFIG}" "LOG_GROUP is not a valid group name: ${group}"
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "creating group ${group}"
		_INIT_GROUP_PENDING=1
		return 0
	fi
	local hint="run 'sudo groupadd ${group}' and then 'backupsystem init' again"
	if ! command -v groupadd >/dev/null 2>&1; then
		_init_group_giveup "${group}" "no 'groupadd' to create the ${group} group: install it (Debian: passwd, Fedora: shadow-utils), or ${hint}" || return 0
	fi
	if ! groupadd "${group}" 2>/dev/null; then
		_init_group_giveup "${group}" "cannot create the ${group} group: ${hint}" || return 0
	fi
	if ! getent group "${group}" >/dev/null 2>&1; then
		_init_group_giveup "${group}" "the ${group} group is still unknown after 'groupadd': ${hint}" || return 0
	fi
	log_info "group created: ${group} (LOG_GROUP; add its readers with: usermod -aG ${group} <user>)"
	return 0
}

cmd_init() {
	require_admin_or_user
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

	# La configuration est lue AVANT le premier message : `UI_TAG_STYLE` y décide
	# du format des étiquettes, et sans cela les lignes « keeping existing »
	# sortaient au style par défaut pendant que le reste sortait au style
	# configuré — deux formats dans une même sortie. Lecture TOLÉRANTE : sur une
	# configuration absente (init la crée) ou cassée (init la répare), on
	# continue ; la validation stricte vient après le dépôt des fichiers.
	if [[ -f ${conf_file} && -r ${conf_file} ]]; then
		CONFIG_SOFT=1 config_load "${conf_file}" >/dev/null 2>&1 || true
	fi

	# Même encadrement que les autres commandes : deux horodatages, et la durée
	# se lit sans calcul. L'ancienne bannière « >>> initializing » disait la
	# même chose une ligne plus tôt, sans l'heure.
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"

	if [[ ! -d ${conf_dir} ]]; then
		if ((dry == 0)); then
			mkdir -p -- "${conf_dir}"
			chmod 750 -- "${conf_dir}"
		fi
		log_info "configuration directory to create: ${conf_dir}"
	fi

	# --- fichiers de configuration -------------------------------------
	local template_dir=${BSNG_SHARE_DIR:-}
	if [[ -z ${template_dir} || ! -d ${template_dir} ]]; then
		die "${EX_CONFIG}" "templates not found (share/backupsystemNG/templates)."
	fi

	# Migration : les anciennes listes (exclude-home.txt, exclude-full.txt,
	# exclude-specific.txt) sont reprises sous leur nouveau nom, contenu compris
	# — les motifs ajoutés à la main sont du travail de l'utilisateur, pas un
	# fichier par défaut à écraser.
	local _old _new _old_new
	for _old_new in "exclude-home.txt:exclude-data.txt" \
		"exclude-specific.txt:exclude-data.txt" \
		"exclude-full.txt:exclude-system.txt"; do
		_old=${_old_new%%:*}
		_new=${_old_new#*:}
		[[ -f ${conf_dir}/${_old} && ! -f ${conf_dir}/${_new} ]] || continue
		if ((dry != 0)); then
			ui_dry "migrating ${_old} to ${_new}"
		else
			cp -p -- "${conf_dir}/${_old}" "${conf_dir}/${_new}" 2>/dev/null &&
				log_info "exclusion list renamed: ${_new} (contents of ${_old} kept)"
		fi
	done
	unset _old _new

	local name src dst
	local -a files=(backupsystemNG.conf exclude-system.txt exclude-data.txt)
	if user_mode_on; then
		# Le mode compte n'a rien de système à écrire : une seule liste
		# d'exclusion, et un gabarit qui ne nomme que ce qu'il peut tenir.
		files=(backupsystemNG-user.conf exclude-data.txt)
	fi
	for name in "${files[@]}"; do
		src=${template_dir}/${name}
		dst=${conf_dir}/${name}
		# Le gabarit du compte s'installe sous le nom que le mode lit.
		if [[ ${name} == "backupsystemNG-user.conf" ]]; then
			dst=${conf_dir}/backupsystemNG.conf
		fi
		if [[ ${name} == "backupsystemNG.conf" || ${name} == "backupsystemNG-user.conf" ]] &&
			[[ -n ${OPT_CONFIG:-} ]]; then
			dst=${conf_file}
		fi
		if [[ ! -f ${src} ]]; then
			die "${EX_CONFIG}" "template missing: ${src}"
		fi
		if [[ -f ${dst} ]] && ((${OPT_FORCE:-0} == 0)); then
			# Deux colonnes : le chemin est une valeur, pas la fin d'une phrase.
			log_info_row "keeping existing" "${dst}"
			continue
		fi
		if ((dry != 0)); then
			ui_dry "creating ${dst}"
			continue
		fi
		install -m 644 -- "${src}" "${dst}"
		log_info "file created: ${dst}"
	done
	if ((dry == 0)); then
		chmod 600 -- "${conf_file}" 2>/dev/null || true
	fi

	if ((dry != 0)) && [[ ! -f ${conf_file} ]]; then
		ui_dry "reading ${conf_file} (absent in dry run)"
		log_ok "dry run finished: no file written"
		return "${EX_OK}"
	fi

	# --- destination ---------------------------------------------------
	config_load "${conf_file}"
	_init_ensure_log_group
	if ((${_INIT_GROUP_PENDING:-0} != 0)); then
		# Simulation : le groupe n'existe pas encore, donc le refus
		# « LOG_GROUP names an unknown group » est ATTENDU. On l'écarte pour
		# laisser voir le reste du plan, sans excuser aucune autre erreur.
		local verr
		verr=$(config_validate relaxed 2>&1) || true
		verr=$(printf '%s\n' "${verr}" |
			grep -vF "LOG_GROUP names an unknown group: ${CFG[LOG_GROUP]}" || true)
		if [[ -n ${verr} ]]; then
			printf '%s\n' "${verr}" >&2
			die "${EX_CONFIG}" "invalid configuration (dry run)."
		fi
	else
		config_validate
	fi

	# les listes d'exclusion doivent suivre le répertoire de configuration
	local exfile
	for exfile in EXCLUDE_SYSTEM EXCLUDE_DATA; do
		local current=${CFG[${exfile}]:-}
		local wanted
		case ${exfile} in
		EXCLUDE_SYSTEM) wanted=${conf_dir}/exclude-system.txt ;;
		EXCLUDE_DATA) wanted=${conf_dir}/exclude-data.txt ;;
		*) ;;
		esac
		if [[ ! -f ${current} && -f ${wanted} ]]; then
			_init_do "setting ${exfile} to ${wanted}" config_set "${exfile}" "${wanted}" "${conf_file}"
			log_info "${exfile} points to ${wanted}"
		fi
	done
	if ((dry == 0)); then
		config_load "${conf_file}"
	fi

	# Le type du système de fichiers de la destination, qu'elle vienne de
	# --destination ou de la configuration : les deux mènent au même dépôt.
	#
	# 1. Un système de fichiers virtuel (proc, sysfs, devtmpfs…) n'est pas un
	#    disque : y écrire des sauvegardes n'a aucun sens et pollue l'arbre
	#    système. Constaté en VM : `init --destination /dev` était accepté et
	#    réécrivait la configuration vers un dossier inutilisable.
	# 2. Un partage CIFS/SMB ne peut stocker ni propriétaires, ni modes, ni ACL :
	#    mieux vaut le dire une fois ici que laisser un dépôt se remplir de faux
	#    droits (voir dest_fs_refuses_repository).
	local _dest_eff=${OPT_DESTINATION:-${CFG[DESTINATION]:-}}
	if [[ -n ${_dest_eff} && -d ${_dest_eff} ]]; then
		local fs_type=''
		fs_type=$(findmnt -n -o FSTYPE -T "${_dest_eff}" 2>/dev/null) || fs_type=''
		fs_type=$(_last_line "${fs_type}")
		# « autofs » n'est pas un système de fichiers de dépôt, c'est une porte :
		# tant que rien n'a été touché, findmnt ne décrit que l'automontage
		# (source systemd-1), même quand l'export derrière est un NFS parfait.
		# On réveille une fois, puis on relit. Si c'est encore autofs, le montage
		# ne se fait pas — et c'est cela qu'il faut dire.
		if [[ ${fs_type} == autofs ]]; then
			dest_wake_automount "${_dest_eff}"
			fs_type=$(findmnt -n -o FSTYPE -T "${_dest_eff}" 2>/dev/null) || fs_type=''
			fs_type=$(_last_line "${fs_type}")
			if [[ ${fs_type} == autofs ]]; then
				die "${EX_CONFIG}" "destination refused: ${_dest_eff} is an automount that did not resolve (autofs still reported after an access): check the automount unit and that the export answers, then run again."
			fi
		fi
		case ${fs_type} in
			proc | sysfs | devtmpfs | devpts | cgroup | cgroup2 | tracefs | debugfs | securityfs | pstore | bpf | configfs | fusectl)
				die "${EX_CONFIG}" "destination refused: ${_dest_eff} is on a virtual filesystem (${fs_type})"
				;;
				*) ;;
		esac
		# Un partage CIFS/SMB ne peut pas porter un dépôt : on refuse À LA
		# CONFIGURATION, pas seulement au premier run. Écrire une configuration
		# qui ne pourra jamais servir est pire qu'un refus — l'utilisateur
		# croirait son dépôt en place. Mesuré : le client relit 0670 là où le
		# serveur stocke 0766, donc une restauration rendrait des clés privées
		# lisibles par tous, et aucune sonde locale ne voit l'écart.
		if dest_fs_refuses_repository "${fs_type}"; then
			die "${EX_CONFIG}" "destination refused: ${_dest_eff} is on ${fs_type}, which cannot host a repository — it stores no owners and the server rewrites the modes (measured: 0670 read back by the client, 0766 stored). A restored key would be world-readable, and no check on this machine can tell. Use --transport ssh (rsync then runs on the server), a NFS mount, or 'archive --output' on the share."
		fi
		# FAT, exFAT, NTFS : accepté seulement si la mesure passe, et re-mesuré à
		# chaque run (le montage peut changer d'options). À l'init, on ne peut pas
		# garantir le résultat : on le dit.
		if dest_fs_needs_probe "${fs_type}"; then
			log_warn_row "filesystem" "${_dest_eff} is on ${fs_type}: owners and modes are kept only if the mount really applies them (ntfs-3g with 'permissions'). Each run measures it and refuses otherwise; extended attributes and ACLs are never stored."
		fi
	fi

	if [[ -n ${OPT_DESTINATION:-} ]]; then
		if ((dry == 0)) && [[ -n ${preexisting_dest} ]] &&
			[[ ${preexisting_dest%/} != "${OPT_DESTINATION%/}" ]]; then
			ui_confirm "Replace destination ${preexisting_dest} with ${OPT_DESTINATION}?" no ||
				die "${EX_CANCELLED}" "destination unchanged: ${preexisting_dest}"
		fi
	fi

	# Les clés que `init` pose, une par une, chacune validée sur une copie de
	# travail puis publiée : un refus ne doit pas laisser la configuration dans
	# un état invalide (constaté en VM : `init --destination /` sortait en
	# erreur mais avait déjà écrit DESTINATION="/", et tous les appels suivants
	# échouaient). L'ORDRE compte : DESTINATION, puis SSH_HOST et SSH_PATH,
	# puis DEST_TRANSPORT — la validation refuse le transport ssh sans les deux
	# clés qu'il désigne, et `init --transport ssh --ssh-host … --ssh-path …`
	# doit donc pouvoir se faire d'une seule commande.
	local key value
	for key in DESTINATION SSH_HOST SSH_PATH DEST_TRANSPORT; do
		case ${key} in
		DESTINATION) value=${OPT_DESTINATION:-} ;;
		SSH_HOST) value=${OPT_SSH_HOST:-} ;;
		SSH_PATH) value=${OPT_SSH_PATH:-} ;;
		DEST_TRANSPORT) value=${OPT_TRANSPORT:-} ;;
		*) ;; # la liste ci-dessus est fermée : aucun autre cas n'arrive ici
		esac
		[[ -n ${value} ]] || continue
		if ((dry != 0)); then
			CFG[key]=${value}
			continue
		fi
		local stage=${conf_file}.stage.$$
		local errs=''
		if ! cp -- "${conf_file}" "${stage}" 2>/dev/null; then
			die "${EX_CONFIG}" "cannot prepare a working copy: ${conf_file}"
		fi
		if ! errs=$( (config_set "${key}" "${value}" "${stage}" &&
			config_load "${stage}" && config_validate) 2>&1 ); then
			rm -f -- "${stage}"
			[[ -n ${errs} ]] && printf '%s\n' "${errs}" >&2
			die "${EX_CONFIG}" "${key} refused: ${value} (configuration unchanged)"
		fi
		cp -- "${stage}" "${conf_file}"
		rm -f -- "${stage}"
		config_load "${conf_file}"
		case ${key} in
		DESTINATION) log_info "destination configured: ${value}" ;;
		SSH_HOST) log_info "ssh host configured: ${value}" ;;
		SSH_PATH) log_info "ssh path configured: ${value}" ;;
		DEST_TRANSPORT) log_info "transport configured: ${value}" ;;
		*) ;; # idem : la boucle ne produit que ces quatre clés
		esac
	done

	# En --user, DATA_ROOT est le home du compte par construction : le gabarit
	# du compte le laisse vide, et on l'écrit APRÈS la destination — sinon la
	# validation refuse une configuration dont DESTINATION est encore vide.
	if user_mode_on && ((dry == 0)) &&
		[[ -z ${CFG[DATA_ROOT]:-} || ${CFG[DATA_ROOT]} == "/home" ]]; then
		config_set DATA_ROOT "$(user_home)" "${conf_file}"
		config_load "${conf_file}"
		log_info "DATA_ROOT set to $(user_home) (--user)"
	fi

	# En ssh, DESTINATION est ignoré : la destination est la racine du serveur
	# (SSH_PATH), et il n'y a aucune vue locale à créer ni à interroger.
	DEST_NO_LOCAL=0
	if dest_is_remote; then
		DEST_RAW=$(dest_remote_root)
		DEST_NO_LOCAL=1
	else
		DEST_RAW=${CFG[DESTINATION]}
	fi
	DEST_RAW=${DEST_RAW%/}
	DEST_META=${DEST_RAW}/.backupsystem
	HOST_RAW=$(uname -n)
	HOST_SAFE=$(sanitize_host "${CFG[HOST_LABEL]:-${HOST_RAW}}")
	DEST_REPO=${DEST_RAW}/${HOST_SAFE}
	SNAP_ROOT=${DEST_REPO}/snapshots
	LOG_DIR=${DEST_META}/logs

	# En ssh, le chemin local n'est qu'une étiquette : le dépôt appartient au
	# serveur. On ne le crée pas et on ne teste pas son écriture — c'est
	# exactement ce qui permet à DESTINATION de désigner un chemin absent.
	# Deux cas seulement :
	#  - destination qui n'existe QUE sur le serveur (ssh, DESTINATION vide) :
	#    on n'exige RIEN localement et on ne crée rien ici — le dépôt appartient
	#    au serveur, et le premier backup crée l'arborescence côté serveur. La
	#    condition précédente était inversée : elle réclamait le chemin LOCAL
	#    dans le seul cas où il n'existe pas, et refusait « init --reinit » sur
	#    un dépôt distant parfaitement valide ;
	#  - destination locale : montage, disque, répertoire.
	# En ssh, on ne touche JAMAIS le chemin local — même quand --destination en
	# désigne un : le dépôt appartient au serveur, et un montage éventuel est
	# l'affaire de l'utilisateur, pas de l'initialisation. C'est ce qui permet à
	# DESTINATION de nommer un chemin absent de cette machine.
	if dest_is_remote; then
		log_info "no local view of the destination needed in ssh: the repository is $(dest_path "${DEST_RAW}") on the server"
	else
		if [[ ! -d ${DEST_RAW} ]]; then
			if [[ -n ${OPT_DESTINATION:-} || ${OPT_FORCE:-0} -ne 0 ]]; then
				_init_do "creating ${DEST_RAW}" mkdir -p -- "${DEST_RAW}"
			else
				die "${EX_PREFLIGHT}" "destination missing: ${DEST_RAW}. Mount the volume, or run again with --destination to create it."
			fi
		fi
		if [[ -d ${DEST_RAW} && ! -w ${DEST_RAW} ]]; then
			die "${EX_PREFLIGHT}" "destination not writable: ${DEST_RAW}"
		fi
	fi

	# --- empreinte du système de fichiers ---------------------------------
	local fs_mount="" fs_uuid="" fs_device=""
	# en ssh l'empreinte vient du serveur (dest_fs_read interroge findmnt à
	# distance) : le chemin local n'a pas besoin d'exister.
	if [[ -d ${DEST_RAW} ]] || dest_is_remote; then
		dest_fs_read "${DEST_RAW}" || die "${EX_PREFLIGHT}" "cannot determine the filesystem of ${DEST_RAW}."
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
			log_warn_row "destination" "destination on the root filesystem (${DEST_RAW} → /): a system disk failure takes the backup with it"
		fi
		;;
	mountpoint)
		dest_expect_mounted "${DEST_RAW}"
		;;
		*) ;;
	esac

	if dest_is_initialized && ((${OPT_REINIT:-0} == 0)); then
		# l'identité existante doit correspondre, sinon --reinit est requis
		dest_verify_identity
		log_info "destination already initialized: identity and filesystem kept"
	else
		local force=0
		if dest_is_initialized; then
			force=1
		fi
		if ((dry != 0)); then
			ui_dry "writing the identity (${kind}, uuid ${fs_uuid:-none}, ${fs_device:-?} on ${fs_mount:-?})"
		else
			dest_write_identity "${DEST_META}" "${kind}" "${force}"
			# L'identité décrit le DÉPÔT ; la vue décrit ce que CETTE machine voit du
			# système de fichiers qui le porte. Un dépôt partagé entre un accès ssh et un
			# accès NFS a deux vues, légitimes, du même disque.
			if ! dest_write_view "${kind}"; then
				log_warn_row "filesystem view" "not recorded for '${HOST_SAFE}': it will be on the first run that can write"
			fi
			if user_mode_on && [[ -n ${CFG[DATA_ROOT]:-} ]] &&
				user_path_within_home "${CFG[DESTINATION]:-}" "${CFG[DATA_ROOT]}"; then
				# Un dépôt posé dans l'arbre sauvegardé est écarté du transfert
				# par un motif forcé (dest_self_exclusion) : ça marche, mais un
				# dépôt sur le disque qu'il sauvegarde reste une copie. Le dire
				# ici, quand déplacer le répertoire est encore indolore.
				log_warn_row "destination inside the saved home" "excluded from the transfer; a repository on the disk it backs up is a copy, not a backup"
			fi
		fi
	fi

	if ((dry == 0)); then
		if dest_is_remote; then
			# les dossiers du dépôt se créent SUR le serveur, par le transport.
			# DEST_REPO y figure : sans lui, le groupe ne traverse pas jusqu'aux
			# journaux des snapshots, et un journal en 640 reste illisible.
			local d
			for d in "${DEST_META}" "${DEST_REPO}" "${LOG_DIR}" "${SNAP_ROOT}"; do
				repo_mkdir "${d}" 700 ||
					die "${EX_BACKUP}" "cannot create repository directory: $(dest_path "${d}")"
			done
		else
			mkdir -p -- "${LOG_DIR}" "${SNAP_ROOT}"
			chmod 700 -- "${DEST_META}" "${LOG_DIR}" "${DEST_REPO}" "${SNAP_ROOT}" 2>/dev/null || true
			log_share "${LOG_DIR}"
		fi
	fi

	# --- récapitulatif -------------------------------------------------
	if ((dry != 0)); then
		log_ok "dry run finished: no file written"
		return "${EX_OK}"
	fi
	ui_ok "initialization complete"
	ui_kv "configuration" "${conf_file}"
	ui_kv "destination" "${DEST_RAW}"
	ui_kv "host" "${HOST_SAFE}"
	ui_kv "snapshots" "${SNAP_ROOT}"
	ui_say ""
	# Les commandes proposées doivent lire la configuration qu'on vient de
	# créer : sans `--config`, elles prendraient celle par défaut et écriraient
	# ailleurs — le piège s'est refermé sur l'auteur de ces lignes.
	local cfgopt=""
	# `--config` donné ⇒ on le répète, même s'il désigne le chemin par défaut :
	# au pire une redondance, jamais une commande qui lit un autre fichier.
	if [[ -n ${OPT_CONFIG:-} ]]; then
		cfgopt=" --config $(printf '%q' "${OPT_CONFIG}")"
	fi
	ui_say "Next steps:"
	ui_say "  1. adjust ${conf_file} (sources, exclusions, retention)"
	ui_say "  2. backupsystem${cfgopt} doctor"
	ui_say "  3. backupsystem${cfgopt} backup --dry-run"
	ui_say "  4. backupsystem${cfgopt} backup"
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return "${EX_OK}"
}
