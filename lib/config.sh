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
ARCHIVE_CALENDAR
ARCHIVE_DIR
ATTR_FAILURES_FATAL
BACKUP_DATA
BACKUP_SYSTEM
CAP_ROOTS
CHECKSUM_SAMPLE
CHECKSUMS
DATA_PATHS
DATA_ROOT
DESTINATION
DEST_TRANSPORT
EMAIL
EXCLUDE_BUILD_DIRS
EXCLUDE_DATA
EXCLUDE_DU_TIMEOUT
EXCLUDE_SIZES
EXCLUDE_SYSTEM
HOST_LABEL
IONICE_ARGS
KEEP_DATA_DAILY
KEEP_DATA_LAST
KEEP_DATA_MONTHLY
KEEP_DATA_WEEKLY
KEEP_SYSTEM_DAILY
KEEP_SYSTEM_LAST
KEEP_SYSTEM_MONTHLY
KEEP_SYSTEM_WEEKLY
AGE_KEY
LOG_EXCLUSIONS
LOG_GROUP
MAIL_COMMAND
MIN_FREE
NICENESS
NOTIFY
PRUNE_DATA_CALENDAR
PRUNE_SYSTEM_CALENDAR
RCLONE_REMOTE
REQUIRE_MOUNTPOINT
RESTORE_DIR_DATA
RESTORE_DIR_SYSTEM
RSYNC_ARGS_DATA
RSYNC_ARGS_SYSTEM
SCHEDULE_DATA_CALENDAR
SCHEDULE_SYSTEM_CALENDAR
SELINUX_RELABEL
SSH_HOST
SSH_OPTS
SSH_PATH
SSH_RSYNC_PATH
TUI_LANGUAGE
UI_TAG_STYLE
UNENCRYPTED_PUSH
UPDATE_CHECK
WARN_UNCOVERED_HOME
KEYS
}

# Ancien nom → nouveau nom. Une configuration qui porte encore l'ancien nom est
# REFUSÉE (fatale) : la lire comme un alias laisserait croire que la clé agit,
# alors qu'elle a changé de sens (une partie est devenue une famille). Le refus
# nomme l'ancien ET le nouveau — sans quoi il faut deviner quoi écrire.
config_renamed_keys() {
	cat <<'KEYS'
SOURCES=DATA_PATHS
EXCLUDE_HOME=EXCLUDE_DATA
EXCLUDE_FULL=EXCLUDE_SYSTEM
EXCLUDE_SPECIFIC=EXCLUDE_DATA
RSYNC_ARGS_FULL=RSYNC_ARGS_SYSTEM
RSYNC_ARGS_SPECIFIC=RSYNC_ARGS_DATA
BACKUP_FULL=BACKUP_SYSTEM
RESTORE_DIR_ROOT=RESTORE_DIR_SYSTEM
RESTORE_DIR_SPECIFIC=RESTORE_DIR_DATA
KEYS
}

# Clés supprimées : leur valeur est désormais fixe ou obligatoire, une ligne qui
# les porte est refusée avec la raison (une valeur qu'on croit réglable et qui
# ne l'est plus est un piège).
config_removed_keys() {
	cat <<'KEYS'
FULL_SOURCE=the system part is always / (mount that system and chroot into it to back up another one)
BACKUP_METADATA=metadata is mandatory and always collected with its family
KEEP_LAST=retention is per family now: use KEEP_SYSTEM_LAST and KEEP_DATA_LAST
KEEP_DAILY=retention is per family now: use KEEP_SYSTEM_DAILY and KEEP_DATA_DAILY
KEEP_WEEKLY=retention is per family now: use KEEP_SYSTEM_WEEKLY and KEEP_DATA_WEEKLY
KEEP_MONTHLY=retention is per family now: use KEEP_SYSTEM_MONTHLY and KEEP_DATA_MONTHLY
KEYS
}

declare -gA CONFIG_RENAMED=() CONFIG_REMOVED=()
_config_alias_init() {
	((${#CONFIG_RENAMED[@]} != 0 || ${#CONFIG_REMOVED[@]} != 0)) && return 0
	local old new
	while IFS='=' read -r old new; do
		[[ -n ${old} ]] && CONFIG_RENAMED["${old}"]=${new}
	done < <(config_renamed_keys)
	while IFS='=' read -r old new; do
		[[ -n ${old} ]] && CONFIG_REMOVED["${old}"]=${new}
	done < <(config_removed_keys)
	return 0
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

# Conseil d'amorçage : `init` écrit dans le répertoire de configuration, qui
# appartient à root sur une installation système. Suggérer `init` sans `sudo`
# enverrait l'utilisateur dans un « permission denied » puis dans une seconde
# erreur, alors que la commande est juste.
# Devant un fichier ou un répertoire illisible : sous root, c'est une élévation
# de droits qu'il faut ; en --user, le centre appartient au compte et `sudo` n'y
# changerait rien — c'est à lui de regarder ses permissions.
_config_read_hint() {
	if user_mode_on; then
		printf '%s' "check its permissions"
	else
		printf '%s' "run with sudo"
	fi
}

_config_seed_hint() { # $1=chemin du fichier de configuration
	local dir
	# En --user le centre est celui du compte : la commande à taper porte
	# l'option, et jamais sudo (le mode refuse root). Un lanceur de bureau ouvre
	# la TUI sur un compte neuf : c'est ce message qu'il lit en premier.
	if user_mode_on; then
		printf '%s' "backupsystem --user init"
		return 0
	fi
	dir=$(dirname -- "$1")
	if [[ -w ${dir} ]]; then
		printf '%s' "backupsystem init"
	elif [[ ! -e ${dir} && -w $(dirname -- "${dir}") ]]; then
		printf '%s' "backupsystem init"
	else
		printf '%s' "sudo backupsystem init"
	fi
}

config_is_known() {
	_config_known_init
	in_array "$1" "${CONFIG_KNOWN[@]}"
}

# Refus d'une clé renommée ou supprimée, pour les commandes qui désignent une
# clé par son nom (config set, config get) : le message nomme le remplacement.
config_key_refuse_alias() {
	local key=$1
	_config_alias_init
	if [[ -n ${CONFIG_RENAMED[${key}]:-} ]]; then
		die "${EX_USAGE}" "${key} was renamed ${CONFIG_RENAMED[${key}]}: use ${CONFIG_RENAMED[${key}]} instead"
	fi
	if [[ -n ${CONFIG_REMOVED[${key}]:-} ]]; then
		die "${EX_USAGE}" "${key} was removed: ${CONFIG_REMOVED[${key}]}"
	fi
	return 0
}

# Cache de la liste des clés (évite un sous-shell par ligne de config).
declare -ga CONFIG_KNOWN=()
_config_known_init() {
	if ((${#CONFIG_KNOWN[@]} == 0)); then
		mapfile -t CONFIG_KNOWN < <(config_known_keys)
	fi
}

# Clés dont la valeur est RECOPIÉE dans le relevé d'un snapshot
# (`run-config.env`) : elles disent ce que le run a copié et pourquoi. Toutes les
# autres sont enregistrées « <set> » — leur valeur n'apprend rien sur le snapshot
# et désigne une infrastructure ou un secret (DESTINATION, SSH_HOST, SSH_PATH,
# SSH_RSYNC_PATH, EMAIL, MAIL_COMMAND, RCLONE_REMOTE, AGE_KEY). Une liste
# blanche, pas une liste noire : une clé ajoutée demain part en « <set> » tant
# que personne n'a décidé qu'elle était publiable.
config_key_recorded() {
	case $1 in
	ARCHIVE_CALENDAR | ARCHIVE_DIR | ATTR_FAILURES_FATAL | BACKUP_DATA | BACKUP_SYSTEM | \
		CAP_ROOTS | CHECKSUMS | CHECKSUM_SAMPLE | DATA_PATHS | DATA_ROOT | DEST_TRANSPORT | \
		EXCLUDE_BUILD_DIRS | EXCLUDE_DATA | EXCLUDE_DU_TIMEOUT | EXCLUDE_SIZES | EXCLUDE_SYSTEM | \
		HOST_LABEL | IONICE_ARGS | KEEP_DATA_DAILY | KEEP_DATA_LAST | KEEP_DATA_MONTHLY | \
		KEEP_DATA_WEEKLY | KEEP_SYSTEM_DAILY | KEEP_SYSTEM_LAST | KEEP_SYSTEM_MONTHLY | \
		KEEP_SYSTEM_WEEKLY | LOG_EXCLUSIONS | LOG_GROUP | MIN_FREE | NICENESS | \
		PRUNE_DATA_CALENDAR | PRUNE_SYSTEM_CALENDAR | REQUIRE_MOUNTPOINT | RESTORE_DIR_DATA | \
		RESTORE_DIR_SYSTEM | RSYNC_ARGS_DATA | RSYNC_ARGS_SYSTEM | SCHEDULE_DATA_CALENDAR | \
		SCHEDULE_SYSTEM_CALENDAR | SELINUX_RELABEL | TUI_LANGUAGE | UI_TAG_STYLE | \
		UNENCRYPTED_PUSH | WARN_UNCOVERED_HOME)
		return 0
		;;
		*) ;;
	esac
	return 1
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
	TUI_LANGUAGE) printf 'auto | fr | en' ;;
	CHECKSUMS) printf 'false | random | full' ;;
	UPDATE_CHECK) printf 'notice | off' ;;
	NOTIFY) printf 'failure | always | off' ;;
	ATTR_FAILURES_FATAL | BACKUP_SYSTEM | BACKUP_DATA | EXCLUDE_BUILD_DIRS | EXCLUDE_SIZES | LOG_EXCLUSIONS | SELINUX_RELABEL | REQUIRE_MOUNTPOINT | WARN_UNCOVERED_HOME)
		printf 'true | false'
		;;
	NICENESS) printf 'integer 0-19' ;;
	MIN_FREE) printf 'auto | 10GiB | 500M | 1024' ;;
	CHECKSUM_SAMPLE) printf 'size: 512M | 5G | 0 (all)' ;;
	IONICE_ARGS) printf '"" | -c2 -n7 | -c3' ;;
	SSH_RSYNC_PATH) printf 'remote command, e.g. sudo /usr/bin/rsync' ;;
	KEEP_SYSTEM_LAST | KEEP_SYSTEM_DAILY | KEEP_SYSTEM_WEEKLY | KEEP_SYSTEM_MONTHLY | \
		KEEP_DATA_LAST | KEEP_DATA_DAILY | KEEP_DATA_WEEKLY | KEEP_DATA_MONTHLY | \
		EXCLUDE_DU_TIMEOUT) printf 'integer' ;;
	SCHEDULE_SYSTEM_CALENDAR | SCHEDULE_DATA_CALENDAR | PRUNE_SYSTEM_CALENDAR | \
		PRUNE_DATA_CALENDAR | ARCHIVE_CALENDAR)
		printf 'systemd calendar (e.g. "*-*-* 02:00:00"); empty = no unit'
		;;
	DESTINATION | EXCLUDE_SYSTEM | EXCLUDE_DATA | SSH_PATH | ARCHIVE_DIR | RESTORE_DIR_SYSTEM | RESTORE_DIR_DATA | DATA_ROOT)
		printf 'absolute path'
		;;
	HOST_LABEL) printf 'repository directory name (default: short hostname)' ;;
	DATA_PATHS) printf 'relative paths under DATA_ROOT' ;;
	CAP_ROOTS) printf 'space-separated paths' ;;
	*)
		case ${v} in
		/?*) printf 'path' ;;
		*) printf 'string' ;;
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
	# Arbres de données : la famille data, et elle seule. Le système, lui, n'a
	# pas de source réglable : c'est / par construction.
	# DATA_ROOT est la racine RÉELLE des arbres (un home, un volume de données) ;
	# DATA_PATHS en nomme les entrées, RELATIVES à elle, séparées par des espaces.
	# "." désigne la racine elle-même : c'est le défaut, /home entier.
	CFG[DATA_ROOT]="/home"
	# Nom du répertoire de dépôt sous la destination. Vide = nom court de la
	# machine. Configurable parce qu'une même machine peut avoir DEUX
	# configurations (deux racines de données) : sans étiquette distincte, les
	# deux écriraient dans le même dépôt.
	CFG[HOST_LABEL]=""
	CFG[DATA_PATHS]="."
	CFG[EXCLUDE_DATA]="${BSNG_CONFIG_DIR}/exclude-data.txt"
	CFG[EXCLUDE_SYSTEM]="${BSNG_CONFIG_DIR}/exclude-system.txt"
	CFG[EXCLUDE_BUILD_DIRS]="true"
	CFG[EXCLUDE_DU_TIMEOUT]="120"
	CFG[EXCLUDE_SIZES]="false"
	CFG[CAP_ROOTS]=""             # vide : seuls les emplacements de binaires connus
	CFG[SELINUX_RELABEL]="false"  # restauration : relancer restorecon sur l'arbre restauré
	CFG[LOG_GROUP]="logbkp"       # défaut : journaux lisibles par ce groupe (vide = root:root 600)
	CFG[DEST_TRANSPORT]="mountpoint" # local | mountpoint | ssh
	CFG[SSH_HOST]=""              # user@hôte, requis si DEST_TRANSPORT=ssh
	CFG[SSH_OPTS]=""              # options ssh supplémentaires
	CFG[SSH_PATH]=""              # racine de DESTINATION vue par le serveur
	CFG[SSH_RSYNC_PATH]="sudo rsync"
	CFG[LOG_EXCLUSIONS]="true"
	CFG[BACKUP_SYSTEM]="true"
	CFG[BACKUP_DATA]="true"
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
	CFG[RSYNC_ARGS_SYSTEM]="-HXS"
	CFG[RSYNC_ARGS_DATA]="-H"
	# Rétention PAR FAMILLE : le système est gros et rare, les données petites et
	# fréquentes. Une seule politique pour les deux forçait soit à garder trop de
	# systèmes, soit à jeter des données. Huit clés, quatre par arbre.
	CFG[KEEP_SYSTEM_LAST]="2"
	CFG[KEEP_SYSTEM_DAILY]="0"
	CFG[KEEP_SYSTEM_WEEKLY]="4"
	CFG[KEEP_SYSTEM_MONTHLY]="6"
	CFG[KEEP_DATA_LAST]="3"
	CFG[KEEP_DATA_DAILY]="7"
	CFG[KEEP_DATA_WEEKLY]="4"
	CFG[KEEP_DATA_MONTHLY]="6"
	# Calendriers systemd, un par unité. Distincts par famille : le système est
	# hebdomadaire (gros, peu changeant), les données quotidiennes.
	CFG[SCHEDULE_SYSTEM_CALENDAR]="Sun *-*-* 03:00:00"
	CFG[SCHEDULE_DATA_CALENDAR]="*-*-* 02:00:00"
	CFG[PRUNE_SYSTEM_CALENDAR]="Mon *-*-* 04:00:00"
	CFG[PRUNE_DATA_CALENDAR]="*-*-* 04:30:00"
	# Calendrier du couple archive + push. VIDE = unité non installée : elle
	# suppose ARCHIVE_DIR et RCLONE_REMOTE, et une machine peut n'avoir ni l'un
	# ni l'autre. « Deux fois par mois » s'écrit par exemple `*-*-1,15 04:30`.
	CFG[ARCHIVE_CALENDAR]=""
	CFG[ARCHIVE_DIR]=""
	# Chemin d'un fichier de cles PUBLIQUES (age -R). Vide = pas de chiffrement.
	CFG[AGE_KEY]=""
	CFG[RCLONE_REMOTE]=""
	CFG[RESTORE_DIR_SYSTEM]="/mnt/restore-system"
	CFG[RESTORE_DIR_DATA]="/mnt/restore-data"
	CFG[EMAIL]=""
	CFG[MAIL_COMMAND]="mail"
	# Avertissement « une version est disponible », affiché après le titre de
	# n'importe quelle commande quand le minuteur de vérification a vu plus
	# récent. « off » coupe l'avertissement ET n'installe pas le minuteur.
	CFG[UPDATE_CHECK]="notice"
	# Annonce de fin de run sur le bureau : « failure » (défaut) ne réveille que
	# pour un échec, « always » annonce aussi les runs réussis, « off » se tait.
	# Un timer qui réussit n'apprend rien ; un timer qui échoue en silence, si.
	CFG[NOTIFY]="failure"
	# Ce que fait `push` d'une archive non chiffrée : allow | warn | refuse.
	CFG[UNENCRYPTED_PUSH]="warn"
	CFG[UI_TAG_STYLE]="plain"   # plain | bracket (polices à ligatures)
	# Langue de la TUI SEULEMENT : la CLI, le journal et les pages de manuel
	# restent anglais. « auto » suit LC_ALL / LC_MESSAGES / LANG.
	CFG[TUI_LANGUAGE]="auto"
	# Nommer les comptes de /home que ni le système (qui exclut /home) ni la
	# famille data ne couvrent. Un compte oublié ne se voit nulle part ailleurs.
	CFG[WARN_UNCOVERED_HOME]="true"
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
	# Appelée SANS substitution de commande : l'état des guillemets ne survit
	# pas à un sous-shell. Le texte nettoyé est exposé en global.
	config_strip_comment "${BASH_REMATCH[2]}" >/dev/null
	[[ -z ${CONFIG_OPEN_QUOTE} ]] || return 2
	value=${CONFIG_STRIPPED}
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
	# Résultat exposé en global, pas sur la sortie standard : une valeur vide
	# disparaîtrait dans la substitution de commande (les sauts de ligne de fin
	# sont retirés), et `ARCHIVE_DIR=""` passerait pour une ligne invalide.
	CONFIG_KEY=${key}
	CONFIG_VALUE=${value}
	return 0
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
	CONFIG_OPEN_QUOTE=${quote}
	CONFIG_STRIPPED=$(trim "${out}")
	printf '%s\n' "${CONFIG_STRIPPED}"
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
	# Un choix EXPLICITE sur la ligne de commande ne se migre pas : la règle
	# ci-dessous rattrape une valeur HÉRITÉE d'un fichier, pas une intention.
	# Sans cette garde, `init --transport local` était converti en mountpoint,
	# puis refusé par la vérification du montage — l'option semblait ignorée.
	[[ -z ${OPT_TRANSPORT:-} ]] || return 0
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
	log_warn_row "transport" "DEST_TRANSPORT=local on a mount point: converted to mountpoint (protection against a missing mount)"
	config_set DEST_TRANSPORT mountpoint "${file}" >/dev/null 2>&1 || true
	return 0
}

config_load() {
	local file=${1:-$(config_file_path)}
	local line lineno=0
	CONFIG_ERRORS=()
	config_defaults

	if [[ ! -f ${file} ]]; then
		local hint dir
		dir=$(dirname -- "${file}")
		# Un répertoire 750 root cache le fichier autant qu'il l'interdit : `-f`
		# répond faux, et conseiller `init` enverrait recréer une configuration
		# qui existe déjà. Le diagnostic porte donc sur le répertoire avant de
		# conclure à une absence.
		if [[ -d ${dir} && ! -x ${dir} ]]; then
			_config_fail "configuration directory unreadable: ${dir} (its file may exist: $(_config_read_hint))" || return 1
		fi
		hint=$(_config_seed_hint "${file}")
		_config_fail "configuration file not found: ${file} (run '${hint}')" || return 1
	fi
	if [[ ! -r ${file} ]]; then
		_config_fail "configuration file unreadable: ${file} ($(_config_read_hint))" || return 1
	fi

	_config_alias_init
	while IFS= read -r line || [[ -n ${line} ]]; do
		lineno=$((lineno + 1))
		line=${line%$'\r'}
		[[ ${line} =~ ^[[:space:]]*(#|$) ]] && continue
		local rc=0
		config_split_line "${line}" || rc=$?
		if ((rc == 2)); then
			CONFIG_ERRORS+=("line ${lineno}: unterminated quote in the value: a '#' that follows is then read as data, not as a comment")
			continue
		fi
		if ((rc != 0)); then
			CONFIG_ERRORS+=("line ${lineno}: invalid syntax, expected KEY=\"value\"")
			continue
		fi
		local key=${CONFIG_KEY}
		local value=${CONFIG_VALUE}
		# Clé renommée ou supprimée : refusée, en nommant le remplacement. Le
		# message est collecté comme les autres erreurs de configuration (toutes
		# sont affichées d'un coup) ; il est fatal en mode strict et reste une
		# ligne lisible : ancien nom, nouveau nom, fichier à corriger.
		if [[ -n ${CONFIG_RENAMED[${key}]:-} ]]; then
			CONFIG_ERRORS+=("${key} was renamed ${CONFIG_RENAMED[${key}]}: update this file")
			continue
		fi
		if [[ -n ${CONFIG_REMOVED[${key}]:-} ]]; then
			CONFIG_ERRORS+=("${key} was removed: ${CONFIG_REMOVED[${key}]} (delete this line)")
			continue
		fi
		# Clé obsolète mais sans remplacement : avertir une seule fois par
		# exécution, et sur la sortie d'erreur — 'doctor' charge la
		# configuration deux fois et '--json' exige une sortie machine intacte.
		# UMASK : le dépôt naît fermé (umask 0077 posé par ctx_load), ce n'est
		# plus un réglage ; une valeur permissive ne peut donc plus exposer
		# quoi que ce soit, mais elle mentait, et elle est ignorée en le disant.
		local ignored=""
		case ${key} in
		ARCHIVE_COMPRESS) ignored=" (archives are zstd, always)" ;;
		UMASK) ignored=" (the repository is always created with umask 0077)" ;;
		*) ;;
		esac
		if [[ -n ${ignored} ]]; then
			if ((${_WARNED_IGNORED_KEY:-0} == 0)); then
				_WARNED_IGNORED_KEY=1
				ui_warn_err "deprecated key ignored: ${key}${ignored}"
			fi
			continue
		fi
		if ! config_is_known "${key}"; then
			CONFIG_ERRORS+=("line ${lineno}: unknown key '${key}'")
			continue
		fi
		CFG[${key}]=${value}
	done <"${file}"

	if ((${#CONFIG_ERRORS[@]} > 0)); then
		local msg
		for msg in "${CONFIG_ERRORS[@]}"; do
			ui_err "${file}: ${msg}"
		done
		_config_fail "invalid configuration ($(plural "${#CONFIG_ERRORS[@]}" error))." || return 1
	fi

	# les chemins d'exclusion par défaut suivent le répertoire de conf
	local dir
	dir=$(dirname -- "${file}")
	if [[ -z ${CFG[EXCLUDE_DATA]} ]]; then CFG[EXCLUDE_DATA]="${dir}/exclude-data.txt"; fi
	if [[ -z ${CFG[EXCLUDE_SYSTEM]} ]]; then CFG[EXCLUDE_SYSTEM]="${dir}/exclude-system.txt"; fi

	# En --user, rien ne vient de /etc : le gabarit livré y ancre les listes
	# d'exclusion, et une configuration recopiée d'une installation système les
	# garde telles quelles. Les réancrer sur le centre évite un run de compte qui
	# lit silencieusement les listes du root.
	if user_mode_on; then
		local key value
		for key in "${!CFG[@]}"; do
			value=${CFG[${key}]}
			case ${value} in
			/etc/backupsystemNG/*)
				CFG[${key}]="${BSNG_CONFIG_DIR}/${value#/etc/backupsystemNG/}"
				;;
			*) ;;
			esac
		done
	fi

	# clé obsolète : acceptée pour ne pas casser une configuration existante
	if [[ -n ${CFG[REQUIRE_MOUNTPOINT]:-} ]] && ((${_WARNED_DEPRECATED:-0} == 0)); then
		_WARNED_DEPRECATED=1
		log_warn_row "config" "REQUIRE_MOUNTPOINT is deprecated and ignored: the filesystem fingerprint recorded by 'init' replaces it."
	fi
	# Migration des valeurs obsolètes, sur le fichier réel uniquement : une copie
	# de travail de « init » ne doit pas provoquer d'écriture.
	if [[ ${file} == "$(config_file_path)" || ${file} == "${OPT_CONFIG:-}" ]]; then
		config_migrate_transport "${file}"
	fi
	return 0
}

# --- arbres de données ------------------------------------------------------
# DATA_ROOT est le chemin ABSOLU de la racine des données ; DATA_PATHS en nomme
# les entrées, RELATIVES. "." désigne la racine elle-même.
#
# Les chemins rendus ici sont LEXICAUX : la validation a déjà prouvé que chaque
# entrée existe et reste sous la racine, et un lien symbolique doit être copié
# sous SON nom (celui que rsync voit), pas sous la cible qu'il désigne.
data_root_path() {
	local root=${CFG[DATA_ROOT]:-}
	printf '%s\n' "${root%/}"
}

# La racine telle qu'elle a du SENS à l'intérieur d'une machine : c'est elle
# qu'on écrit dans meta/root.conf et qu'on réutilise pour replacer les données
# dans un système restauré. En production, c'est DATA_ROOT. Le harnais de test
# sauvegarde un faux home (un répertoire temporaire) qui n'a aucun sens dans une
# image restaurée : BSNG_DATA_ROOT_AS lui permet de déclarer la racine logique,
# comme BSNG_SYSTEM_SOURCE le fait pour /. Réservé à BSNG_TESTING=1.
data_root_recorded() {
	local root
	if [[ ${BSNG_TESTING:-0} == 1 && -n ${BSNG_DATA_ROOT_AS:-} ]]; then
		root=${BSNG_DATA_ROOT_AS}
	else
		root=$(data_root_path)
	fi
	printf '%s\n' "${root%/}"
}

# Écriture canonique d'une entrée : le préfixe « ./ » et les « / » de fin sont
# FACULTATIFS. « alice », « ./alice » et « alice/ » désignent le même
# chemin, et « . » seul désigne la racine. Aucune forme n'est exigée, aucune
# n'est refusée : seule la forme canonique sert à résoudre, à comparer et à
# nommer l'arbre dans le snapshot.
data_entry_norm() {
	local rel=$1
	while [[ ${rel} == "./"* ]]; do
		rel=${rel#./}
	done
	rel=${rel//\/\//\/}
	while [[ ${rel} == *"/./"* ]]; do
		rel=${rel//\/.\//\/}
	done
	while [[ ${rel} == */ ]]; do
		rel=${rel%/}
	done
	printf '%s\n' "${rel:-.}"
}

data_entry_abs() {
	local root rel
	root=$(data_root_path)
	rel=$(data_entry_norm "$1")
	if [[ ${rel} == "." ]]; then
		printf '%s\n' "${root}"
	else
		printf '%s/%s\n' "${root}" "${rel}"
	fi
}

# Chemin d'une entrée ABSOLUE relativement à DATA_ROOT ; "." si c'est la racine.
# Rend 1 quand le chemin est HORS de DATA_ROOT : aucun arbre ne lui correspond,
# et inventer « data/tmp/x » pour « /tmp/x » rangerait la sauvegarde n'importe où.
data_entry_rel() {
	local abs=$1 root
	root=$(data_root_path)
	if [[ -n ${root} && ${abs} == "${root}" ]]; then
		printf '.\n'
	elif [[ -n ${root} && ${abs} == "${root}/"* ]]; then
		printf '%s\n' "${abs#"${root}/"}"
	else
		return 1
	fi
}

# Répertoire du snapshot pour un arbre absolu : data/ quand l'entrée est la
# racine, data/<rel> sinon. Le chemin relatif est la seule chose qui compte :
# /home en dur dans le dépôt rendait deux DATA_ROOT incompatibles.
data_tree_rel() {
	local rel
	rel=$(data_entry_rel "$1") || return 1
	if [[ ${rel} == "." ]]; then
		printf 'data\n'
	else
		printf 'data/%s\n' "${rel%/}"
	fi
}

# data_paths_check_sources — les entrées EXISTENT-elles vraiment ?
#
# Faits du disque, contrôlés au moment d'écrire ou de lire la famille data, jamais
# au chargement : un volume débranché ne doit pas empêcher d'inventorier, de
# vérifier ou d'élaguer des sauvegardes déjà écrites. Une ligne par problème,
# chacune nommant l'entrée ; code 1 s'il y en a.
data_paths_check_sources() {
	local root root_real e norm abs real
	local -a entries=()
	local -i bad=0 i=0
	root=$(data_root_path)
	if [[ ! -d ${root} ]]; then
		printf 'DATA_ROOT does not exist: %s\n' "${root}"
		return 1
	fi
	root_real=$(realpath -e -- "${root}" 2>/dev/null) || root_real=${root}
	read -r -a entries <<<"${CFG[DATA_PATHS]:-}"
	for ((i = 0; i < ${#entries[@]}; i++)); do
		e=${entries[i]}
		[[ -n ${e} ]] || continue
		norm=$(data_entry_norm "${e}")
		abs=$(data_entry_abs "${norm}")
		if [[ ! -e ${abs} ]]; then
			printf "DATA_PATHS entry '%s' does not exist under DATA_ROOT (%s)%s\n" \
				"${e}" "${root}" "$(_data_paths_space_hint "${root}" "${i}" "${entries[@]}")"
			bad=1
			continue
		fi
		real=$(realpath -e -- "${abs}" 2>/dev/null) || real=${abs}
		if [[ ${real} != "${root_real}" && ${real} != "${root_real}/"* ]]; then
			printf "DATA_PATHS entry '%s' resolves outside DATA_ROOT (%s): %s\n" \
				"${e}" "${root}" "${real}"
			bad=1
		fi
	done
	return "${bad}"
}

# Une entrée de DATA_PATHS couvre-t-elle PATH (chemin absolu) ?
data_covers() {
	local abs=$1 src
	while IFS= read -r src; do
		[[ -n ${src} ]] || continue
		[[ ${abs} == "${src}" || ${abs} == "${src}/"* ]] && return 0
	done < <(config_sources)
	return 1
}

# Validation de DATA_PATHS relativement à ROOT. Une ligne par entrée fautive,
# chacune nommant l'entrée : « chemin invalide » ne dit pas laquelle corriger.
_data_paths_errors() {
	local root=$1
	local raw=${CFG[DATA_PATHS]:-}
	local -a entries=()
	local -a resolved=()
	local e norm real abs
	if [[ -z ${raw} ]]; then
		# Deux lignes : le fait, puis la sortie. Une liste vide n'est pas « pas
		# de données » — elle serait découverte à la restauration, quand il est
		# trop tard.
		printf 'DATA_PATHS is empty: nothing to back up.\nuse "." to cover all of DATA_ROOT (%s), or set BACKUP_DATA=false to skip the data family.\n' "${root}"
		return 0
	fi
	read -r -a entries <<<"${raw}"
	local -i i=0 j=0 n=0
	n=${#entries[@]}
	for ((i = 0; i < n; i++)); do
		e=${entries[i]}
		[[ -n ${e} ]] || continue
		# « ./ » et « / » final sont facultatifs : la forme canonique porte le
		# contrôle, le message nomme ce qui a été écrit.
		norm=$(data_entry_norm "${e}")
		if [[ ${e} == /* ]]; then
			printf "DATA_PATHS entry '%s' must be relative to DATA_ROOT (%s): absolute paths are refused\n" "${e}" "${root}"
			continue
		fi
		if [[ /${norm}/ == */../* ]]; then
			printf "DATA_PATHS entry '%s' must not contain '..'\n" "${e}"
			continue
		fi
		resolved+=("${norm}")
	done
	# Deux entrées dont l'une contient l'autre stockeraient le même arbre deux
	# fois. "." contient tout, y compris lui-même.
	n=${#resolved[@]}
	for ((i = 0; i < n; i++)); do
		for ((j = i + 1; j < n; j++)); do
			if [[ ${resolved[i]} == "." || ${resolved[j]} == "." ||
				${resolved[j]} == "${resolved[i]}/"* || ${resolved[i]} == "${resolved[j]}/"* ]]; then
				printf "DATA_PATHS entries '%s' and '%s' overlap: one contains the other, so the same tree would be stored twice\n" \
					"${resolved[i]}" "${resolved[j]}"
			fi
		done
	done
	return 0
}

# DATA_PATHS ne sait pas porter une espace : « Mes Documents » devient deux
# entrées, dont aucune n'existe. Le refus doit le dire — mais seulement quand
# la réunion des mots voisins EST un répertoire : l'annoncer à chaque entrée
# absente d'une liste à plusieurs entrées ferait chercher une espace partout.
_data_paths_space_hint() {
	local root=$1 idx=$2
	shift 2
	local -a parts=("$@")
	local joined=${parts[idx]} k
	for ((k = idx + 1; k < ${#parts[@]}; k++)); do
		joined+=" ${parts[k]}"
		if [[ -e ${root}/${joined} ]]; then
			printf " (a folder name containing a space cannot be expressed here: '%s' is a directory — entries are space-separated, name its parent instead)" "${joined}"
			return 0
		fi
	done
	return 0
}

# Validations sémantiques. $1 = "strict" (défaut) ou "relaxed".
config_validate() {
	local mode=${1:-strict}
	local -a errs=()
	local key value

	key=DESTINATION
	value=${CFG[${key}]:-}
	if [[ ${CFG[DEST_TRANSPORT]:-} == ssh ]]; then
		# En transport ssh, DESTINATION n'existe pas : la seule racine est celle
		# que voit le serveur, donc SSH_PATH. Ce qui reste de DESTINATION dans le
		# fichier est ignoré — et son absence n'est pas une erreur.
		# SSH_PATH vide, en revanche, n'a AUCUN sens : sans lui il n'y a pas de
		# destination. On refuse plutôt que de retomber sur « même chemin », qui
		# supposait un montage local que ce mode n'a plus.
		if [[ -z ${CFG[SSH_PATH]:-} ]]; then
			errs+=("SSH_PATH is empty: with the ssh transport it names the destination (DESTINATION is ignored)")
		elif ! is_abs "${CFG[SSH_PATH]}"; then
			# Relatif, la racine des aides serveur serait interprétée depuis leur
			# répertoire courant : le confinement ne veut plus rien dire.
			errs+=("SSH_PATH must be an absolute path: ${CFG[SSH_PATH]}")
		elif [[ ${CFG[SSH_PATH]} == "/" ]]; then
			# « / » désactive le confinement : bsng-rmtree retire le « / » final
			# (racine vide, motif « /* » qui accepte tout) et bsng-lock échoue sur
			# un realpath vide. Refusé ici, donc jamais écrit sur le serveur.
			errs+=("SSH_PATH cannot be the root /: it confines the server helpers (bsng-lock, bsng-verify, bsng-rmtree)")
		elif [[ /${CFG[SSH_PATH]}/ == */./* || /${CFG[SSH_PATH]}/ == */../* ||
			${CFG[SSH_PATH]} == *[[:space:]]* || ${CFG[SSH_PATH]} == *"'"* ]]; then
			# Ces formes passent is_abs mais meurent plus loin, une fois par nuit :
			# bsng-lock refuse tout composant « . » ou « .. » (code 4) et dest_rsh
			# recolle les arguments par des espaces, sans quoting — une espace ou
			# une apostrophe coupe donc l'argv distant. Mieux vaut refuser ici, où
			# le message peut dire quoi mettre.
			errs+=("SSH_PATH must be a plain absolute path (no '.' or '..' component, no space, no quote): ${CFG[SSH_PATH]}")
		fi
	elif [[ -z ${value} ]]; then
		errs+=("${key} is empty (destination path required)")
	elif ! is_abs "${value}"; then
		errs+=("${key} must be an absolute path: ${value}")
	elif [[ ${value} == "/" ]]; then
		errs+=("${key} cannot be the root /")
	fi

	if ! parse_bytes "${CFG[CHECKSUM_SAMPLE]:-512M}" >/dev/null 2>&1; then
		errs+=("CHECKSUM_SAMPLE is not a readable size: ${CFG[CHECKSUM_SAMPLE]:-}")
	fi

	# CHECKSUMS n'est pas un booléen : false | random | full. « true » reste
	# accepté et vaut full (configuration antérieure).
	case ${CFG[CHECKSUMS]:-false} in
	false | non | no | n | 0) CFG[CHECKSUMS]=false ;;
	random | partiel | partial) CFG[CHECKSUMS]=random ;;
	full | true | oui | yes | y | 1) CFG[CHECKSUMS]=full ;;
	*) errs+=("CHECKSUMS must be false, random or full: ${CFG[CHECKSUMS]:-}") ;;
	esac

	for key in ATTR_FAILURES_FATAL BACKUP_SYSTEM BACKUP_DATA SELINUX_RELABEL WARN_UNCOVERED_HOME; do
		value=${CFG[${key}]:-}
		if ! is_true "${value}" && ! [[ ${value,,} == "false" || ${value,,} == "non" || ${value,,} == "n" || ${value,,} == "no" || ${value,,} == "off" || ${value} == 0 ]]; then
			errs+=("${key} must be true or false: ${value}")
		fi
	done

	case ${CFG[UI_TAG_STYLE]:-plain} in
	plain | bracket) ;;
	*) errs+=("UI_TAG_STYLE must be plain or bracket: ${CFG[UI_TAG_STYLE]}") ;;
	esac

	# Une langue sans catalogue refuserait tous les textes au dernier moment ;
	# mieux vaut le dire au chargement, avec les langues réellement livrées.
	case ${CFG[TUI_LANGUAGE]:-auto} in
	auto | fr | en) ;;
	*) errs+=("TUI_LANGUAGE must be auto, fr or en: ${CFG[TUI_LANGUAGE]}") ;;
	esac

	case ${CFG[DEST_TRANSPORT]:-mountpoint} in
	local | mountpoint) ;;
	ssh)
		if [[ -z ${CFG[SSH_HOST]:-} ]]; then
			errs+=("SSH_HOST is required when DEST_TRANSPORT=ssh (e.g. backup@nas.lan)")
		fi
		if [[ -z ${CFG[SSH_RSYNC_PATH]:-} ]]; then
			errs+=("SSH_RSYNC_PATH cannot be empty")
		fi
		;;
	*)
		errs+=("DEST_TRANSPORT must be local, mountpoint or ssh: ${CFG[DEST_TRANSPORT]}")
		;;
	esac

	key=MIN_FREE
	value=${CFG[${key}]:-}
	if [[ ${value} != "auto" ]] && ! parse_bytes "${value}" >/dev/null; then
		errs+=("${key} invalid (e.g. 10GiB, 500M): ${value}")
	fi

	key=CAP_ROOTS
	value=${CFG[${key}]:-}
	if [[ -n ${value} ]]; then
		local caproot
		for caproot in ${value}; do
			if ! is_abs "${caproot}"; then
				errs+=("${key} expects absolute paths: ${caproot}")
			elif [[ ! -d ${caproot} ]]; then
				errs+=("${key} names a missing directory: ${caproot}")
			fi
		done
	fi

	key=LOG_GROUP
	value=${CFG[${key}]:-}
	if [[ -n ${value} ]]; then
		# Un groupe inexistant ferait un chgrp raté en silence : on refuse la
		# configuration plutôt que promettre un accès qui n'arrive pas. Mais
		# SEULEMENT en root : un compte ordinaire ne peut pas créer de groupe,
		# donc le refus ne lui donne aucun remède — et il frappait toute
		# configuration minimale dès que `init` n'avait pas tourné (suite de
		# tests et machine neuve comprises, le défaut valant « logbkp »).
		if ((EUID == 0)) && ! getent group "${value}" >/dev/null 2>&1; then
			errs+=("${key} names an unknown group: ${value} (as root, 'backupsystem init' creates it; otherwise: sudo groupadd ${value})")
		fi
	fi

	key=NICENESS
	value=${CFG[${key}]:-}
	if [[ ! ${value} =~ ^[0-9]+$ ]] || ((value > 19)); then
		errs+=("${key} must be an integer between 0 and 19: ${value}")
	fi

	for key in KEEP_SYSTEM_LAST KEEP_SYSTEM_DAILY KEEP_SYSTEM_WEEKLY KEEP_SYSTEM_MONTHLY \
		KEEP_DATA_LAST KEEP_DATA_DAILY KEEP_DATA_WEEKLY KEEP_DATA_MONTHLY; do
		value=${CFG[${key}]:-}
		if [[ ! ${value} =~ ^[0-9]+$ ]]; then
			errs+=("${key} must be a positive integer: ${value}")
		fi
	done
	# Un calendrier VIDE est une intention, pas une faute : « ne pas installer ce
	# timer » (report, archive, une machine qui ne fait que recevoir). `schedule
	# install` n'écrit alors aucune unité pour ce travail, et retire celle qui
	# existerait. Les expressions non vides, elles, sont vérifiées par
	# systemd-analyze au moment de l'installation.

	# HOST_LABEL ne nomme QUE le répertoire du dépôt : il doit rester un seul
	# composant de chemin, sinon il écrirait ailleurs que dans la destination.
	key=HOST_LABEL
	value=${CFG[HOST_LABEL]:-}
	if [[ -n ${value} ]]; then
		if [[ ${value} == "." || ${value} == ".." || ${value} == */* || ${value} == *" "* ||
			! ${value} =~ ^[A-Za-z0-9._-]{1,64}$ ]]; then
			errs+=("${key} must be a single path component ([A-Za-z0-9._-], 64 max): ${value}")
		fi
	fi

	# DATA_ROOT : racine absolue des arbres de données, qui existe, et jamais
	# "/" — la racine entière n'est pas une famille de données, et l'exclure du
	# système viderait la sauvegarde système.
	key=DATA_ROOT
	value=${CFG[${key}]:-}
	if [[ -z ${value} ]]; then
		errs+=("${key} is empty (absolute path to the data trees root, e.g. /home)")
	elif ! is_abs "${value}"; then
		errs+=("${key} must be an absolute path: ${value}")
	elif [[ ${value} == "/" ]]; then
		errs+=("${key} cannot be the root / (name the tree that holds the data, e.g. /home)")
	fi
	# Son EXISTENCE n'est pas vérifiée ici : c'est un fait du disque, pas du
	# fichier. Un volume débranché ferait sinon échouer list, verify et prune —
	# l'inventaire et le nettoyage des sauvegardes — au motif qu'une SOURCE est
	# absente. Le contrôle a lieu au moment d'écrire ou de lire la famille data
	# (data_paths_check_sources).

	# DATA_PATHS : entrées RELATIVES à DATA_ROOT. Chaque refus nomme l'entrée.
	# Sans famille data (BACKUP_DATA=false), la liste n'est ni utilisée ni
	# validée : c'est la sortie que le message de liste vide propose.
	local -a dperrs=()
	if is_true "${CFG[BACKUP_DATA]:-true}"; then
		mapfile -t dperrs < <(_data_paths_errors "${CFG[DATA_ROOT]:-}")
		if ((${#dperrs[@]} > 0)); then
			errs+=("${dperrs[@]}")
		fi
	fi
	# Une entrée ne peut pas être validée sans sa racine : le dire une fois,
	# plutôt que de faire croire que les entrées sont bonnes.

	for key in EXCLUDE_DATA EXCLUDE_SYSTEM ARCHIVE_DIR RESTORE_DIR_SYSTEM RESTORE_DIR_DATA; do
		value=${CFG[${key}]:-}
		if [[ -n ${value} ]] && ! is_abs "${value}"; then
			errs+=("${key} must be an absolute path: ${value}")
		fi
	done

	# Un booléen mal orthographié « éteindrait » silencieusement un réglage.
	for key in EXCLUDE_BUILD_DIRS EXCLUDE_SIZES LOG_EXCLUSIONS; do
		value=${CFG[${key}]:-}
		case ${value,,} in
		1 | y | yes | oui | true | on | 0 | n | no | non | false | off) ;;
		*) errs+=("${key} must be a boolean (true/false): ${value}") ;;
		esac
	done

	key=RCLONE_REMOTE
	value=${CFG[${key}]:-}
	if [[ -n ${value} && ! ${value} =~ ^[A-Za-z0-9._-]+: ]]; then
		errs+=("${key} must look like 'remote:path': ${value}")
	fi

	key=UNENCRYPTED_PUSH
	value=${CFG[${key}]:-}
	case ${value} in
	allow | warn | refuse) ;;
	*) errs+=("${key} must be allow, warn or refuse (got: ${value})") ;;
	esac

	key=AGE_KEY
	value=${CFG[${key}]:-}
	if [[ -n ${value} ]]; then
		if [[ ${value} != /* ]]; then
			errs+=("${key} must be an absolute path to a public key file: ${value}")
		elif [[ ! -r ${value} ]]; then
			errs+=("${key} is not readable: ${value}")
		elif grep -qE 'PRIVATE KEY|AGE-SECRET-KEY' -- "${value}" 2>/dev/null; then
			# Une cle privee dans la configuration d'un poste qui prend la
			# sauvegarde est un secret a la portee de tout lecteur du fichier :
			# age n'en veut pas la pour chiffrer, et le refus le dit.
			errs+=("${key} names a PRIVATE key: give the PUBLIC one (age -R); the private key stays where you restore")
		fi
	fi

	key=MAIL_COMMAND
	value=${CFG[${key}]:-}
	# Des arguments sont permis (« bsng-mail », « msmtp -a backup ») : la valeur
	# est découpée en mots au moment de l'envoi. On refuse seulement ce qui ne
	# peut pas être une commande : vide ou commençant par une option.
	if [[ -n ${value} && ${value} == -* ]]; then
		errs+=("${key} must start with a command name: ${value}")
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
		die "${EX_CONFIG}" "invalid configuration ($(plural "${#errs[@]}" error))."
	fi
	return 0
}

# Réécrit une clé en préservant les commentaires et l'ordre du fichier.
# $4 = "novalidate" : le semis d'un fichier neuf (options de `config edit`)
# n'a pas à rejouer la validation complète du gabarit, qui peut tenir à un
# fait de la machine (groupe LOG_GROUP absent tant qu'`init` n'a pas tourné).
config_set() {
	local key=$1 value=$2
	local file=${3:-$(config_file_path)}
	local validate=${4:-}
	config_key_refuse_alias "${key}"
	config_is_known "${key}" || die "${EX_USAGE}" "unknown key: ${key}"
	if [[ -f ${file} ]]; then
		:
	else
		local hint dir
		dir=$(dirname -- "${file}")
		# Même piège que dans `config_load` : un répertoire 750 root fait
		# répondre faux à `-f` alors que le fichier est là.
		if [[ -d ${dir} && ! -x ${dir} ]]; then
			die "${EX_CONFIG}" "configuration directory unreadable: ${dir} (its file may exist: $(_config_read_hint))"
		fi
		hint=$(_config_seed_hint "${file}")
		die "${EX_CONFIG}" "configuration file not found: ${file} (run '${hint}')"
	fi
	# le format du fichier ne permet pas d'échapper ces caractères
	if [[ ${value} == *'"'* || ${value} == *$'\n'* ]]; then
		die "${EX_USAGE}" "value refused (quote or newline): ${value}"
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
	if [[ ${validate} != novalidate ]]; then
		local why
		why=$(
			config_load "${tmp}" >/dev/null 2>&1 || {
				printf 'configuration unreadable after writing\n'
				exit 0
			}
			config_validate 2>&1
		) || true
		if [[ -n ${why} ]]; then
			rm -f -- "${tmp}"
			die "${EX_USAGE}" "value refused for ${key}=${value}: ${why}"
		fi
	fi
	mv -f -- "${tmp}" "${file}"
	return 0
}

config_sources() {
	local raw=${CFG[DATA_PATHS]:-}
	local -a rels=() uniq=()
	local rel abs
	read -r -a rels <<<"${raw}"
	for rel in "${rels[@]}"; do
		[[ -n ${rel} ]] || continue
		abs=$(data_entry_abs "${rel}")
		in_array "${abs}" "${uniq[@]}" || uniq+=("${abs}")
	done
	((${#uniq[@]} > 0)) || return 0
	printf '%s\n' "${uniq[@]}"
}

# Chemin de l'arbre dans le snapshot pour un chemin ABSOLU de la famille data :
# data/ pour la racine elle-même, data/<rel> sinon. Le chemin est RELATIF à
# DATA_ROOT : c'est lui, et lui seul, qui nomme l'arbre dans le dépôt.
source_rel() {
	data_tree_rel "$1"
}
