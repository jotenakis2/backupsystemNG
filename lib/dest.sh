# shellcheck enable=all
# shellcheck shell=bash
#
# Destination : identité du dépôt, empreinte du système de fichiers, verrou,
# contrôles d'espace / recouvrement, puis préflight commun aux sauvegardes.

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
	# valeur = tout ce qui suit le premier ':' (les valeurs peuvent contenir
	# elles-mêmes des ':', ex. device NFS "serveur:/export"), puis on retire
	# la virgule finale et les guillemets englobants.
	value=$(awk -v k="\"${key}\"" '
		index($0, k) {
			line = $0
			sub(/^[^:]*:[[:space:]]*/, "", line)
			sub(/,[[:space:]]*$/, "", line)
			gsub(/^"|"$/, "", line)
			print line
			exit
		}' "${file}")
	if [[ -z ${value} && ${key} != "fs_uuid" && ${key} != "device" ]]; then
		return 1
	fi
	printf '%s\n' "${value}"
}

# Lit l'empreinte du système de fichiers qui porte un chemin.
# Résultat dans DEST_FS_MOUNT / DEST_FS_UUID / DEST_FS_DEVICE.
DEST_FS_MOUNT=""
DEST_FS_UUID=""
DEST_FS_DEVICE=""
dest_fs_read() {
	local path=$1
	DEST_FS_MOUNT=""
	DEST_FS_UUID=""
	DEST_FS_DEVICE=""
	[[ -e ${path} ]] || return 1
	DEST_FS_MOUNT=$(findmnt -n -o TARGET -T "${path}" 2>/dev/null) || return 1
	DEST_FS_UUID=$(findmnt -n -o UUID -T "${path}" 2>/dev/null) || DEST_FS_UUID=""
	DEST_FS_DEVICE=$(findmnt -n -o SOURCE -T "${path}" 2>/dev/null) || DEST_FS_DEVICE=""
	[[ -n ${DEST_FS_MOUNT} ]] || return 1
	return 0
}

# Vrai si la destination est posée sur le système de fichiers racine.
dest_is_on_root_fs() {
	dest_fs_read "${DEST_RAW}" || return 1
	[[ ${DEST_FS_MOUNT} == "/" ]]
}

# Empreinte enregistrée dans identity.json.
# Résultat dans ID_FS_UUID / ID_FS_MOUNT / ID_FS_DEVICE / ID_KIND.
ID_FS_UUID=""
ID_FS_MOUNT=""
ID_FS_DEVICE=""
ID_KIND=""
dest_identity_fs() {
	ID_FS_UUID=$(dest_identity_value fs_uuid) || ID_FS_UUID=""
	ID_FS_MOUNT=$(dest_identity_value mountpoint) || ID_FS_MOUNT=""
	ID_FS_DEVICE=$(dest_identity_value device) || ID_FS_DEVICE=""
	ID_KIND=$(dest_identity_value kind) || ID_KIND=""
	return 0
}

# Compare l'empreinte enregistrée à celle du moment. Le contrôle porte sur le
# système de fichiers, pas sur le chemin : un montage absent, un disque
# remplacé ou un init fait hors montage sont détectés ici.
dest_verify_fs() {
	local rec_uuid=${ID_FS_UUID} rec_mount=${ID_FS_MOUNT} rec_dev=${ID_FS_DEVICE}
	if ! dest_fs_read "${DEST_RAW}"; then
		die "${EX_PREFLIGHT}" "destination inaccessible : ${DEST_RAW} (montage absent ?)."
	fi

	if [[ -n ${rec_uuid} ]]; then
		if [[ -z ${DEST_FS_UUID} ]]; then
			die "${EX_PREFLIGHT}" "le système de fichiers de ${DEST_RAW} ne fournit plus d'UUID (${DEST_FS_DEVICE}) : la destination attendue est introuvable. Si le déplacement est volontaire : 'backupsystem init --reinit'."
		fi
		if [[ ${rec_uuid} != "${DEST_FS_UUID}" ]]; then
			die "${EX_PREFLIGHT}" "mauvais système de fichiers pour ${DEST_RAW} : attendu uuid ${rec_uuid}, trouvé ${DEST_FS_UUID} sur ${DEST_FS_DEVICE}. Montage absent ou disque différent. Si le déplacement est volontaire : 'backupsystem init --reinit'."
		fi
		log_debug "système de fichiers vérifié : uuid ${DEST_FS_UUID} (${DEST_FS_DEVICE})"
		return 0
	fi

	# Certains systèmes de fichiers (tmpfs, NFS/CIFS sans UUID, exFAT) n'ont
	# pas d'UUID : on compare alors le device et le point de montage.
	if [[ -n ${rec_dev} && ${rec_dev} != "${DEST_FS_DEVICE}" ]]; then
		die "${EX_PREFLIGHT}" "mauvais système de fichiers pour ${DEST_RAW} : attendu ${rec_dev}, trouvé ${DEST_FS_DEVICE}."
	fi
	if [[ -n ${rec_mount} && ${rec_mount} != "${DEST_FS_MOUNT}" ]]; then
		die "${EX_PREFLIGHT}" "mauvais point de montage pour ${DEST_RAW} : attendu ${rec_mount}, trouvé ${DEST_FS_MOUNT}. Montage absent ?"
	fi
	log_debug "système de fichiers vérifié (sans uuid) : ${DEST_FS_DEVICE} sur ${DEST_FS_MOUNT}"
	return 0
}

# Vérifie que le snapshot est bien arrivé sur le dépôt. Un dépôt qui disparaît en
# cours de transfert (NAS démonté, export retiré) laisse rsync sortir en 23, ce
# qui ressemble à un succès avec avertissements alors que le dossier est creux :
# mieux vaut un échec net, qui n'écrit pas de manifeste et ne devient pas
# « dernier snapshot ».
dest_assert_written() {
	local dir=$1
	if [[ ! -d ${dir} ]]; then
		die "${EX_BACKUP}" "le dépôt a disparu pendant la sauvegarde : ${dir} (montage perdu ?)"
	fi
	return 0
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
		die "${EX_PREFLIGHT}" "destination incompatible : schéma ${schema:-absent}, attendu ${BSNG_SCHEMA}. Relancer 'backupsystem init --reinit'."
	fi
	if [[ -z ${uuid} ]]; then
		die "${EX_PREFLIGHT}" "identité de destination illisible (${DEST_META}/identity.json)."
	fi
	if [[ -n ${host} && ${host} != "${HOST_RAW}" ]]; then
		log_warn "la destination a été initialisée par '${host}', hôte courant '${HOST_RAW}'."
	fi
	dest_identity_fs
	dest_verify_fs
	return 0
}

# Écrit (ou met à jour) l'identité. Conserve l'uuid existant.
# $1 répertoire .backupsystem, $2 kind (mounted|local), $3 force (0/1)
dest_write_identity() {
	local dir=$1 kind=$2 force=${3:-0}
	local identity=${dir}/identity.json
	mkdir -p -- "${dir}"

	local uuid created
	uuid=""
	if [[ -f ${identity} ]]; then
		uuid=$(dest_identity_value uuid) || uuid=""
	fi
	if [[ -z ${uuid} ]]; then
		uuid=$(cat /proc/sys/kernel/random/uuid)
	fi
	created=$(now_utc)
	if [[ -f ${identity} ]]; then
		created=$(dest_identity_value created_utc) || created=$(now_utc)
	fi

	dest_fs_read "${DEST_RAW}" || true
	cat >"${identity}.tmp" <<EOF
{
  "schema": ${BSNG_SCHEMA},
  "uuid": "$(json_escape "${uuid}")",
  "hostname": "$(json_escape "${HOST_RAW}")",
  "created_utc": "$(json_escape "${created}")",
  "fs_uuid": "$(json_escape "${DEST_FS_UUID}")",
  "mountpoint": "$(json_escape "${DEST_FS_MOUNT}")",
  "device": "$(json_escape "${DEST_FS_DEVICE}")",
  "kind": "$(json_escape "${kind}")",
  "tool": "$(json_escape "${BSNG_APP}")",
  "version": "$(json_escape "${BSNG_VERSION}")"
}
EOF
	mv -f -- "${identity}.tmp" "${identity}"
	chmod 600 -- "${identity}"
	if ((force != 0)); then
		log_info "identité mise à jour : ${identity}"
	else
		log_info "identité créée : ${identity} (uuid ${uuid})"
	fi
	ui_kv "système de fichiers" "${DEST_FS_DEVICE:-?} sur ${DEST_FS_MOUNT:-?} (uuid ${DEST_FS_UUID:-aucun})"
	return 0
}

# Ancien nom conservé pour la compatibilité interne.
dest_init_identity() {
	dest_write_identity "$@"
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
			local src other
			for src in "${srcs[@]}"; do
				source_validate "${src}"
				dest_warn_same_device "${src}"
				for other in "${srcs[@]}"; do
					if [[ ${src} != "${other}" && ${other} == "${src}/"* ]]; then
						log_warn "sources imbriquées : '${src}' contient '${other}' (stockage redondant)."
					fi
				done
			done
			;;
		meta) ;;
		*) die "${EX_USAGE}" "partie inconnue : ${part}" ;;
		esac
	done
	return 0
}
