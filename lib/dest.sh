# shellcheck enable=all
# shellcheck shell=bash
#
# Destination : identité du dépôt, verrou, contrôles de montage / espace /
# recouvrement, puis préflight commun aux commandes de sauvegarde.

DEST_RAW=""
DEST_META=""
DEST_REPO=""
SNAP_ROOT=""
LOG_DIR=""
HOST_RAW=""
HOST_SAFE=""

# Charge la config et calcule tous les chemins dérivés.
ctx_load() {
	local file=${OPT_CONFIG:-${BSNG_CONFIG_FILE}}
	config_load "${file}"
	config_validate

	DEST_RAW=${CFG[DESTINATION]}
	DEST_RAW=${DEST_RAW%/}
	DEST_META=${DEST_RAW}/.backupsystem
	HOST_RAW=$(uname -n)
	HOST_SAFE=$(sanitize_host "${HOST_RAW}")
	DEST_REPO=${DEST_RAW}/${HOST_SAFE}
	SNAP_ROOT=${DEST_REPO}/snapshots
	LOG_DIR=${DEST_META}/logs

	if [[ -n ${CFG[UMASK]:-} ]]; then
		umask "${CFG[UMASK]}"
	fi
	return 0
}

dest_identity_file() {
	printf '%s/identity.json\n' "${DEST_META}"
}

# Vrai si la destination a été initialisée avec 'backupsystem init'.
dest_is_initialized() {
	[[ -f ${DEST_META}/identity.json ]]
}

dest_identity_value() {
	local key=$1 file
	file=$(dest_identity_file)
	[[ -f ${file} ]] || return 1
	local value
	value=$(sed -n "s/^[[:space:]]*\"${key}\":[[:space:]]*\"\{0,1\}\([^\",]*\)\"\{0,1\},\{0,1\}$/\1/p" "${file}" | head -n1)
	[[ -n ${value} ]] || return 1
	printf '%s\n' "${value}"
}

dest_verify_identity() {
	if ! dest_is_initialized; then
		die "${EX_PREFLIGHT}" "destination non initialisée : ${DEST_RAW}. Lancer 'backupsystem init --destination ${DEST_RAW}'."
	fi
	local schema uuid host
	schema=$(dest_identity_value schema) || schema=""
	uuid=$(dest_identity_value uuid) || uuid=""
	host=$(dest_identity_value hostname) || host=""
	if [[ ${schema} != "${BSNG_SCHEMA}" ]]; then
		die "${EX_PREFLIGHT}" "destination incompatible : schéma ${schema:-absent}, attendu ${BSNG_SCHEMA}."
	fi
	if [[ -z ${uuid} ]]; then
		die "${EX_PREFLIGHT}" "identité de destination illisible (${DEST_META}/identity.json)."
	fi
	if [[ -n ${host} && ${host} != "${HOST_RAW}" ]]; then
		log_warn "la destination a été initialisée par '${host}', hôte courant '${HOST_RAW}'."
	fi
	return 0
}

dest_init_identity() {
	local dir=$1
	local identity=${dir}/identity.json
	mkdir -p -- "${dir}"
	if [[ -f ${identity} ]]; then
		return 0
	fi
	local uuid created
	uuid=$(cat /proc/sys/kernel/random/uuid)
	created=$(now_utc)
	cat >"${identity}" <<EOF
{
  "schema": ${BSNG_SCHEMA},
  "uuid": "${uuid}",
  "hostname": "${HOST_RAW}",
  "created_utc": "${created}",
  "tool": "${BSNG_APP}",
  "version": "${BSNG_VERSION}"
}
EOF
	chmod 600 -- "${identity}"
	log_info "identité créée : ${identity} (uuid ${uuid})"
}

# Verrou exclusif non bloquant sur le dépôt. Échoue proprement si occupé.
dest_lock() {
	local lockfile=${DEST_META}/lock
	mkdir -p -- "${DEST_META}"
	exec 9>"${lockfile}"
	if ! flock -n 9; then
		local holder
		holder=$(cat "${lockfile}" 2>/dev/null) || holder="?"
		die "${EX_LOCKED}" "une autre exécution est en cours (verrou ${lockfile}, ${holder})."
	fi
	printf 'pid=%s host=%s started=%s\n' "$$" "${HOST_RAW}" "$(now_utc)" >"${lockfile}"
}

dest_unlock() {
	if [[ -n ${DEST_META} && -f ${DEST_META}/lock ]]; then
		: >"${DEST_META}/lock" 2>/dev/null || true
	fi
	exec 9>&- 2>/dev/null || true
}

dest_mount_target() {
	local path=$1 target
	target=$(findmnt -n -o TARGET -T "${path}" 2>/dev/null) || return 1
	[[ -n ${target} ]] || return 1
	printf '%s\n' "${target}"
}

# La destination doit être sur un système de fichiers distinct de /.
dest_require_mountpoint() {
	local target
	target=$(dest_mount_target "${DEST_RAW}") || {
		die "${EX_PREFLIGHT}" "impossible de déterminer le point de montage de ${DEST_RAW}."
	}
	if [[ ${target} == "/" ]]; then
		die "${EX_PREFLIGHT}" "${DEST_RAW} n'est pas sur un système de fichiers monté (cible ${target}) : montage absent ? Utiliser REQUIRE_MOUNTPOINT=\"false\" pour une sauvegarde locale assumée."
	fi
	log_debug "point de montage de la destination : ${target}"
	return 0
}

dest_free_bytes() {
	local path=$1 bytes
	bytes=$(df -P -B1 -- "${path}" 2>/dev/null | awk 'NR==2 { print $4 }') || return 1
	[[ ${bytes} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${bytes}"
}

dest_check_space() {
	local min_spec=${CFG[MIN_FREE]:-auto}
	local -i required=0
	if [[ ${min_spec} == "auto" ]]; then
		required=$((10 * 1024 * 1024 * 1024))
	else
		required=$(parse_bytes "${min_spec}") || die "${EX_CONFIG}" "MIN_FREE invalide : ${min_spec}"
	fi
	local free
	free=$(dest_free_bytes "${DEST_RAW}") || die "${EX_PREFLIGHT}" "impossible de lire l'espace libre de ${DEST_RAW}."
	if ((free < required)); then
		die "${EX_PREFLIGHT}" "espace libre insuffisant sur ${DEST_RAW} : $(fmt_bytes "${free}") < $(fmt_bytes "${required}") requis."
	fi
	log_debug "espace libre : $(fmt_bytes "${free}") (minimum $(fmt_bytes "${required}"))"
	return 0
}

# Avertit (sans bloquer) si la destination partage le disque de la source.
dest_warn_same_device() {
	local src=$1 dest_dev src_dev
	dest_dev=$(stat -c '%d' -- "${DEST_RAW}" 2>/dev/null) || return 0
	src_dev=$(stat -c '%d' -- "${src}" 2>/dev/null) || return 0
	if [[ ${dest_dev} == "${src_dev}" ]]; then
		log_warn "destination et source '${src}' sont sur le même disque : c'est une copie, pas une sauvegarde."
	fi
	return 0
}

# Refuse les configurations qui se copieraient elles-mêmes.
dest_check_overlap() {
	local src=$1
	if [[ ${src} == "/" ]]; then
		return 0
	fi
	if [[ ${DEST_RAW} == "${src}" || ${DEST_RAW} == "${src}/"* ]]; then
		die "${EX_PREFLIGHT}" "la destination ${DEST_RAW} est à l'intérieur de la source ${src} : refus (récursion)."
	fi
	if [[ ${src} == "${DEST_RAW}/"* ]]; then
		die "${EX_PREFLIGHT}" "la source ${src} est à l'intérieur de la destination ${DEST_RAW} : refus."
	fi
	return 0
}

# Vérifie qu'une source existe et est un dossier.
source_validate() {
	local src=$1
	if [[ ! -d ${src} ]]; then
		die "${EX_PREFLIGHT}" "dossier source absent : ${src}. Rien n'a été supprimé ni déplacé."
	fi
	dest_check_overlap "${src}"
	return 0
}
# Préflight complet pour une sauvegarde.
dest_preflight() {
	local -a parts=()
	local part
	read -r -a parts <<<"${OPT_PARTS:-full specific meta}"

	dest_verify_identity

	if is_true "${CFG[REQUIRE_MOUNTPOINT]}"; then
		dest_require_mountpoint
	fi

	if [[ ! -w ${DEST_RAW} ]]; then
		die "${EX_PREFLIGHT}" "destination non inscriptible : ${DEST_RAW}"
	fi

	dest_check_space

	for part in "${parts[@]}"; do
		case ${part} in
		full)
			local full_src=${CFG[FULL_SOURCE]}
			source_validate "${full_src}"
			dest_warn_same_device "${full_src}"
			if [[ ! -f ${CFG[EXCLUDE_FULL]} ]]; then
				die "${EX_PREFLIGHT}" "liste d'exclusion absente : ${CFG[EXCLUDE_FULL]} (une sauvegarde complète sans exclusions est refusée)."
			fi
			;;
		specific)
			local -a srcs=()
			mapfile -t srcs < <(config_sources)
			local src
			for src in "${srcs[@]}"; do
				source_validate "${src}"
				dest_warn_same_device "${src}"
			done
			;;
		meta) ;;
		*) die "${EX_USAGE}" "partie inconnue : ${part}" ;;
		esac
	done
	return 0
}
