# shellcheck enable=all
# shellcheck shell=bash
#
# Configuration : fichier KEY=VALUE parsé **sans eval**. Aucune valeur n'est
# exécutée, seul le parsing d'affectations simples est accepté.

declare -A CFG=()

# Répertoire de configuration (surchargeable pour les tests et --config-dir).
BSNG_CONFIG_DIR=${BSNG_CONFIG_DIR:-/etc/backupsystemNG}
BSNG_CONFIG_FILE=${BSNG_CONFIG_FILE:-${BSNG_CONFIG_DIR}/backupsystemNG.conf}
CONFIG_ERRORS=()

config_known_keys() {
	cat <<'KEYS'
ARCHIVE_DIR
BACKUP_FULL
BACKUP_METADATA
CHECKSUMS
DESTINATION
EMAIL
EXCLUDE_BUILD_DIRS
EXCLUDE_FULL
EXCLUDE_HOME
FULL_SOURCE
KEEP_DAILY
KEEP_LAST
KEEP_MONTHLY
KEEP_WEEKLY
LOG_EXCLUSIONS
LOG_GROUP
MAIL_COMMAND
MIN_FREE
NICENESS
RCLONE_REMOTE
REQUIRE_MOUNTPOINT
RESTORE_DIR_ROOT
RESTORE_DIR_SPECIFIC
RSYNC_ARGS_FULL
RSYNC_ARGS_SPECIFIC
SOURCES
UMASK
KEYS
}

# Échec de configuration : fatal par défaut, non fatal pour `doctor`.
_config_fail() {
	local msg=$1
	if ((${CONFIG_SOFT:-0} != 0)); then
		ui_err "${msg}"
		return 1
	fi
	die "${EX_CONFIG}" "${msg}"
}

config_is_known() {
	_config_known_init
	in_array "$1" "${CONFIG_KNOWN[@]}"
}

# Cache de la liste des clés (évite un sous-shell par ligne de config).
declare -ga CONFIG_KNOWN=()
_config_known_init() {
	if ((${#CONFIG_KNOWN[@]} == 0)); then
		mapfile -t CONFIG_KNOWN < <(config_known_keys)
	fi
}

config_defaults() {
	CFG=()
	CFG[DESTINATION]=""
	CFG[MIN_FREE]="10GiB"
	CFG[FULL_SOURCE]="/"
	CFG[SOURCES]="/home"
	CFG[EXCLUDE_HOME]="${BSNG_CONFIG_DIR}/exclude-home.txt"
	CFG[EXCLUDE_FULL]="${BSNG_CONFIG_DIR}/exclude-full.txt"
	CFG[EXCLUDE_BUILD_DIRS]="true"
	CFG[LOG_GROUP]=""             # vide : journaux root:root 600
	CFG[LOG_EXCLUSIONS]="true"
	CFG[BACKUP_FULL]="true"
	CFG[BACKUP_METADATA]="true"
	CFG[CHECKSUMS]="false"
	CFG[NICENESS]="10"
	CFG[RSYNC_ARGS_FULL]="-aHAXS"
	CFG[RSYNC_ARGS_SPECIFIC]="-aH"
	CFG[KEEP_LAST]="3"
	CFG[KEEP_DAILY]="7"
	CFG[KEEP_WEEKLY]="4"
	CFG[KEEP_MONTHLY]="6"
	CFG[ARCHIVE_DIR]=""
	CFG[RCLONE_REMOTE]=""
	CFG[RESTORE_DIR_ROOT]="/mnt/restore-root"
	CFG[RESTORE_DIR_SPECIFIC]="/mnt/restore-home"
	CFG[EMAIL]=""
	CFG[MAIL_COMMAND]="mail"
	CFG[UMASK]="0077"
}

# Découpe KEY=VALUE sans exécution.
# - retire un commentaire en fin de ligne (un '#' précédé d'un espace, hors
#   guillemets) : `DESTINATION="/x" # NAS` est accepté ;
# - retire les guillemets englobants.
config_split_line() {
	local line=$1
	local key value
	if [[ ! ${line} =~ ^[[:space:]]*([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
		return 1
	fi
	key=${BASH_REMATCH[1]}
	value=$(config_strip_comment "${BASH_REMATCH[2]}")
	value=${value%$'\r'}
	if [[ ${#value} -ge 2 ]]; then
		local first=${value:0:1}
		local last=${value: -1}
		if [[ ${first} == '"' && ${last} == '"' ]]; then
			value=${value:1:${#value}-2}
		elif [[ ${first} == "'" && ${last} == "'" ]]; then
			value=${value:1:${#value}-2}
		fi
	fi
	printf '%s\n%s\n' "${key}" "${value}"
}

# Supprime un commentaire de fin de ligne sans casser les '#' entre guillemets.
config_strip_comment() {
	local s=$1
	local out=""
	local ch=""
	local quote=""
	local -i i=0
	for ((i = 0; i < ${#s}; i++)); do
		ch=${s:i:1}
		if [[ -n ${quote} ]]; then
			out+="${ch}"
			if [[ ${ch} == "${quote}" ]]; then
				quote=""
			fi
			continue
		fi
		case ${ch} in
		'"' | "'")
			quote=${ch}
			out+="${ch}"
			;;
		'#')
			# commentaire seulement en début de valeur ou après un espace
			if [[ -z ${out} || ${out} == *[[:space:]] ]]; then
				break
			fi
			out+="${ch}"
			;;
		*) out+="${ch}" ;;
		esac
	done
	trim "${out}"
}

# Chemin effectif du fichier de configuration (--config prioritaire).
config_file_path() {
	if [[ -n ${OPT_CONFIG:-} ]]; then
		printf '%s\n' "${OPT_CONFIG}"
	else
		printf '%s\n' "${BSNG_CONFIG_FILE}"
	fi
}

config_load() {
	local file=${1:-$(config_file_path)}
	local line lineno=0
	CONFIG_ERRORS=()
	config_defaults

	if [[ ! -f ${file} ]]; then
		_config_fail "fichier de configuration absent : ${file} (lancer 'backupsystem init')" || return 1
	fi
	if [[ ! -r ${file} ]]; then
		_config_fail "fichier de configuration illisible : ${file}" || return 1
	fi

	local -a keyval=()
	while IFS= read -r line || [[ -n ${line} ]]; do
		lineno=$((lineno + 1))
		line=${line%$'\r'}
		[[ ${line} =~ ^[[:space:]]*(#|$) ]] && continue
		mapfile -t keyval < <(config_split_line "${line}")
		if ((${#keyval[@]} != 2)); then
			CONFIG_ERRORS+=("ligne ${lineno} : syntaxe invalide, attendu CLE=\"valeur\"")
			continue
		fi
		local key=${keyval[0]}
		local value=${keyval[1]}
		# Clé obsolète : avertir une seule fois par exécution, et sur la sortie
		# d'erreur — 'doctor' charge la configuration deux fois et '--json'
		# exige une sortie machine intacte.
		if [[ ${key} == "ARCHIVE_COMPRESS" ]]; then
			if ((${_WARNED_ARCHIVE_COMPRESS:-0} == 0)); then
				_WARNED_ARCHIVE_COMPRESS=1
				ui_warn_err "clé obsolète ignorée : ${key}"
			fi
			continue
		fi
		if ! config_is_known "${key}"; then
			CONFIG_ERRORS+=("ligne ${lineno} : clé inconnue '${key}'")
			continue
		fi
		CFG[${key}]=${value}
	done <"${file}"

	if ((${#CONFIG_ERRORS[@]} > 0)); then
		local msg
		for msg in "${CONFIG_ERRORS[@]}"; do
			ui_err "${file}: ${msg}"
		done
		_config_fail "configuration invalide (${#CONFIG_ERRORS[@]} erreur(s))." || return 1
	fi

	# les chemins d'exclusion par défaut suivent le répertoire de conf
	local dir
	dir=$(dirname -- "${file}")
	if [[ -z ${CFG[EXCLUDE_HOME]} ]]; then CFG[EXCLUDE_HOME]="${dir}/exclude-home.txt"; fi
	if [[ -z ${CFG[EXCLUDE_FULL]} ]]; then CFG[EXCLUDE_FULL]="${dir}/exclude-full.txt"; fi

	# clé obsolète : acceptée pour ne pas casser une configuration existante
	if [[ -n ${CFG[REQUIRE_MOUNTPOINT]:-} ]] && ((${_WARNED_DEPRECATED:-0} == 0)); then
		_WARNED_DEPRECATED=1
		log_warn "REQUIRE_MOUNTPOINT est obsolète et ignoré : l'empreinte du système de fichiers enregistrée par 'init' la remplace."
	fi
	return 0
}

# Validations sémantiques. $1 = "strict" (défaut) ou "relaxed".
config_validate() {
	local mode=${1:-strict}
	local -a errs=()
	local key value

	key=DESTINATION
	value=${CFG[${key}]:-}
	if [[ -z ${value} ]]; then
		errs+=("${key} est vide (chemin de destination requis)")
	elif ! is_abs "${value}"; then
		errs+=("${key} doit être un chemin absolu : ${value}")
	elif [[ ${value} == "/" ]]; then
		errs+=("${key} ne peut pas être la racine /")
	fi

	key=FULL_SOURCE
	value=${CFG[${key}]:-}
	if ! is_abs "${value}"; then
		errs+=("${key} doit être un chemin absolu : ${value}")
	fi

	for key in BACKUP_FULL BACKUP_METADATA CHECKSUMS; do
		value=${CFG[${key}]:-}
		if ! is_true "${value}" && ! [[ ${value,,} == "false" || ${value,,} == "non" || ${value,,} == "n" || ${value,,} == "no" || ${value,,} == "off" || ${value} == 0 ]]; then
			errs+=("${key} doit être vrai ou faux : ${value}")
		fi
	done

	key=MIN_FREE
	value=${CFG[${key}]:-}
	if [[ ${value} != "auto" ]] && ! parse_bytes "${value}" >/dev/null; then
		errs+=("${key} invalide (ex. 10GiB, 500M) : ${value}")
	fi

	key=LOG_GROUP
	value=${CFG[${key}]:-}
	if [[ -n ${value} ]]; then
		# un groupe inexistant ferait un chgrp raté en silence : refuser la
		# configuration plutôt que promettre un accès qui n'arrive pas
		if ! getent group "${value}" >/dev/null 2>&1; then
			errs+=("${key} désigne un groupe inconnu : ${value}")
		fi
	fi

	key=NICENESS
	value=${CFG[${key}]:-}
	if [[ ! ${value} =~ ^[0-9]+$ ]] || ((value > 19)); then
		errs+=("${key} doit être un entier entre 0 et 19 : ${value}")
	fi

	for key in KEEP_LAST KEEP_DAILY KEEP_WEEKLY KEEP_MONTHLY; do
		value=${CFG[${key}]:-}
		if [[ ! ${value} =~ ^[0-9]+$ ]]; then
			errs+=("${key} doit être un entier positif : ${value}")
		fi
	done

	key=UMASK
	value=${CFG[${key}]:-}
	if [[ ! ${value} =~ ^[0-7]{3,4}$ ]]; then
		errs+=("${key} doit être un masque octal (ex. 0077) : ${value}")
	fi

	key=SOURCES
	value=${CFG[${key}]:-}
	if [[ -z ${value} ]]; then
		errs+=("${key} est vide (au moins un dossier à sauvegarder, ou désactiver la partie spécifique)")
	else
		local -a srcs=()
		mapfile -t srcs < <(split_list "${value}")
		local src
		for src in "${srcs[@]}"; do
			if ! is_abs "${src}"; then
				errs+=("${key} : chemin non absolu '${src}'")
			fi
		done
	fi

	for key in EXCLUDE_HOME EXCLUDE_FULL ARCHIVE_DIR RESTORE_DIR_ROOT RESTORE_DIR_SPECIFIC; do
		value=${CFG[${key}]:-}
		if [[ -n ${value} ]] && ! is_abs "${value}"; then
			errs+=("${key} doit être un chemin absolu : ${value}")
		fi
	done

	# Un booléen mal orthographié « éteindrait » silencieusement un réglage.
	for key in EXCLUDE_BUILD_DIRS LOG_EXCLUSIONS; do
		value=${CFG[${key}]:-}
		case ${value,,} in
		1 | y | yes | oui | true | on | 0 | n | no | non | false | off) ;;
		*) errs+=("${key} doit être un booléen (true/false) : ${value}") ;;
		esac
	done

	key=RCLONE_REMOTE
	value=${CFG[${key}]:-}
	if [[ -n ${value} && ! ${value} =~ ^[A-Za-z0-9._-]+: ]]; then
		errs+=("${key} doit ressembler à 'remote:chemin' : ${value}")
	fi

	key=MAIL_COMMAND
	value=${CFG[${key}]:-}
	if [[ ${value} == *' '* ]]; then
		errs+=("${key} ne doit pas contenir d'espace : ${value}")
	fi

	if ((${#errs[@]} > 0)); then
		if [[ ${mode} == "relaxed" ]]; then
			printf '%s\n' "${errs[@]}"
			return 1
		fi
		local msg
		for msg in "${errs[@]}"; do
			ui_err "${msg}"
		done
		die "${EX_CONFIG}" "configuration invalide (${#errs[@]} erreur(s))."
	fi
	return 0
}

# Réécrit une clé en préservant les commentaires et l'ordre du fichier.
config_set() {
	local key=$1 value=$2
	local file=${3:-$(config_file_path)}
	config_is_known "${key}" || die "${EX_USAGE}" "clé inconnue : ${key}"
	if [[ -f ${file} ]]; then
		:
	else
		die "${EX_CONFIG}" "fichier de configuration absent : ${file}"
	fi
	# le format du fichier ne permet pas d'échapper ces caractères
	if [[ ${value} == *'"'* || ${value} == *$'\n'* ]]; then
		die "${EX_USAGE}" "valeur refusée (guillemet ou saut de ligne) : ${value}"
	fi
	local tmp
	tmp=$(mktemp "${file}.XXXXXX")
	# la valeur passe par l'environnement : awk -v interpréterait les
	# séquences comme \n ou \t, et corromprait le chemin.
	V="${value}" awk -v k="${key}" '
		BEGIN { replaced = 0; v = ENVIRON["V"] }
		$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; replaced = 1; next }
		{ print }
		END { if (!replaced) printf "%s=\"%s\"\n", k, v }
	' "${file}" >"${tmp}"
	mv -f -- "${tmp}" "${file}"
	return 0
}

config_sources() {
	local -a srcs=() uniq=()
	mapfile -t srcs < <(split_list "${CFG[SOURCES]:-}")
	local src
	for src in "${srcs[@]}"; do
		[[ -n ${src} ]] || continue
		# un chemin source ne garde pas de slash final (sauf la racine)
		if [[ ${src} != "/" ]]; then
			src=${src%/}
		fi
		in_array "${src}" "${uniq[@]}" || uniq+=("${src}")
	done
	printf '%s\n' "${uniq[@]}"
}

# Chemin de sauvegarde d'une source /srv/data -> specific/srv/data
source_rel() {
	local src=$1
	printf 'specific%s\n' "${src}"
}
