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
ATTR_FAILURES_FATAL
BACKUP_FULL
BACKUP_METADATA
CAP_ROOTS
CHECKSUM_SAMPLE
CHECKSUMS
DESTINATION
DEST_TRANSPORT
EMAIL
EXCLUDE_BUILD_DIRS
EXCLUDE_FULL
EXCLUDE_SPECIFIC
EXCLUDE_DU_TIMEOUT
EXCLUDE_SIZES
FULL_SOURCE
IONICE_ARGS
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
SELINUX_RELABEL
SOURCES
SSH_HOST
SSH_OPTS
SSH_PATH
SSH_RSYNC_PATH
UI_TAG_STYLE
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

# Clés acceptées mais obsolètes : elles restent reconnues (sinon un fichier
# existant serait refusé) mais n'ont pas de valeur et ne s'affichent pas — une
# « clé » qui ne fait rien n'a pas sa place dans un inventaire.
# Type d'une clé, et valeurs admises quand elles sont fermées. Déduit des
# contrôles de config_validate : pas de table à tenir en double.
config_key_type() {
	local key=$1 v=${CFG[$1]:-}
	case ${key} in
	DEST_TRANSPORT) printf 'local | mountpoint | ssh' ;;
	UI_TAG_STYLE) printf 'plain | bracket' ;;
	CHECKSUMS) printf 'false | random | full' ;;
	ATTR_FAILURES_FATAL | BACKUP_FULL | BACKUP_METADATA | EXCLUDE_BUILD_DIRS | EXCLUDE_SIZES | LOG_EXCLUSIONS | SELINUX_RELABEL | REQUIRE_MOUNTPOINT)
		printf 'true | false'
		;;
	NICENESS) printf 'entier 0-19' ;;
	MIN_FREE) printf 'auto | 10GiB | 500M | 1024' ;;
	CHECKSUM_SAMPLE) printf 'taille : 512M | 5G | 0 (tout)' ;;
	IONICE_ARGS) printf '"" | -c2 -n7 | -c3' ;;
	SSH_RSYNC_PATH) printf 'commande distante, ex. sudo /usr/bin/rsync' ;;
	KEEP_LAST | KEEP_DAILY | KEEP_WEEKLY | KEEP_MONTHLY | EXCLUDE_DU_TIMEOUT) printf 'entier' ;;
	DESTINATION | FULL_SOURCE | EXCLUDE_FULL | EXCLUDE_SPECIFIC | SSH_PATH | ARCHIVE_DIR | RESTORE_DIR_ROOT | RESTORE_DIR_SPECIFIC)
		printf 'chemin absolu'
		;;
	SOURCES | CAP_ROOTS) printf 'chemins séparés par des espaces' ;;
	*)
		case ${v} in
		/?*) printf 'chemin' ;;
		*) printf 'chaîne' ;;
		esac
		;;
	esac
}

# Description d'une clé : les commentaires du gabarit placés juste au-dessus.
config_key_help() {
	local key=$1 file=${BSNG_SHARE_DIR:-}/backupsystemNG.conf
	[[ -n ${BSNG_SHARE_DIR:-} && -r ${file} ]] || return 1
	awk -v k="${key}=" '
		/^#/ { buf = buf $0 "\n"; next }
		index($0, k) == 1 { printf "%s", buf; exit }
		{ buf = "" }
	' "${file}" | sed -e 's/^# \{0,1\}//' | grep -v '^--- ' | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'
}

config_deprecated_keys() {
	printf '%s\n' REQUIRE_MOUNTPOINT
}

# Clés vivantes : celles que 'config show' affiche et que doctor compte.
config_listed_keys() {
	local -a dep=()
	mapfile -t dep < <(config_deprecated_keys)
	local k skip
	while IFS= read -r k; do
		[[ -n ${k} ]] || continue
		skip=0
		for d in "${dep[@]}"; do
			[[ ${k} == "${d}" ]] && { skip=1; break; }
		done
		((skip)) || printf '%s\n' "${k}"
	done < <(config_known_keys)
}

config_defaults() {
	CFG=()
	CFG[DESTINATION]=""
	CFG[MIN_FREE]="10GiB"
	CFG[FULL_SOURCE]="/"
	CFG[SOURCES]="/home"
	CFG[EXCLUDE_SPECIFIC]="${BSNG_CONFIG_DIR}/exclude-specific.txt"
	CFG[EXCLUDE_FULL]="${BSNG_CONFIG_DIR}/exclude-full.txt"
	CFG[EXCLUDE_BUILD_DIRS]="true"
	CFG[EXCLUDE_DU_TIMEOUT]="120"
	CFG[EXCLUDE_SIZES]="false"
	CFG[CAP_ROOTS]=""             # vide : seuls les emplacements de binaires connus
	CFG[SELINUX_RELABEL]="false"  # restauration : relancer restorecon sur l'arbre restauré
	CFG[LOG_GROUP]=""             # vide : journaux root:root 600
	CFG[DEST_TRANSPORT]="mountpoint" # local | mountpoint | ssh
	CFG[SSH_HOST]=""              # user@hôte, requis si DEST_TRANSPORT=ssh
	CFG[SSH_OPTS]=""              # options ssh supplémentaires
	CFG[SSH_PATH]=""              # racine de DESTINATION vue par le serveur
	CFG[SSH_RSYNC_PATH]="sudo rsync"
	CFG[LOG_EXCLUSIONS]="true"
	CFG[BACKUP_FULL]="true"
	CFG[BACKUP_METADATA]="true"
	CFG[CHECKSUMS]="false"
	# Volume lu par CHECKSUMS=random : un BUDGET d'octets, pas un nombre de
	# fichiers — le coût ne dépend alors ni de la taille du snapshot ni de ce que
	# le hasard tire. 0 = tout lire (équivaut à full).
	CFG[CHECKSUM_SAMPLE]="512M"
	# true : un refus de propriété (chown/chgrp) rend le snapshot inutilisable
	# et le run échoue. « Cohérent au mieux » ne restaure pas les droits.
	CFG[ATTR_FAILURES_FATAL]="true"
	CFG[NICENESS]="10"
	# priorité d'E/S par défaut : au mieux, priorité basse — le bureau reste
	# réactif pendant le parcours ; "" pour désactiver
	CFG[IONICE_ARGS]="-c2 -n7"
	CFG[RSYNC_ARGS_FULL]="-HXS"
	CFG[RSYNC_ARGS_SPECIFIC]="-H"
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
	CFG[UI_TAG_STYLE]="plain"   # plain | bracket (polices à ligatures)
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

# « local » signifiait « pas ssh », montage compris : la valeur ne distinguait
# pas un disque branché d'un volume monté. Une destination qui est un point de
# montage devient « mountpoint » — comportement identique partout, plus la garde
# contre un montage absent. Écrit une fois dans le fichier, puis stable.
config_migrate_transport() {
	local file=${1:-${BSNG_CONFIG_FILE}}
	# Réservée aux commandes qui écrivent déjà (backup, init) : une migration est
	# une écriture, elle n'a rien à faire dans un « list » ou un « config show ».
	[[ ${BSNG_CONFIG_MIGRATE:-0} == 1 ]] || return 0
	[[ ${CFG[DEST_TRANSPORT]:-} == "local" ]] || return 0
	local dest=${CFG[DESTINATION]:-}
	[[ -n ${dest} ]] || return 0
	# Deux cas seulement permettent de conclure : la destination EST un point de
	# montage (l'ancien « local » désignait un volume monté), ou elle est ABSENTE
	# (l'ancienne valeur ne décidait rien, et le mode qui refuse vaut mieux que
	# celui qui écrirait sur le disque racine). Un dossier local bien présent,
	# lui, reste « local ».
	if [[ -e ${dest} ]] && ! mountpoint -q -- "${dest%/}" 2>/dev/null; then
		return 0
	fi
	CFG[DEST_TRANSPORT]="mountpoint"
	log_warn "DEST_TRANSPORT=local sur un point de montage : converti en mountpoint (protection contre un montage absent)"
	config_set DEST_TRANSPORT mountpoint "${file}" >/dev/null 2>&1 || true
	return 0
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
		# EXCLUDE_HOME était le nom de la liste des arbres de SOURCES quand SOURCES
		# valait /home. Le nom est faux dès qu'on sauvegarde /srv ou /opt : la clé
		# s'appelle EXCLUDE_SPECIFIC, l'ancienne est lue comme alias.
		if [[ ${key} == "EXCLUDE_HOME" ]]; then
			if ((${_WARNED_EXCLUDE_HOME:-0} == 0)); then
				_WARNED_EXCLUDE_HOME=1
				ui_warn_err "clé renommée : EXCLUDE_HOME → EXCLUDE_SPECIFIC (l'ancienne reste lue)"
			fi
			key=EXCLUDE_SPECIFIC
		fi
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
		_config_fail "configuration invalide ($(plural "${#CONFIG_ERRORS[@]}" erreur))." || return 1
	fi

	# les chemins d'exclusion par défaut suivent le répertoire de conf
	local dir
	dir=$(dirname -- "${file}")
	if [[ -z ${CFG[EXCLUDE_SPECIFIC]} ]]; then CFG[EXCLUDE_SPECIFIC]="${dir}/exclude-specific.txt"; fi
	if [[ -z ${CFG[EXCLUDE_FULL]} ]]; then CFG[EXCLUDE_FULL]="${dir}/exclude-full.txt"; fi

	# clé obsolète : acceptée pour ne pas casser une configuration existante
	if [[ -n ${CFG[REQUIRE_MOUNTPOINT]:-} ]] && ((${_WARNED_DEPRECATED:-0} == 0)); then
		_WARNED_DEPRECATED=1
		log_warn "REQUIRE_MOUNTPOINT est obsolète et ignoré : l'empreinte du système de fichiers enregistrée par 'init' la remplace."
	fi
	# Migration des valeurs obsolètes, sur le fichier réel uniquement : une copie
	# de travail de « init » ne doit pas provoquer d'écriture.
	if [[ ${file} == "$(config_file_path)" || ${file} == "${OPT_CONFIG:-}" ]]; then
		config_migrate_transport "${file}"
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
		# En transport ssh, DESTINATION n'a plus à être un chemin de CE système :
		# la destination est celle que voit le serveur. La laisser vide est une
		# configuration valide, à condition que SSH_PATH dise où écrire.
		if [[ ${CFG[DEST_TRANSPORT]:-} == ssh ]]; then
			if [[ -z ${CFG[SSH_PATH]:-} ]]; then
				errs+=("DESTINATION et SSH_PATH sont vides : le transport ssh ne sait pas où écrire")
			fi
		else
			errs+=("${key} est vide (chemin de destination requis)")
		fi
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

	if ! parse_bytes "${CFG[CHECKSUM_SAMPLE]:-512M}" >/dev/null 2>&1; then
		errs+=("CHECKSUM_SAMPLE n'est pas une taille lisible : ${CFG[CHECKSUM_SAMPLE]:-}")
	fi

	# CHECKSUMS n'est pas un booléen : false | random | full. « true » reste
	# accepté et vaut full (configuration antérieure).
	case ${CFG[CHECKSUMS]:-false} in
	false | non | no | n | 0) CFG[CHECKSUMS]=false ;;
	random | partiel | partial) CFG[CHECKSUMS]=random ;;
	full | true | oui | yes | y | 1) CFG[CHECKSUMS]=full ;;
	*) errs+=("CHECKSUMS doit valoir false, random ou full : ${CFG[CHECKSUMS]:-}") ;;
	esac

	for key in ATTR_FAILURES_FATAL BACKUP_FULL BACKUP_METADATA SELINUX_RELABEL; do
		value=${CFG[${key}]:-}
		if ! is_true "${value}" && ! [[ ${value,,} == "false" || ${value,,} == "non" || ${value,,} == "n" || ${value,,} == "no" || ${value,,} == "off" || ${value} == 0 ]]; then
			errs+=("${key} doit être vrai ou faux : ${value}")
		fi
	done

	case ${CFG[UI_TAG_STYLE]:-plain} in
	plain | bracket) ;;
	*) errs+=("UI_TAG_STYLE doit valoir plain ou bracket : ${CFG[UI_TAG_STYLE]}") ;;
	esac

	case ${CFG[DEST_TRANSPORT]:-mountpoint} in
	local | mountpoint) ;;
	ssh)
		if [[ -z ${CFG[SSH_HOST]:-} ]]; then
			errs+=("SSH_HOST est requis quand DEST_TRANSPORT=ssh (ex. olivier@192.168.50.85)")
		fi
		if [[ -z ${CFG[SSH_RSYNC_PATH]:-} ]]; then
			errs+=("SSH_RSYNC_PATH ne peut pas être vide")
		fi
		;;
	*)
		errs+=("DEST_TRANSPORT doit valoir local, mountpoint ou ssh : ${CFG[DEST_TRANSPORT]}")
		;;
	esac

	key=MIN_FREE
	value=${CFG[${key}]:-}
	if [[ ${value} != "auto" ]] && ! parse_bytes "${value}" >/dev/null; then
		errs+=("${key} invalide (ex. 10GiB, 500M) : ${value}")
	fi

	key=CAP_ROOTS
	value=${CFG[${key}]:-}
	if [[ -n ${value} ]]; then
		local caproot
		for caproot in ${value}; do
			if ! is_abs "${caproot}"; then
				errs+=("${key} attend des chemins absolus : ${caproot}")
			elif [[ ! -d ${caproot} ]]; then
				errs+=("${key} désigne un répertoire absent : ${caproot}")
			fi
		done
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

	for key in EXCLUDE_SPECIFIC EXCLUDE_FULL ARCHIVE_DIR RESTORE_DIR_ROOT RESTORE_DIR_SPECIFIC; do
		value=${CFG[${key}]:-}
		if [[ -n ${value} ]] && ! is_abs "${value}"; then
			errs+=("${key} doit être un chemin absolu : ${value}")
		fi
	done

	# Un booléen mal orthographié « éteindrait » silencieusement un réglage.
	for key in EXCLUDE_BUILD_DIRS EXCLUDE_SIZES LOG_EXCLUSIONS; do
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
	# Des arguments sont permis (« bsng-mail », « msmtp -a backup ») : la valeur
	# est découpée en mots au moment de l'envoi. On refuse seulement ce qui ne
	# peut pas être une commande : vide ou commençant par une option.
	if [[ -n ${value} && ${value} == -* ]]; then
		errs+=("${key} doit commencer par le nom d'une commande : ${value}")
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
		die "${EX_CONFIG}" "configuration invalide ($(plural "${#errs[@]}" erreur))."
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
	# Valider AVANT de remplacer : « DESTINATION=/ » et « NICENESS=99 » étaient
	# acceptés ici, puis refusés au run suivant, la configuration restant cassée.
	local why
	why=$(
		config_load "${tmp}" >/dev/null 2>&1 || {
			printf 'configuration illisible après écriture\n'
			exit 0
		}
		config_validate 2>&1
	) || true
	if [[ -n ${why} ]]; then
		rm -f -- "${tmp}"
		die "${EX_USAGE}" "valeur refusée pour ${key}=${value} : ${why}"
	fi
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
