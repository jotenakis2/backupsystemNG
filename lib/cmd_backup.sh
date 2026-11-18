# shellcheck enable=all
# shellcheck shell=bash
#
# backup : crée un snapshot. Chaque partie est indépendante et reprend les
# fichiers inchangés du snapshot précédent via --link-dest (déduplication).

RSYNC_LOG=""
PROGRESS_FILE=""
EXCL_READ=0
BACKUP_WARNING_CODES=""
declare -a BACKUP_WARNING_MSGS=()

_backup_add_warning() {
	local code=$1 desc=$2 msg=$3
	BACKUP_WARNING_MSGS+=("${msg}")
	case ",${BACKUP_WARNING_CODES}," in
	*",${code},"*) ;;
	*)
		if [[ -z ${BACKUP_WARNING_CODES} ]]; then
			BACKUP_WARNING_CODES="${code}"
		else
			BACKUP_WARNING_CODES+=",${code}"
		fi
		;;
	esac
	log_warn "${desc} : ${msg}"
}

# rsync avec acceptation des codes 23 et 24 (avertissements non bloquants).
# $1 libellé court affiché pendant le transfert, $2 description journalisée.
_rsync_part() {
	local label=$1 desc=$2
	shift 2
	local rc=0
	# 23 : attributs refusés ou fichiers illisibles, 24 : fichiers modifiés en
	# cours de copie — rsync les considère comme un transfert partiel, pas comme
	# un échec : run_cmd doit le dire sur le même ton.
	RUN_CMD_EXPECTED_RC="23,24" ui_run_with_spinner "${label}" run_cmd "${RSYNC_LOG}" "${desc}" "$@" || rc=$?
	case ${rc} in
	0) return 0 ;;
	23)
		_backup_add_warning "23" "${desc}" "transfert partiel (code 23 : attributs étendus ou ACL refusés, ou fichiers illisibles), snapshot cohérent au mieux."
		return 0
		;;
	24)
		_backup_add_warning "24" "${desc}" "transfert partiel (code 24 : fichiers modifiés pendant la copie), snapshot cohérent au mieux."
		return 0
		;;
	*)
		return "${rc}"
		;;
	esac
}

# Relevé de ce qui a été écarté. rsync, avec --debug=FILTER1, écrit une ligne
# par entrée HIDDEN — et une seule par répertoire : un dossier exclu n'étant pas
# parcouru, on ne paie pas une ligne par fichier. Mesuré sur un /home complet :
# 137 lignes, ~5 s de balayage (celui du transfert, pas un surcoût).
_backup_exclusions_report() {
	local root=$1 label=$2 dir=$3
	local raw=${RSYNC_LOG}
	[[ -n ${raw} && -f ${raw} ]] || return 0
	# Le journal rsync est commun aux parties : ne lire que les lignes écrites
	# depuis le dernier relevé, sinon la partie spécifique réimprimerait les
	# exclusions de la partie complète.
	local total_lines
	total_lines=$(wc -l <"${raw}" 2>/dev/null) || return 0
	if ((total_lines <= EXCL_READ)); then
		return 0
	fi
	local -a hidden=()
	local line path
	while IFS= read -r line; do
		path=${line#*hiding directory }
		if [[ ${path} == "${line}" ]]; then
			path=${line#*hiding file }
		fi
		[[ ${path} == "${line}" ]] && continue
		path=${path%% because of pattern*}
		[[ -n ${path} ]] || continue
		in_array "${path}" "${hidden[@]}" || hidden+=("${path}")
	done < <(tail -n "+$((EXCL_READ + 1))" "${raw}" 2>/dev/null | grep -E '\[sender\] hiding (directory|file) ' || true)
	EXCL_READ=${total_lines}
	if ((${#hidden[@]} == 0)); then
		return 0
	fi
	local out=${dir}/logs/exclusions.txt
	log_share "$(dirname -- "${out}")"
	if [[ ! -f ${out} ]]; then
		{
			printf '# Entrées écartées par les filtres rsync.\n'
			printf '# Une ligne par entrée cachée (= un répertoire non parcouru, pas un fichier).\n'
		} >"${out}" 2>/dev/null || return 0
	fi
	local sizes
	sizes=$(cd "${root}" 2>/dev/null && du -sk -- "${hidden[@]}" 2>/dev/null | sort -rn) || sizes=""
	{
		printf '\n## %s — %s (%s entrée(s))\n' "${label}" "${root}" "${#hidden[@]}"
		if [[ -n ${sizes} ]]; then
			printf '%s\n' "${sizes}" | awk -F'	' '{ if ($1 >= 1024) printf "%10.1f MiB  %s\n", $1/1024, $2; else printf "%10d KiB  %s\n", $1, $2 }'
		else
			printf '%s\n' "${hidden[@]}"
		fi
	} >>"${out}" 2>/dev/null || true

	local total_kib
	total_kib=$(printf '%s\n' "${sizes}" | awk -F'	' '{s += $1} END {print s + 0}')
	log_info "exclusions ${label} : ${#hidden[@]} entrée(s), $(fmt_bytes "$((total_kib * 1024))") écartés (détail : logs/exclusions.txt)"
	return 0
}

backup_full() {
	local id=$1 prev=$2
	local dir
	dir=$(snap_dir "${id}")
	local src=${CFG[FULL_SOURCE]}
	local src_arg
	src_arg=$(src_trailing_slash "${src}")
	log_info "sauvegarde complète de ${src} (destination ${dir}/full)"

	local -a args=(--delete --numeric-ids --stats)
	local -a extra=()
	read -r -a extra <<<"${CFG[RSYNC_ARGS_FULL]}"
	args+=("${extra[@]}")
	args+=("--exclude-from=${CFG[EXCLUDE_FULL]}")
	if is_true "${CFG[LOG_EXCLUSIONS]:-true}"; then
		# une ligne par entrée cachée, donc par répertoire élagué — pas par fichier
		args+=(--debug=FILTER1)
	fi
	if ((${OPT_PROGRESS:-0} != 0)); then
		args+=(--info=progress2)
	fi
	# la destination ne doit jamais être incluse dans son propre snapshot
	args+=("--exclude=${DEST_RAW}")
	if [[ -n ${prev} ]]; then
		args+=("--link-dest=$(snap_dir "${prev}")/full")
	fi
	if ((${OPT_DRY_RUN:-0} == 0)); then
		mkdir -p -- "${dir}/full"
	fi
	_rsync_part "sauvegarde complète : ${src}" "rsync ${src} → ${dir}/full" nice -n "${CFG[NICENESS]}" rsync "${args[@]}" "${src_arg}" "${dir}/full/"
	if ((dry == 0)); then
		_backup_exclusions_report "${src}" "partie complète" "${dir}"
	fi
}

# Répertoires de compilation marqués par leur propre outil (CACHEDIR.TAG, écrit
# par cargo dans target/). Les exclure est sûr : ils ne contiennent que du
# dérivé. Une liste statique ne peut pas le dire — un motif "target/" exclurait
# aussi un dossier nommé target qui contiendrait de vraies données. D'où ce
# balayage borné, qui n'exclut que les répertoires réellement marqués et affiche
# une option rsync par trouvaille (chemin ancré à la racine du transfert).
_marked_build_excludes() {
	local src=$1 depth=${2:-6}
	local d rel
	while IFS= read -r -d '' d; do
		[[ -f ${d}/CACHEDIR.TAG ]] || continue
		rel=${d#"${src}"}
		printf -- '--exclude=/%s/\n' "${rel#/}"
	done < <(find "${src}" -maxdepth "${depth}" -type d -name target -print0 2>/dev/null)
}

backup_specific() {
	local id=$1 prev=$2
	local dir
	dir=$(snap_dir "${id}")
	local -a srcs=()
	mapfile -t srcs < <(config_sources)

	local src rel dest
	for src in "${srcs[@]}"; do
		if [[ ${src} == "/" ]]; then
			die "${EX_USAGE}" "la source / relève de la partie 'full', pas de 'specific'."
		fi
		rel=$(source_rel "${src}")
		dest=${dir}/${rel}
		log_info "sauvegarde spécifique de ${src} (destination ${dest})"

		local -a args=(--delete --numeric-ids --stats)
		local -a extra=()
		read -r -a extra <<<"${CFG[RSYNC_ARGS_SPECIFIC]}"
		args+=("${extra[@]}")
		if ((${OPT_PROGRESS:-0} != 0)); then
			args+=(--info=progress2)
		fi
		if [[ -f ${CFG[EXCLUDE_HOME]} ]]; then
			args+=("--exclude-from=${CFG[EXCLUDE_HOME]}")
		else
			log_warn "liste d'exclusion absente : ${CFG[EXCLUDE_HOME]}"
		fi
		if is_true "${CFG[LOG_EXCLUSIONS]:-true}"; then
			args+=(--debug=FILTER1)
		fi
		local -a marked=()
		if is_true "${CFG[EXCLUDE_BUILD_DIRS]:-true}"; then
			mapfile -t marked < <(_marked_build_excludes "${src}")
		fi
		if ((${#marked[@]} > 0)); then
			args+=("${marked[@]}")
			log_info "artefacts de compilation exclus (CACHEDIR.TAG) : ${#marked[@]} répertoire(s)"
		fi
		if [[ -n ${prev} ]]; then
			args+=("--link-dest=$(snap_dir "${prev}")/${rel}")
		fi
		if ((${OPT_DRY_RUN:-0} == 0)); then
			mkdir -p -- "${dest}"
		fi
		_rsync_part "sauvegarde spécifique : ${src}" "rsync ${src} → ${dest}" nice -n "${CFG[NICENESS]}" rsync "${args[@]}" "$(src_trailing_slash "${src}")" "${dest}/"
		if ((dry == 0)); then
			_backup_exclusions_report "${src}" "partie spécifique" "${dir}"
		fi
	done
}

_meta_write() {
	local out=$1
	shift
	"$@" >"${out}" 2>/dev/null
}

backup_meta() {
	local id=$1
	local dir meta
	dir=$(snap_dir "${id}")
	meta=${dir}/meta
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "collecte des métadonnées système dans ${meta}"
		return 0
	fi
	mkdir -p -- "${meta}"

	log_info "sauvegarde additionnelle (métadonnées système)"

	# fichiers système utiles
	if [[ -f /etc/os-release ]]; then
		cp -a -- /etc/os-release "${meta}/os-release.txt" 2>/dev/null || true
	fi
	if [[ -f /etc/fstab ]]; then
		cp -a -- /etc/fstab "${meta}/fstab.txt" 2>/dev/null || true
	fi
	if have_cmd lsblk; then
		_meta_write "${meta}/disks.txt" lsblk -f || log_warn "lsblk indisponible, liste des disques ignorée"
	fi
	if have_cmd ps; then
		ps -eo pid,ppid,user,rss,pcpu,pmem,args --sort=-rss 2>/dev/null | cut -c1-200 >"${meta}/processes.list" || true
	fi
	ls -alh -- / >"${meta}/root-files.list" 2>/dev/null || true

	# crontabs
	mkdir -p -- "${meta}/cron"
	if have_cmd crontab; then
		crontab -l >"${meta}/cron/crontab-root.txt" 2>/dev/null || rm -f -- "${meta}/cron/crontab-root.txt"
	fi
	[[ -f /etc/crontab ]] && cp -a -- /etc/crontab "${meta}/cron/crontab-system.txt" 2>/dev/null || true
	if [[ -d /etc/cron.d ]]; then
		cp -a -- /etc/cron.d "${meta}/cron/cron.d" 2>/dev/null || true
	fi
	local user
	while IFS= read -r user; do
		[[ -n ${user} ]] || continue
		crontab -l -u "${user}" >"${meta}/cron/crontab-${user}.txt" 2>/dev/null || rm -f -- "${meta}/cron/crontab-${user}.txt"
	done < <(system_users)

	# paquets
	mkdir -p -- "${meta}/packages"
	local distro=""
	if [[ -f /etc/os-release ]]; then
		# shellcheck source=/dev/null
		distro=$(. /etc/os-release && printf '%s' "${ID:-}")
	fi
	case ${distro} in
	arch | archarm | arch32 | endeavouros | manjaro | garuda | biglinux | artix)
		if have_cmd pacman; then
			pacman -Qe >"${meta}/packages/pacman-explicit.list" 2>/dev/null || true
			pacman -Q >"${meta}/packages/pacman-all.list" 2>/dev/null || true
			pacman -Qm >"${meta}/packages/pacman-foreign.list" 2>/dev/null || true
		fi
		;;
	debian | ubuntu | linuxmint | mx | zorin | pop)
		if have_cmd dpkg; then
			dpkg-query -W -f='${Package}\t${Version}\n' >"${meta}/packages/dpkg.list" 2>/dev/null || true
		fi
		;;
	fedora | rhel | centos | rocky | almalinux)
		if have_cmd rpm; then
			rpm -qa | sort >"${meta}/packages/rpm.list" 2>/dev/null || true
		fi
		;;
	opensuse* | sles)
		if have_cmd rpm; then
			rpm -qa | sort >"${meta}/packages/rpm.list" 2>/dev/null || true
		fi
		;;
	*)
		log_warn "distribution non reconnue (${distro:-?}) : liste de paquets ignorée"
		;;
	esac
	if have_cmd flatpak; then
		flatpak list --columns=application,version,origin,size >"${meta}/packages/flatpak.list" 2>/dev/null || true
	fi

	# capacités de fichier (setcap) : NFS ne sait pas les stocker, l'archive les
	# garde, et cette liste est rejouée par `restore` (restore_capabilities),
	# qui préfixe les chemins par le dossier de restauration.
	# Récursion bornée aux emplacements de binaires : 'getcap -r /' parcourrait
	# tout le système (des millions de fichiers) à chaque sauvegarde.
	if have_cmd getcap; then
		local -a capdirs=()
		local capdir
		for capdir in /usr/bin /usr/sbin /usr/lib /usr/libexec /usr/local/bin /usr/local/sbin /bin /sbin /opt; do
			if [[ -d ${capdir} ]]; then
				capdirs+=("${capdir}")
			fi
		done
		if ((${#capdirs[@]} > 0)); then
			getcap -r "${capdirs[@]}" 2>/dev/null | sort -u >"${meta}/capabilities.txt" || true
		fi
		if [[ -s ${meta}/capabilities.txt ]]; then
			log_info "capacités de fichier relevées : $(wc -l <"${meta}/capabilities.txt") binaire(s)"
		else
			rm -f -- "${meta}/capabilities.txt"
		fi
	fi

	# services systemd
	if have_cmd systemctl; then
		mkdir -p -- "${meta}/systemd"
		systemctl list-unit-files --type=service --no-pager >"${meta}/systemd/services-system.txt" 2>/dev/null || true
		systemctl list-units --type=service --state=running --no-pager >"${meta}/systemd/running-system.txt" 2>/dev/null || true
	fi

	# empreinte du run
	{
		printf 'generated_utc=%s\n' "$(now_utc)"
		printf 'hostname=%s\n' "${HOST_RAW}"
		printf 'tool=%s\n' "${BSNG_APP}"
		printf 'version=%s\n' "${BSNG_VERSION}"
	} >"${meta}/run-info.txt"
}

# Calcule checksums.sha256 à la racine du snapshot (chemins relatifs, triés).
# Coût : lecture complète du snapshot. À la demande (CHECKSUMS ou --checksums).
backup_checksums() {
	local id=$1 dir tmp
	dir=$(snap_dir "${id}")
	tmp="${dir}/.checksums.$$.tmp"
	log_info "calcul des empreintes SHA-256 du snapshot (lecture complète)"
	if ! (
		cd "${dir}" &&
			find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*.tmp' -print0 |
			sort -z |
			xargs -0 -r sha256sum
	) >"${tmp}"; then
		rm -f -- "${tmp}"
		log_warn "échec du calcul des empreintes"
		return 1
	fi
	mv -f -- "${tmp}" "${dir}/checksums.sha256"
	local count
	count=$(wc -l <"${dir}/checksums.sha256" | tr -d ' ')
	log_info "empreintes calculées : ${count} fichier(s)"
	return 0
}

backup_cleanup_failed() {
	local id=$1
	local dir
	dir=$(snap_dir "${id}")
	if [[ -d ${dir} && ${dir} == "${SNAP_ROOT}/"* ]]; then
		rm -rf -- "${dir}"
		log_warn "snapshot incomplet supprimé : ${dir} (logs conservés dans ${LOG_DIR})"
	fi
	return 0
}

cmd_backup() {
	require_root
	need_cmd rsync
	need_cmd findmnt
	need_cmd flock

	ctx_load
	dest_verify_identity

	# Sans --only explicite, ce sont les interrupteurs de la configuration
	# qui décident des parties à produire.
	if [[ -z ${OPT_ONLY_RAW} ]]; then
		local -a conf_parts=()
		if is_true "${CFG[BACKUP_FULL]}"; then
			conf_parts+=(full)
		fi
		conf_parts+=(specific)
		if is_true "${CFG[BACKUP_METADATA]}"; then
			conf_parts+=(meta)
		fi
		OPT_PARTS=$(printf '%s\n' "${conf_parts[*]}")
	fi

	local -i dry=${OPT_DRY_RUN:-0}
	local started started_local
	started=$(now_utc)
	started_local=$(now_local)

	local id base
	base=$(snap_new_id "${OPT_TAG}")
	id=${base}
	# deux exécutions dans la même seconde (test, automatisation) ne doivent
	# pas se marcher dessus : suffixe incrémental tant que le dossier existe.
	local -i collision=0
	while [[ -e $(snap_dir "${id}") ]]; do
		collision=$((collision + 1))
		id="${base}-${collision}"
	done
	local dir
	dir=$(snap_dir "${id}")
	RSYNC_LOG=${LOG_DIR}/${id}.rsync.log

	# Progression live : fichier volatile LOCAL, jamais sur le dépôt (sur un
	# NAS, chaque ligne écrite pendant le transfert coûte une opération
	# réseau). Il est recopié dans le snapshot à la fin, pour le post-mortem.
	PROGRESS_FILE=""
	if ((dry == 0)); then
		local run_dir
		run_dir=$(bsng_run_dir) || run_dir=""
		if [[ -n ${run_dir} ]]; then
			PROGRESS_FILE=${run_dir}/${id}.progress
			: >"${PROGRESS_FILE}" 2>/dev/null || PROGRESS_FILE=""
			log_share "${run_dir}" "${PROGRESS_FILE}"
		fi
	fi
	if [[ -n ${PROGRESS_FILE} ]]; then
		log_info "progression en direct : tail -f ${PROGRESS_FILE}"
	fi

	if ((dry == 0)); then
		mkdir -p -- "${LOG_DIR}" "${SNAP_ROOT}"
		chmod 700 -- "${DEST_META}" "${LOG_DIR}" "${DEST_REPO}" "${SNAP_ROOT}" 2>/dev/null || true
		log_share "${LOG_DIR}"
		: >>"${RSYNC_LOG}" 2>/dev/null || true
		log_share "${RSYNC_LOG}"
		log_open "${LOG_DIR}/${id}.log"
	fi
	# heure locale pour l'humain ; le manifeste garde la valeur UTC
	log_info "${BSNG_APP} ${BSNG_VERSION} — démarrage ${started_local}"
	log_info "destination : ${DEST_RAW} / hôte : ${HOST_SAFE} / snapshot : ${id}"

	trap 'dest_unlock' EXIT
	trap 'exit 130' INT TERM
	dest_preflight

	if ((dry == 0)); then
		dest_lock
		snap_clean_incomplete
	fi

	if [[ -e ${dir} ]]; then
		die "${EX_BACKUP}" "le snapshot ${id} existe déjà."
	fi
	if ((dry == 0)); then
		mkdir -p -- "${dir}/logs"
	fi

	local prev
	prev=$(snap_previous "${id}") || prev=""
	if [[ -n ${prev} ]]; then
		log_info "référence --link-dest : ${prev}"
	else
		log_info "aucun snapshot antérieur : copie complète"
	fi

	BACKUP_WARNING_CODES=""
	BACKUP_WARNING_MSGS=()

	local rc=0
	local -a done_parts=()
	local -a parts=()
	read -r -a parts <<<"${OPT_PARTS}"
	local part

	for part in "${parts[@]}"; do
		case ${part} in
		full) backup_full "${id}" "${prev}" || rc=$? ;;
		specific) backup_specific "${id}" "${prev}" || rc=$? ;;
		meta) backup_meta "${id}" || rc=$? ;;
		esac
		if ((rc != 0)); then
			break
		fi
		done_parts+=("${part}")
	done

	if ((dry != 0)); then
		log_ok "simulation terminée : aucun fichier écrit (snapshot ${id})"
		return "${EX_OK}"
	fi

	# empreintes facultatives (opt-in : lit tout le snapshot)
	local checksums="no"
	if ((rc == 0)) && { ((${OPT_CHECKSUMS:-0} != 0)) || is_true "${CFG[CHECKSUMS]:-false}"; }; then
		checksums="yes"
		backup_checksums "${id}" || {
			rc=$?
			checksums="failed"
		}
	fi

	# logs du run copiés dans le snapshot (utile en cas de restauration)
	if [[ -d ${dir}/logs ]]; then
		cp -a -- "${LOG_DIR}/${id}.log" "${dir}/logs/backup.log" 2>/dev/null || true
		log_share "${dir}/logs/backup.log"
		if [[ -n ${RSYNC_LOG} && -f ${RSYNC_LOG} ]]; then
			cp -a -- "${RSYNC_LOG}" "${dir}/logs/rsync.log" 2>/dev/null || true
			log_share "${dir}/logs/rsync.log"
		fi
		if [[ -n ${PROGRESS_FILE} && -f ${PROGRESS_FILE} ]]; then
			cp -a -- "${PROGRESS_FILE}" "${dir}/logs/progress.txt" 2>/dev/null || true
			log_share "${dir}/logs/progress.txt"
		fi
	fi

	local -i duration=$((SECONDS))
	local parts_str
	parts_str=$(printf '%s,' "${done_parts[@]}")
	parts_str=${parts_str%,}

	local -i files=0
	if ((rc == 0)); then
		files=$(find "${dir}" -type f | wc -l | tr -d ' ')
	fi

	if ((rc != 0)); then
		local size=0
		size=$(snap_size_bytes "${id}") || size=0
		snap_write_manifest "${id}" "failed" "${parts_str}" "${started}" "${duration}" "${size}" "${files}" "${checksums}" "" "" || true
		backup_cleanup_failed "${id}"
		die "${EX_BACKUP}" "sauvegarde interrompue : ${LOG_DIR}/${id}.log"
	fi

	# Le dépôt ne peut pas stocker security.capability : rsync écrit une ligne
	# par fichier refusé, ce qui noie le journal. Une seule synthèse suffit, le
	# détail étant relevé dans meta/capabilities.txt et reposé à la restauration.
	if [[ -f ${RSYNC_LOG} ]]; then
		local -i ncap=0
		ncap=$(grep -c 'security\.capability' "${RSYNC_LOG}" 2>/dev/null || true)
		if ((ncap > 0)); then
			log_info "capacités de fichier refusées par le dépôt : ${ncap} fichier(s), reposées à la restauration"
		fi
	fi

	# Le dépôt peut disparaître en cours de route : un NAS Wi-Fi démonté laisse
	# rsync sortir en 23, ce qui passerait pour un succès avec avertissements
	# alors que le snapshot est creux. On vérifie avant de signer le manifeste.
	dest_assert_written "${dir}"

	local size
	size=$(snap_size_bytes "${id}") || size=0
	local status="success"
	local warnings_flag="" warning_codes=""
	if [[ -n ${BACKUP_WARNING_CODES} ]]; then
		status="success_warnings"
		warnings_flag="1"
		warning_codes=${BACKUP_WARNING_CODES}
	fi
	snap_write_manifest "${id}" "${status}" "${parts_str}" "${started}" "${duration}" "${size}" "${files}" "${checksums}" "${warnings_flag}" "${warning_codes}"
	snap_set_latest "${id}"

	log_ok "snapshot ${id} créé"
	ui_kv "durée" "${duration}s"
	ui_kv "fichiers" "${files}"
	ui_kv "taille apparente" "$(fmt_bytes "${size}")"
	if [[ ${status} == "success_warnings" ]]; then
		ui_kv "statut" "success_warnings"
		ui_kv "avertissements" "${warning_codes}"
		local wmsg
		for wmsg in "${BACKUP_WARNING_MSGS[@]}"; do
			ui_warn "${wmsg}"
		done
	fi
	if [[ ${checksums} == "yes" ]]; then
		ui_kv "empreintes" "SHA-256 enregistrées"
	fi
	ui_kv "log" "${LOG_DIR}/${id}.log"

	if [[ -n ${CFG[EMAIL]:-} ]]; then
		send_email "${id}" || log_warn "envoi du courriel échoué"
	fi

	return "${EX_OK}"
}

# Liste des utilisateurs avec un shell de connexion.
system_users() {
	local passwd=/etc/passwd
	local login shell
	while IFS=: read -r login _ _ _ _ _ shell; do
		case ${shell} in
		*/nologin | */false | /bin/sync | '') continue ;;
		esac
		printf '%s\n' "${login}"
	done <"${passwd}"
}

send_email() {
	local id=$1
	local mailcmd=${CFG[MAIL_COMMAND]:-mail}
	local email=${CFG[EMAIL]:-}
	local subject="[${HOST_RAW}] ${BSNG_APP} ${id}"
	local body="${LOG_DIR}/${id}.log"
	if ! have_cmd "${mailcmd}"; then
		log_warn "commande de courriel absente : ${mailcmd}"
		return 1
	fi
	if [[ ! -f ${body} ]]; then
		return 1
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "envoi du log à ${email}"
		return 0
	fi
	"${mailcmd}" -s "${subject}" "${email}" <"${body}"
}
