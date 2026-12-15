# shellcheck enable=all
# shellcheck shell=bash
# SC2034 : les OPT_KEEP_SYSTEM_* et OPT_KEEP_DATA_* de ce fichier sont LUES —
# cmd_prune.sh:353 construit leur nom à l'exécution (`opt="OPT_KEEP_${famu}_${classu}"`
# puis `${!opt}`). ShellCheck ne suit pas une variable nommée par une chaîne,
# même avec -a, et chaque option s'affecte deux fois (forme `--x=v` et forme
# `--x v`) : seize directives de ligne pour un seul fait vérifiable. La
# tolérance vaut donc pour le fichier, et pour lui seul.
# shellcheck disable=SC2034
#
# Interface en ligne de commande : parsing, aide, dispatch.

CMD=""
declare -a ARGS=()

# Extrait la valeur d'une option qui prend un argument.
_need_value() {
	local opt=$1 remaining=$2
	if ((remaining < 2)); then
		die "${EX_USAGE}" "option ${opt} needs an argument."
	fi
}

parse_args() {
	declare -a _only=()
	local _only_given=0
	OPT_HELP=0
	OPT_VERSION=0
	OPT_DRY_RUN=0
	OPT_APPLY=0
	OPT_YES=0
	OPT_QUIET=0
	OPT_VERBOSE=0
	OPT_JSON=0
	OPT_NO_COLOR=0
	OPT_PROGRESS=0
	OPT_DELETE=0
	OPT_FORCE=0
	OPT_SKIP_EXISTING=0
	OPT_NO_ENCRYPT=0
	OPT_IN_PLACE=0
	OPT_MKDIR=0
	OPT_STRICT=0
	OPT_REINIT=0
	OPT_CONFIG=""
	OPT_CONFIG_DIR_SET=0
	OPT_TAG=""
	OPT_SNAPSHOT="latest"
	# 1 quand --snapshot a été DONNÉ : « latest » est aussi la valeur par défaut,
	# et les commandes qui agissent sur une référence ne peuvent pas confondre
	# « pas de référence » avec « la dernière ».
	OPT_SNAPSHOT_SET=0
	OPT_PART="all"
	# 1 quand --part a été DONNÉ : c'est lui qui choisit l'arbre (system|data)
	# en lecture ; la valeur par défaut « all » ne choisit rien.
	OPT_PART_SET=0
	OPT_SOURCE=""
	OPT_TO=""
	OPT_SHELL=""
	OPT_CHROOT=0
	OPT_GO_SNAPSHOT=0
	OPT_LAYOUT="auto"
	OPT_LAYOUT_MAP=""
	# delete backups --older-than AGE : âge minimal d'un snapshot pour partir.
	# OPT_OLDER_THAN_SET sépare « pas d'âge » de « 0 » (qui ne veut rien dire).
	OPT_OLDER_THAN=""
	OPT_OLDER_THAN_SET=0
	# delete logs --keep N : rotation, les N journaux les plus récents restent.
	# Même paire que --older-than : « pas donné » et « 0 » (tout supprimer) ne
	# veulent pas dire la même chose.
	OPT_KEEP=""
	OPT_KEEP_SET=0
	OPT_ONLY=""
	OPT_OUTPUT=""
	OPT_ARCHIVE=""
	OPT_REMOTE=""
	# `archive --test FILE` : décompresse une archive dans ~/.cache/testbsng pour
	# prouver qu'elle se restaure ; `--key FILE` nomme la clé privée age d'une
	# archive chiffrée. Vides : les commandes ordinaires ne les lisent pas.
	OPT_ARCHIVE_TEST=""
	OPT_ARCHIVE_KEY=""
	# Rétention par famille : quatre compteurs par arbre. Vides = la
	# configuration décide ; renseignés, ils écrasent la clé de la famille.
	OPT_KEEP_SYSTEM_LAST=""
	OPT_KEEP_SYSTEM_DAILY=""
	OPT_KEEP_SYSTEM_WEEKLY=""
	OPT_KEEP_SYSTEM_MONTHLY=""
	OPT_KEEP_DATA_LAST=""
	OPT_KEEP_DATA_DAILY=""
	OPT_KEEP_DATA_WEEKLY=""
	OPT_KEEP_DATA_MONTHLY=""
	OPT_DESTINATION=""
	OPT_TRANSPORT=""
	# Ce que `init` a besoin de poser pour un dépôt ssh : les deux clés que la
	# validation exige. Les accepter en option évite l'amorçage en deux temps
	# (une configuration locale provisoire, puis des `config set`).
	OPT_SSH_HOST=""
	OPT_SSH_PATH=""
	# --user : le mode « le compte sauvegarde son home », sans root. Explicitement
	# demandé, jamais déduit de l'uid (voir lib/user.sh).
	OPT_USER=0
	OPT_BREAK_LOCK=0
	OPT_DAILY="02:00"
	# 1 quand --daily a été DONNÉ. Sans ce drapeau, la valeur par défaut 02:00
	# écraserait silencieusement les calendriers de la configuration (le système
	# est hebdomadaire par défaut) : « non donné » n'est pas « 02:00 ».
	OPT_DAILY_SET=0
	OPT_CALENDAR=""
	OPT_PRUNE_CALENDAR=""
	OPT_ARCHIVE_CALENDAR=""
	OPT_RANDOM_DELAY="15m"
	OPT_SCHEDULE_BACKEND="auto"
	OPT_NO_PRUNE=0
	OPT_NO_ARCHIVE=0
	# --timer : les unités que `schedule remove` doit retirer. Vide = tout, comme
	# avant ; répétable, et comparée à la liste blanche de la configuration.
	OPT_TIMERS=()
	OPT_NO_CAPABILITIES=0
	OPT_NO_ENABLE=0
	OPT_NO_SYSTEMCTL=0
	OPT_UNIT_DIR=${BSNG_UNIT_DIR:-/etc/systemd/system}
	# --unit-dir posé à la main, ou BSNG_UNIT_DIR : le mode --user ne remplace
	# alors pas le répertoire par celui des unités du compte.
	OPT_UNIT_DIR_SET=0
	[[ -n ${BSNG_UNIT_DIR:-} ]] && OPT_UNIT_DIR_SET=1
	OPT_CHECKSUMS=0
	OPT_HEALTH=0
	OPT_SAMPLE_ARG=""
	OPT_ASCII=0

	local -a pos=()
	local arg
	while (($# > 0)); do
		arg=$1
		case ${arg} in
		--)
			shift
			pos+=("$@")
			break
			;;
		-h | --help)
			OPT_HELP=1
			shift
			;;
		-V | --version)
			OPT_VERSION=1
			shift
			;;
		-n | --dry-run)
			OPT_DRY_RUN=1
			shift
			;;
		# Réservé à `update` : ailleurs, « vérifier » ne veut rien dire, et un
		# drapeau avalé en silence ferait croire à un contrôle.
		--check)
			OPT_CHECK=1
			shift
			;;
		# `server-setup` agit par défaut ; le drapeau existe pour que la forme
		# documentée « server-setup --apply » soit acceptée au lieu d'être
		# refusée en usage (2) — elle l'était, et la commande ne pouvait donc
		# jamais s'installer comme l'aide le disait.
		--apply)
			OPT_APPLY=1
			shift
			;;
		-y | --yes)
			OPT_YES=1
			shift
			;;
		-q | --quiet)
			OPT_QUIET=1
			shift
			;;
		-v | --verbose)
			OPT_VERBOSE=1
			shift
			;;
		--json)
			OPT_JSON=1
			shift
			;;
		--no-color)
			OPT_NO_COLOR=1
			shift
			;;
		--ascii)
			OPT_ASCII=1
			shift
			;;
		--progress)
			OPT_PROGRESS=1
			shift
			;;
		--delete)
			OPT_DELETE=1
			shift
			;;
		--skip-existing)
			OPT_SKIP_EXISTING=1
			shift
			;;
		--force)
			OPT_FORCE=1
			shift
			;;
		--no-encrypt)
			# Drapeau, pas option de configuration : il contredit pour UNE
			# archive la politique écrite dans AGE_KEY, donc il se voit et ne
			# survit pas au run.
			OPT_NO_ENCRYPT=1
			shift
			;;
		--break-lock)
			# Compteur, pas drapeau : deux occurrences valent confirmation
			# explicite quand le détenteur est encore vivant (voir lib/dest.sh).
			OPT_BREAK_LOCK=$((OPT_BREAK_LOCK + 1))
			shift
			;;
		--go-snapshot)
			# backup : ouvrir le snapshot à la fin d'un run RÉUSSI. Un shell
			# reste un geste demandé, jamais un effet de bord d'une sauvegarde.
			OPT_GO_SNAPSHOT=1
			shift
			;;
		--in-place)
			OPT_IN_PLACE=1
			shift
			;;
		--no-capabilities)
			OPT_NO_CAPABILITIES=1
			shift
			;;
		--mkdir)
			OPT_MKDIR=1
			shift
			;;
		--strict)
			OPT_STRICT=1
			shift
			;;
		--reinit)
			OPT_REINIT=1
			shift
			;;
		--user)
			OPT_USER=1
			shift
			;;
		--no-prune)
			OPT_NO_PRUNE=1
			shift
			;;
		--no-archive)
			OPT_NO_ARCHIVE=1
			shift
			;;
		--no-enable)
			OPT_NO_ENABLE=1
			shift
			;;
		--no-systemctl)
			OPT_NO_SYSTEMCTL=1
			shift
			;;
		--daily=*)
			OPT_DAILY=${arg#*=}
			OPT_DAILY_SET=1
			shift
			;;
		--daily)
			_need_value "${arg}" "$#"
			OPT_DAILY=$2
			OPT_DAILY_SET=1
			shift 2
			;;
		--calendar=*)
			OPT_CALENDAR=${arg#*=}
			shift
			;;
		--calendar)
			_need_value "${arg}" "$#"
			OPT_CALENDAR=$2
			shift 2
			;;
		--prune-calendar=*)
			OPT_PRUNE_CALENDAR=${arg#*=}
			shift
			;;
		--prune-calendar)
			_need_value "${arg}" "$#"
			OPT_PRUNE_CALENDAR=$2
			shift 2
			;;
		# Quatre calendriers NOMMÉS, un par travail et par famille. Une valeur
		# VIDE est une réponse : « pas de minuterie pour ce travail » — c'est la
		# même convention que la configuration, où une clé vide n'installe rien.
		# Sans eux, la TUI ne pouvait pas exprimer « je n'en veux pas » quand le
		# fichier, lui, en portait un.
		--backup-calendar-system=* | --backup-calendar-data=* | \
			--prune-calendar-system=* | --prune-calendar-data=*)
			local _what=${arg%%=*} _val=${arg#*=}
			case ${_what} in
			--backup-calendar-system) OPT_BACKUP_SYSTEM_CALENDAR=${_val} OPT_BACKUP_SYSTEM_CALENDAR_SET=1 ;;
			--backup-calendar-data) OPT_BACKUP_DATA_CALENDAR=${_val} OPT_BACKUP_DATA_CALENDAR_SET=1 ;;
			--prune-calendar-system) OPT_PRUNE_SYSTEM_CALENDAR=${_val} OPT_PRUNE_SYSTEM_CALENDAR_SET=1 ;;
			--prune-calendar-data) OPT_PRUNE_DATA_CALENDAR=${_val} OPT_PRUNE_DATA_CALENDAR_SET=1 ;;
			*) ;;
			esac
			shift
			;;
		--backup-calendar-system | --backup-calendar-data | --prune-calendar-system | --prune-calendar-data)
			_need_value "${arg}" "$#"
			case ${arg} in
			--backup-calendar-system) OPT_BACKUP_SYSTEM_CALENDAR=$2 OPT_BACKUP_SYSTEM_CALENDAR_SET=1 ;;
			--backup-calendar-data) OPT_BACKUP_DATA_CALENDAR=$2 OPT_BACKUP_DATA_CALENDAR_SET=1 ;;
			--prune-calendar-system) OPT_PRUNE_SYSTEM_CALENDAR=$2 OPT_PRUNE_SYSTEM_CALENDAR_SET=1 ;;
			--prune-calendar-data) OPT_PRUNE_DATA_CALENDAR=$2 OPT_PRUNE_DATA_CALENDAR_SET=1 ;;
			*) ;;
			esac
			shift 2
			;;
		--archive-calendar=*)
			OPT_ARCHIVE_CALENDAR=${arg#*=}
			shift
			;;
		--archive-calendar)
			_need_value "${arg}" "$#"
			OPT_ARCHIVE_CALENDAR=$2
			shift 2
			;;
		--random-delay=*)
			OPT_RANDOM_DELAY=${arg#*=}
			shift
			;;
		--random-delay)
			_need_value "${arg}" "$#"
			OPT_RANDOM_DELAY=$2
			shift 2
			;;
		--backend=*)
			OPT_SCHEDULE_BACKEND=${arg#*=}
			shift
			;;
		--backend)
			_need_value "${arg}" "$#"
			OPT_SCHEDULE_BACKEND=$2
			shift 2
			;;
		--unit-dir=*)
			OPT_UNIT_DIR=${arg#*=}
			OPT_UNIT_DIR_SET=1
			shift
			;;
		--unit-dir)
			_need_value "${arg}" "$#"
			OPT_UNIT_DIR=$2
			OPT_UNIT_DIR_SET=1
			shift 2
			;;
		--checksums)
			OPT_CHECKSUMS=1
			shift
			;;
		--health)
			# verify : contrôle de lisibilité seulement (structure + lecture).
			# Le nom dit ce qu'il fait ; l'intégrité est le mode par défaut.
			OPT_HEALTH=1
			shift
			;;
		--sample=*)
			OPT_SAMPLE_ARG=${arg#*=}
			shift
			;;
		--sample)
			_need_value "${arg}" "$#"
			OPT_SAMPLE_ARG=$2
			shift 2
			;;
		-c | --config)
			_need_value "${arg}" "$#"
			OPT_CONFIG=$2
			shift 2
			;;
		--config=*)
			OPT_CONFIG=${arg#*=}
			shift
			;;
		--config-dir=*)
			BSNG_CONFIG_DIR=${arg#*=}
			BSNG_CONFIG_FILE=${BSNG_CONFIG_DIR}/backupsystemNG.conf
			OPT_CONFIG_DIR_SET=1
			shift
			;;
		--config-dir)
			_need_value "${arg}" "$#"
			BSNG_CONFIG_DIR=$2
			BSNG_CONFIG_FILE=${BSNG_CONFIG_DIR}/backupsystemNG.conf
			OPT_CONFIG_DIR_SET=1
			shift 2
			;;
		--destination=*)
			OPT_DESTINATION=${arg#*=}
			shift
			;;
		--destination)
			_need_value "${arg}" "$#"
			OPT_DESTINATION=$2
			shift 2
			;;
		--transport)
			_need_value "${arg}" "$#"
			OPT_TRANSPORT=$2
			shift 2
			;;
		--ssh-host=*)
			OPT_SSH_HOST=${arg#*=}
			shift
			;;
		--ssh-host)
			_need_value "${arg}" "$#"
			OPT_SSH_HOST=$2
			shift 2
			;;
		--ssh-path=*)
			OPT_SSH_PATH=${arg#*=}
			shift
			;;
		--ssh-path)
			_need_value "${arg}" "$#"
			OPT_SSH_PATH=$2
			shift 2
			;;
		--only=*)
			_only+=("${arg#*=}")
			_only_given=1
			shift
			;;
		--only)
			_need_value "${arg}" "$#"
			_only+=("$2")
			_only_given=1
			shift 2
			;;
		--tag=*)
			OPT_TAG=${arg#*=}
			shift
			;;
		--tag)
			_need_value "${arg}" "$#"
			OPT_TAG=$2
			shift 2
			;;
		--timer=*)
			OPT_TIMERS+=("${arg#*=}")
			shift
			;;
		--timer)
			_need_value "${arg}" "$#"
			OPT_TIMERS+=("$2")
			shift 2
			;;
		--snapshot=*)
			OPT_SNAPSHOT=${arg#*=}
			OPT_SNAPSHOT_SET=1
			shift
			;;
		--snapshot)
			_need_value "${arg}" "$#"
			OPT_SNAPSHOT=$2
			OPT_SNAPSHOT_SET=1
			shift 2
			;;
		--part=*)
			OPT_PART=${arg#*=}
			OPT_PART_SET=1
			shift
			;;
		--part)
			_need_value "${arg}" "$#"
			OPT_PART=$2
			OPT_PART_SET=1
			shift 2
			;;
		--source=*)
			OPT_SOURCE=${arg#*=}
			shift
			;;
		--source)
			_need_value "${arg}" "$#"
			OPT_SOURCE=$2
			shift 2
			;;
		--to=*)
			OPT_TO=${arg#*=}
			shift
			;;
		--layout-map=*)
			OPT_LAYOUT_MAP=${arg#*=}
			shift
			;;
		--keep=*)
			OPT_KEEP=${arg#*=}
			OPT_KEEP_SET=1
			shift
			;;
		--keep)
			_need_value "${arg}" "$#"
			OPT_KEEP=$2
			OPT_KEEP_SET=1
			shift 2
			;;
		--older-than=*)
			OPT_OLDER_THAN=${arg#*=}
			OPT_OLDER_THAN_SET=1
			shift
			;;
		--older-than)
			_need_value "${arg}" "$#"
			OPT_OLDER_THAN=$2
			OPT_OLDER_THAN_SET=1
			shift 2
			;;
		--layout-map)
			_need_value "${arg}" "$#"
			OPT_LAYOUT_MAP=$2
			shift 2
			;;
		--layout=*)
			OPT_LAYOUT=${arg#*=}
			shift
			;;
		--layout)
			_need_value "${arg}" "$#"
			OPT_LAYOUT=$2
			shift 2
			;;
		--chroot)
			# restore : restaurer puis entrer dans l'arbre restauré
			OPT_CHROOT=1
			shift
			;;
		--shell)
			_need_value "${arg}" "$#"
			OPT_SHELL=$2
			shift 2
			;;
		--to)
			_need_value "${arg}" "$#"
			OPT_TO=$2
			shift 2
			;;
		--output=*)
			OPT_OUTPUT=${arg#*=}
			shift
			;;
		--output)
			_need_value "${arg}" "$#"
			OPT_OUTPUT=$2
			shift 2
			;;
		--archive=*)
			OPT_ARCHIVE=${arg#*=}
			shift
			;;
		--archive)
			_need_value "${arg}" "$#"
			OPT_ARCHIVE=$2
			shift 2
			;;
		--test=*)
			OPT_ARCHIVE_TEST=${arg#*=}
			shift
			;;
		--test)
			_need_value "${arg}" "$#"
			OPT_ARCHIVE_TEST=$2
			shift 2
			;;
		--key=*)
			OPT_ARCHIVE_KEY=${arg#*=}
			shift
			;;
		--key)
			_need_value "${arg}" "$#"
			OPT_ARCHIVE_KEY=$2
			shift 2
			;;
		--remote=*)
			OPT_REMOTE=${arg#*=}
			shift
			;;
		--remote)
			_need_value "${arg}" "$#"
			OPT_REMOTE=$2
			shift 2
			;;
		--keep-system-last=*)
			OPT_KEEP_SYSTEM_LAST=${arg#*=}
			shift
			;;
		--keep-system-last)
			_need_value "${arg}" "$#"
			OPT_KEEP_SYSTEM_LAST=$2
			shift 2
			;;
		--keep-system-daily=*)
			OPT_KEEP_SYSTEM_DAILY=${arg#*=}
			shift
			;;
		--keep-system-daily)
			_need_value "${arg}" "$#"
			OPT_KEEP_SYSTEM_DAILY=$2
			shift 2
			;;
		--keep-system-weekly=*)
			OPT_KEEP_SYSTEM_WEEKLY=${arg#*=}
			shift
			;;
		--keep-system-weekly)
			_need_value "${arg}" "$#"
			OPT_KEEP_SYSTEM_WEEKLY=$2
			shift 2
			;;
		--keep-system-monthly=*)
			OPT_KEEP_SYSTEM_MONTHLY=${arg#*=}
			shift
			;;
		--keep-system-monthly)
			_need_value "${arg}" "$#"
			OPT_KEEP_SYSTEM_MONTHLY=$2
			shift 2
			;;
		--keep-data-last=*)
			OPT_KEEP_DATA_LAST=${arg#*=}
			shift
			;;
		--keep-data-last)
			_need_value "${arg}" "$#"
			OPT_KEEP_DATA_LAST=$2
			shift 2
			;;
		--keep-data-daily=*)
			OPT_KEEP_DATA_DAILY=${arg#*=}
			shift
			;;
		--keep-data-daily)
			_need_value "${arg}" "$#"
			OPT_KEEP_DATA_DAILY=$2
			shift 2
			;;
		--keep-data-weekly=*)
			OPT_KEEP_DATA_WEEKLY=${arg#*=}
			shift
			;;
		--keep-data-weekly)
			_need_value "${arg}" "$#"
			OPT_KEEP_DATA_WEEKLY=$2
			shift 2
			;;
		--keep-data-monthly=*)
			OPT_KEEP_DATA_MONTHLY=${arg#*=}
			shift
			;;
		--keep-data-monthly)
			_need_value "${arg}" "$#"
			OPT_KEEP_DATA_MONTHLY=$2
			shift 2
			;;
		# Les quatre anciens compteurs sont REFUSÉS, jamais pris pour la
		# politique des deux familles : une valeur unique ne dit pas laquelle
		# des deux elle prétend régler, et l'appliquer aux deux reproduirait le
		# défaut que la v3 corrige. Le refus nomme la paire.
		--keep-last | --keep-last=*)
			die "${EX_USAGE}" "--keep-last was split per family: use --keep-system-last and --keep-data-last."
			;;
		--keep-daily | --keep-daily=*)
			die "${EX_USAGE}" "--keep-daily was split per family: use --keep-system-daily and --keep-data-daily."
			;;
		--keep-weekly | --keep-weekly=*)
			die "${EX_USAGE}" "--keep-weekly was split per family: use --keep-system-weekly and --keep-data-weekly."
			;;
		--keep-monthly | --keep-monthly=*)
			die "${EX_USAGE}" "--keep-monthly was split per family: use --keep-system-monthly and --keep-data-monthly."
			;;
		-*)
			# Cas fréquent et muet : une VALEUR qui commence par '-', comme des
			# options rsync. Le message doit dire la sortie, pas seulement l'erreur.
			if ((${#pos[@]} >= 3)) && [[ ${pos[0]} == config && ${pos[1]} == set ]]; then
				die "${EX_USAGE}" "value for ${pos[2]} refused: it starts with '-'. Put -- before it: ${BSNG_APP} config set -- ${pos[2]} \"…\""
			fi
			die "${EX_USAGE}" "unknown option: ${arg} (see --help; the old CLI options were removed, migrate to the current commands)"
			;;
		*)
			pos+=("${arg}")
			shift
			;;
		esac
	done

	CMD=${pos[0]:-help}
	if ((${#pos[@]} > 1)); then
		ARGS=("${pos[@]:1}")
	else
		ARGS=()
	fi

	# --config FILE sans --config-dir : le répertoire de configuration est
	# celui du fichier (gabarits, exclusions, logs y sont cohérents).
	if [[ -n ${OPT_CONFIG} && ${OPT_CONFIG_DIR_SET} == 0 ]]; then
		BSNG_CONFIG_DIR=$(dirname -- "${OPT_CONFIG}")
		BSNG_CONFIG_FILE=${OPT_CONFIG}
	fi

	# `backup --help` vaut `backup help` : le drapeau garde la commande s'il y en a
	# une (elle est déjà analysée à ce stade), sinon c'est la page générale.
	if ((OPT_HELP != 0)); then
		if [[ -n ${CMD:-} && ${CMD} != help ]]; then
			USAGE_HELP_FOR=${CMD}
		fi
		CMD=help
	fi
	if ((OPT_VERSION != 0)); then
		CMD=version
	fi

	# --only : répétable, séparé par des virgules ou des espaces.
	# - backup : la ou les familles à écrire (system, data)
	# - restore : un seul chemin relatif au snapshot
	if ((${#_only[@]} > 0)); then
		local raw
		raw=$(printf '%s ' "${_only[@]}")
		OPT_ONLY_RAW=${raw% }
	else
		OPT_ONLY_RAW=""
	fi
	if ((_only_given != 0)) && [[ -z ${OPT_ONLY_RAW} ]]; then
		die "${EX_USAGE}" "--only needs at least one family (system, data)."
	fi
	case ${OPT_LAYOUT} in
	auto | smart | flat) ;;
	*) die "${EX_USAGE}" "--layout: auto, smart or flat (got: ${OPT_LAYOUT})" ;;
	esac

	# --layout-map '/boot=/dev/sdb1,/home=/dev/sdc1' : l'opérateur désigne les
	# périphériques, l'outil ne devine plus. Chaque entrée est vérifiée tout de
	# suite : une faute de frappe doit se voir avant la restauration, pas pendant.
	if [[ -n ${OPT_LAYOUT_MAP} ]]; then
		local _pair _mp _dev
		local IFS=,
		for _pair in ${OPT_LAYOUT_MAP}; do
			_mp=${_pair%%=*}
			_dev=${_pair#*=}
			if [[ -z ${_mp} || -z ${_dev} || ${_mp} == "${_pair}" ]]; then
				die "${EX_USAGE}" "--layout-map: expected « /point=/dev/device » (got: ${_pair})"
			fi
			[[ ${_mp} == /* ]] || _mp="/${_mp}"
			if [[ ! -e ${_dev} ]]; then
				die "${EX_PREFLIGHT}" "--layout-map: ${_dev} does not exist"
			fi
			_LAYOUT_MAP["${_mp}"]=${_dev}
		done
		unset IFS
	fi

	# OPT_PARTS vide = « pas de --only » : les interrupteurs de la
	# configuration décident alors des familles écrites.
	OPT_PARTS=""
	OPT_ONLY=""
	# --sample a deux emplois voisins : N fichiers à copier (backup) ou N sommes
	# à contrôler (verify). Ailleurs il ne s'applique pas — l'accepter en silence
	# laisserait croire à un run réduit.
	if [[ -n ${OPT_SAMPLE_ARG:-} ]]; then
		case ${CMD} in
		backup)
			# 0 n'a pas de sens ici (aucun fichier), contrairement à verify où
			# il veut dire « toutes les sommes ».
			if [[ ! ${OPT_SAMPLE_ARG} =~ ^[0-9]+$ ]] || ((10#${OPT_SAMPLE_ARG} == 0)); then
				die "${EX_USAGE}" "--sample expects a positive integer (backup: files per tree, each under 10 MiB): '${OPT_SAMPLE_ARG}'."
			fi
			# Un instantané d'essai doit pouvoir être VÉRIFIÉ : sans empreintes,
			# `verify` refuse (« has no checksums ») et le test des transports
			# s'arrête là. Dix fichiers, le calcul est gratuit.
			OPT_CHECKSUMS=1
			;;
		verify) ;;
		*)
			die "${EX_USAGE}" "--sample applies to backup (N files per tree, each under 10 MiB) and verify (N checksums)."
			;;
		esac
	fi

	# --timer nomme des unités à retirer : seul `schedule remove` en fait quelque
	# chose (son propre dispatcher refuse les autres actions). L'accepter ailleurs
	# en silence ferait croire à un retrait ciblé qui n'a pas eu lieu — même
	# piège que --only hors de backup/prune.
	if ((${#OPT_TIMERS[@]} > 0)) && [[ ${CMD} != schedule ]]; then
		die "${EX_USAGE}" "--timer applies to 'schedule remove' (it names the units to remove)."
	fi
	# --test et --key ne vivent que sous `archive --test FILE [--key FILE]` : les
	# accepter ailleurs ferait croire à un essai qui n'a pas eu lieu.
	if [[ -n ${OPT_ARCHIVE_TEST:-} ]] && [[ ${CMD} != archive ]]; then
		die "${EX_USAGE}" "--test applies to 'archive --test FILE' (decompresses an archive into ~/.cache/testbsng)."
	fi
	if [[ -n ${OPT_ARCHIVE_KEY:-} ]]; then
		if [[ ${CMD} != archive ]]; then
			die "${EX_USAGE}" "--key applies to 'archive --test FILE --key FILE' (age private key of an encrypted archive)."
		fi
		if [[ -z ${OPT_ARCHIVE_TEST:-} ]]; then
			die "${EX_USAGE}" "--key is read only with --test: 'archive --test FILE --key FILE'."
		fi
	fi
	case ${CMD} in
	backup)
		# --part ne se lit pas ici : la sauvegarde ÉCRIT des arbres, elle n'en
		# lit pas un. L'accepter en silence laissait croire que le filtre
		# s'appliquait — mesuré : `backup --part system` a écrit les DEUX arbres.
		if ((${OPT_PART_SET:-0} != 0)); then
			die "${EX_USAGE}" "--part selects the tree to READ (verify, list, restore, archive, push, delete); to write a single tree, use --only system|data."
		fi
		if [[ -n ${OPT_ONLY_RAW} ]]; then
			# Jamais dans une substitution de commande : un `die` n'y tuerait
			# que le sous-shell, et l'appelant continuerait avec une liste vide
			# (exit 1 au lieu du code d'usage 2).
			normalize_only "${OPT_ONLY_RAW}"
		fi
		;;
	prune)
		# Même piège que pour `backup` : --part se lit, --only s'écrit.
		if ((${OPT_PART_SET:-0} != 0)); then
			die "${EX_USAGE}" "--part selects the tree to READ (verify, list, restore, archive, push, delete); to prune a single tree, use --only system|data."
		fi
		# `prune --only data` n'élague qu'un arbre. La validation est la même
		# que pour backup : une famille inconnue est une erreur d'usage, pas un
		# silence qui laisserait croire qu'un arbre a été élagué.
		if [[ -n ${OPT_ONLY_RAW} ]]; then
			normalize_only "${OPT_ONLY_RAW}"
		fi
		;;
	restore)
		OPT_ONLY=${OPT_ONLY_RAW}
		;;
	*)
		# Réciproque : --only ne concerne que les commandes qui ÉCRIVENT des
		# arbres. Ailleurs il était accepté puis ignoré, même piège.
		if [[ -n ${OPT_ONLY_RAW:-} ]]; then
			die "${EX_USAGE}" "--only applies to backup and prune (which write trees); to read one tree, use --part system|data."
		fi
		;;
	esac
}

# Normalise et valide les familles demandées par --only : system, data.
# Résultat dans OPT_PARTS (variable globale : un échec doit arrêter le
# processus, pas un sous-shell).
#
# « all » n'est plus une partie : un run sans --only écrit les deux familles,
# c'est donc l'absence du drapeau qui dit « tout ». « meta » n'en est pas une
# non plus : les métadonnées accompagnent toujours la famille qu'elles
# décrivent. Les deux cas sont des erreurs d'usage qui nomment le remplacement,
# jamais des synonymes silencieux.
normalize_only() {
	local raw=$1
	raw=${raw//,/ }
	local -a items=()
	read -r -a items <<<"${raw}"
	local -a out=()
	local item
	for item in "${items[@]}"; do
		case ${item} in
		system | data) out+=("${item}") ;;
		all) die "${EX_USAGE}" "--only all was removed: omit --only to write both families (system and data)." ;;
		full) die "${EX_USAGE}" "--only full was renamed: the part is called system (use --only system)." ;;
		specific) die "${EX_USAGE}" "--only specific was renamed: the part is called data (use --only data)." ;;
		meta) die "${EX_USAGE}" "--only meta was removed: metadata is not a part, it is always collected with its family." ;;
		'') ;;
		*) die "${EX_USAGE}" "unknown family: ${item} (expected: system, data)" ;;
		esac
	done
	# dédoublonne en conservant l'ordre
	local -a uniq=()
	for item in "${out[@]}"; do
		in_array "${item}" "${uniq[@]}" || uniq+=("${item}")
	done
	if ((${#uniq[@]} == 0)); then
		die "${EX_USAGE}" "no family selected (expected: system, data)."
	fi
	OPT_PARTS="${uniq[*]}"
}

# Marqueur de section, INVISIBLE par défaut : il ne sert qu'à découper la sortie
# de `usage_main` pour `backupsystem <commande> help`. Écrit ici plutôt que deviné
# après coup dans le texte : reconnaître un en-tête à sa casse ou à ses couleurs
# serait un pari sur le contenu des paragraphes.
_usage_marker() {
	if [[ -n ${USAGE_CAPTURE:-} ]]; then
		printf '\001%s\n' "$1"
	fi
	return 0
}

# Ligne d'aide à deux colonnes : «  <colonne 1>  <suite> », la première rembourrée
# à la largeur demandée. Le rembourrage est CALCULÉ : écrit à la main, il dérive
# d'un cran dès qu'un nom s'allonge (server-setup, 12 caractères, avait une seule
# espace devant sa description et se lisait « server-setupprepare »).
# Les couleurs sont posées AUTOUR du nom déjà rembourré : une séquence
# d'échappement compterait en octets dans « %-*s » et casserait la colonne.
_help() {
	local w=$1 name=$2 text=$3 pad
	pad=$((w - ${#name}))
	((pad < 0)) && pad=0
	printf '  %s%s%s%*s  %s%s%s\n' "${C_BOLD}${C_BLUE}" "${name}" "${C_RESET}" \
		"${pad}" '' "${C_DIM}" "${text}" "${C_RESET}"
}

# Ligne de continuation d'un bloc d'aide : même retrait, colonne 1 vide.
_help_cont() {
	printf '  %*s  %s%s%s\n' "$1" '' "${C_DIM}" "$2" "${C_RESET}"
}

# Options d'un verbe, précédées et suivies de DEUX espaces (le séparateur de
# découpe : « --only FAMILY » doit rester d'un bloc au repli). Ce résumé est
# EXTRAIT de `backupsystem <verbe> help` — un cas vérifie que tout nom cité ici
# y figure, dans les deux sens : la table ne peut pas dériver de l'aide.
_verb_options() {
	case $1 in
	init) printf '%s' '--destination DIR  --transport MODE  --ssh-host USER@HOST  --ssh-path DIR  --reinit' ;;
	backup) printf '%s' '--only FAMILY  --tag NAME  --sample N  --checksums  --break-lock  --go-snapshot' ;;
	restore) printf '%s' '--snapshot REF  --part PART  --source DIR  --chroot  --layout-map=LIST  --layout=MODE  --to DIR  --only PATH  --mkdir  --in-place  --no-capabilities' ;;
	list) printf '%s' '--snapshot REF  --part TREE  --json' ;;
	prune) printf '%s' '--only FAMILY  --keep-system-last N  --keep-system-daily N  --keep-system-weekly N  --keep-system-monthly N  --keep-data-last N  --keep-data-daily N  --keep-data-weekly N  --keep-data-monthly N' ;;
	archive) printf '%s' '--snapshot REF  --part PART  --output DIR  --no-encrypt  --skip-existing  --test FILE  --key FILE' ;;
	push) printf '%s' '--snapshot REF  --part PART  --output DIR  --remote REMOTE  --archive FILE' ;;
	delete) printf '%s' '--part TREE  --older-than AGE  --keep N' ;;
	verify) printf '%s' '--snapshot REF  --part PART  --health  --sample N' ;;
	chroot) printf '%s' '--shell PATH  --force' ;;
	schedule) printf '%s' '--backend systemd|cron|auto  --backup-calendar-system EXPR  --backup-calendar-data EXPR  --prune-calendar-system EXPR  --prune-calendar-data EXPR  --daily HH:MM  --calendar EXPR  --prune-calendar EXPR  --archive-calendar EXPR  --random-delay SPAN  --no-prune  --no-archive  --no-enable  --no-systemctl  --timer NAME  --unit-dir DIR' ;;
	update) printf '%s' '--check' ;;
	*) printf '%s' '' ;;
	esac
}

# Ligne d'options, sous son verbe : même retrait que la description, et une
# couleur À PART (verbes en bleu, descriptions en gris, options en vert) pour que
# l'œil sépare les trois colonnes. Repli à 100 colonnes, entre deux options.
_help_opts() {
	local w=$1 text=$2
	[[ -n ${text} ]] || return 0
	local -a parts=()
	IFS=$'\x1f' read -r -a parts <<<"${text//  /$'\x1f'}"
	printf '  %*s  %s' "${w}" '' "${C_GREEN}"
	local -i largeur=$((2 + w + 2)) ligne=0
	local part sep
	for part in "${parts[@]}"; do
		sep=''
		((ligne == 0)) || sep='  '
		if ((ligne > 0 && largeur + ${#part} + 2 > 100)); then
			printf '\n  %*s  ' "${w}" ''
			largeur=$((2 + w + 2))
			ligne=0
			sep=''
		fi
		printf '%s%s' "${sep}" "${part}"
		largeur=$((largeur + ${#part} + 2))
		ligne=$((ligne + 1))
	done
	printf '%s\n' "${C_RESET}"
}

usage_main() {
	_usage_marker PREAMBLE
	cat <<EOF
${BSNG_APP} ${BSNG_VERSION} — system backups with rsync snapshots
EOF
	_usage_marker USAGE
	cat <<EOF

${C_BOLD}USAGE${C_RESET}
  backupsystem <command> [options]
  backupsystem <command> help      # that command's options only
EOF
	_usage_marker COMMANDS
	cat <<EOF

${C_BOLD}COMMANDS${C_RESET}
EOF
	local w=12
	_help "${w}" init "initialise the configuration and the destination"
	_help_opts "${w}" "$(_verb_options init)"
	_help "${w}" backup "create a snapshot (system, data, each with its metadata)"
	_help_opts "${w}" "$(_verb_options backup)"
	_help "${w}" restore "restore a snapshot into a directory"
	_help_opts "${w}" "$(_verb_options restore)"
	_help "${w}" list "list snapshots, parts or files"
	_help_opts "${w}" "$(_verb_options list)"
	_help "${w}" prune "apply the retention policy"
	_help_opts "${w}" "$(_verb_options prune)"
	_help "${w}" archive "create a tar.zst archive of a snapshot"
	_help_cont "${w}" "without --part: one archive per tree"
	_help_opts "${w}" "$(_verb_options archive)"
	_help "${w}" push "send an archive to an rclone remote"
	_help_cont "${w}" "without --archive: that snapshot's archives, one per tree"
	_help_opts "${w}" "$(_verb_options push)"
	_help "${w}" delete "delete backups, store, logs or configuration"
	_help_cont "${w}" "'delete backups REF' one snapshot, 'all' every snapshot"
	_help_cont "${w}" "(the repository name is typed back; --yes is not enough)"
	_help_cont "${w}" "'store' erases the repository itself, keeping the configuration file"
	_help_opts "${w}" "$(_verb_options delete)"

	_help "${w}" verify "check a snapshot's integrity (SHA-256 checksums)"
	_help_opts "${w}" "$(_verb_options verify)"
	_help "${w}" chroot "enter a restored system (--to DIR) to repair it"
	_help_opts "${w}" "$(_verb_options chroot)"
	_help "${w}" schedule "generate and install the systemd timers (system-wide, root)"
	_help_opts "${w}" "$(_verb_options schedule)"
	_help "${w}" server-setup "prepare the ssh server (helpers + sudoers, one sudo prompt)"
	_help "${w}" doctor "check the installation and the destination"
	_help "${w}" config "show / check / change the configuration (help <key>: type and values)"
	_help "${w}" tui "interactive interface (Gum, Nerd Font glyphs)"
	_help "${w}" update "check for a newer release, and install it"
	_help_cont "${w}" "--check only compares (the timer runs this); installing asks"
	_help_cont "${w}" "never touches /etc: the configuration is yours"
	_help "${w}" version "print the version"
	_help "${w}" help "print this help"

	_usage_marker GLOBAL-OPTIONS
	cat <<EOF

${C_BOLD}GLOBAL OPTIONS${C_RESET}
EOF
	w=17
	_help "${w}" "-c, --config FILE" "configuration file"
	_help "${w}" "--config-dir DIR" "configuration directory (default /etc/backupsystemNG)"
	_help "${w}" "-n, --dry-run" "change nothing"
	_help "${w}" "-y, --yes" "answer yes to confirmations"
	_help "${w}" "-q, --quiet" "one line: the run's conclusion (journalctl keeps it)"
	_help "${w}" "-v, --verbose" "detailed output"
	_help "${w}" "--json" "JSON output (list, doctor; verify; prune with --dry-run)"
	_help "${w}" "--no-color" "disable colours"
	_help "${w}" "--ascii" "ASCII icons instead of Nerd Font glyphs (TUI)"
	_help "${w}" "--progress" "rsync progress (terminal only)"
	_help "${w}" "--apply" "really install on the server (server-setup; this is the"
	_help_cont "${w}" "default without --dry-run)"
	_help "${w}" "--user" "the calling account's own home, without root: the"
	_help_cont "${w}" "configuration comes from ~/.config/backupsystemNG,"
	_help_cont "${w}" "the data family is implied, and the repository stays"
	_help_cont "${w}" "the account's (init, config, backup, list, verify,"
	_help_cont "${w}" "archive, delete, prune, restore, schedule, doctor,"
	_help_cont "${w}" "update, tui)"

	_usage_marker BACKUP
	cat <<EOF

${C_BOLD}BACKUP${C_RESET}
EOF
	# 13 : « --only FAMILY » est la plus longue ; une largeur plus courte
	# déborderait et décalerait sa description d'une colonne (mesuré).
	w=13
	_help "${w}" "--only FAMILY" "family to write: system or data (omit it for both;"
	_help_cont "${w}" "a run without --only writes two snapshots)"
	_help "${w}" "--tag NAME" "readable suffix appended to the snapshot identifier"
	_help_cont "${w}" "(under --user, the tag USERDATA is appended after it)"
	_help "${w}" "--sample N" "TEST snapshot: only N files per tree, drawn at random, each"
	_help "${w}" "" "under 10 MiB (adds the 'sample' tag and full checksums, so"
	_help "${w}" "" "verify has something to read back)"
	_help "${w}" "--checksums" "force a FULL SHA-256 read of this run's trees"
	_help_cont "${w}" "(overrides CHECKSUMS, even when it says random)"
	_help_cont "${w}" "(same as CHECKSUMS=full; over ssh, computed on the server)"
	_help "${w}" "--break-lock" "clear a lock left behind by an interrupted run (see below)"
	_help "${w}" "--go-snapshot" "after a successful run, open a shell in the snapshot"

	_usage_marker DATA-FAMILY
	cat <<EOF

${C_BOLD}DATA FAMILY${C_RESET}
  The system part excludes /home and every DATA_PATHS entry; the data part
  copies them. Defaults, which back up the whole of /home and nothing else:
    DATA_ROOT="/home"  absolute root of the data trees (must exist, never /)
    DATA_PATHS="."     entries relative to DATA_ROOT, space-separated;
                       "." is DATA_ROOT itself. "./x" and "x/" mean "x".
  The system part and the data part therefore never copy the same tree, and
  accounts of /home that no entry covers are named (WARN_UNCOVERED_HOME=false
  silences it). See 'config help DATA_ROOT' and 'config help DATA_PATHS'.
EOF
	_usage_marker LOCK
	cat <<EOF

${C_BOLD}LOCK${C_RESET}
  One run at a time per repository. With the ssh transport the lock is a
  directory created on the server: it does not clear itself, unlike a flock. It
  is therefore cleared automatically in exactly one case — the holder is on THIS
  machine and its pid is gone — and refused otherwise, naming the host, the pid
  and the time. --break-lock clears it without deleting anything else: use it
  only when no backup can be running (run killed, machine rebooted).
EOF
	_usage_marker VERIFICATION
	cat <<EOF

${C_BOLD}VERIFICATION${C_RESET}
  verify compares the snapshot to its checksums: this is an INTEGRITY check.
  Without checksums it refuses (exit code 4) and names the remedies. --health is
  the light check: it reads structure and readability only.
  --snapshot all walks EVERY snapshot of the repository (both trees, or the one
  named by --part), newest first, and ends with a summary line: 'verify all
  12 snapshots · 11 verified, 1 failed · 3m12s'. A snapshot without checksums
  is named and skipped there — it does not stop the walk — and the run exits 10
  only if a snapshot really failed or could not be read.

EOF
	w=14
	_help "${w}" "--snapshot REF" "latest (default), exact identifier, unique prefix,"
	_help_cont "${w}" "or 'all' to walk every snapshot of the repository"
	_help "${w}" "--part PART" "which tree to read: system or data (required when the"
	_help_cont "${w}" "identifier exists in both trees); for 'delete backups',"
	_help_cont "${w}" "omitting it removes the snapshot from BOTH trees"
	_help "${w}" "--health" "structure + readability only (no checksums)"
	_help "${w}" "--sample N" "with --health: number of regular files read (the draw is"
	_help_cont "${w}" "made on the server, at most 32 MiB pulled); with checksums:"
	_help_cont "${w}" "number of checksums verified (0 = all)"

	_usage_marker CHROOT
	cat <<EOF

${C_BOLD}CHROOT${C_RESET}
EOF
	w=15
	_help "${w}" "chroot --to DIR" "open a shell INSIDE the restored system, with /proc, /sys,"
	_help_cont "${w}" "/dev and /dev/pts mounted for the session."
	_help "${w}" "--shell PATH" "interpreter to run (default /bin/bash, otherwise /bin/sh)"
	_help "${w}" "--force" "enter even when filesystems are already mounted under DIR"
	_help_cont "${w}" "(they will not be unmounted on exit)"

	_usage_marker INITIALISATION
	cat <<EOF

${C_BOLD}INITIALISATION${C_RESET}
  Writes the configuration file -- /etc/backupsystemNG/backupsystemNG.conf by
  default, --config or --config-dir elsewhere -- creates the destination when
  it does not exist, and records the volume's fingerprint: the reference later
  runs compare against, so an unmounted or swapped disk is noticed before
  anything is written to it.
EOF
	w=20
	_help "${w}" "--destination DIR" "where the backups go; written to the configuration"
	_help_cont "${w}" "file as DESTINATION"
	_help "${w}" "--transport MODE" "how that path is reached; written as DEST_TRANSPORT"
	_help_cont "${w}" "in the configuration file; without the option it is"
	_help_cont "${w}" "left as it is."
	_help "${w}" "  mountpoint" "default. The path must sit on a mounted volume: an"
	_help_cont "${w}" "unmounted disk is refused, so a backup never lands"
	_help_cont "${w}" "silently on the system disk"
	_help "${w}" "  local" "an ordinary directory on this machine, mounted or not"
	_help_cont "${w}" "(a second internal disk, for instance)"
	_help "${w}" "  ssh" "the path is on a server: nothing is mounted here,"
	_help_cont "${w}" "rsync runs over ssh. Give the account and the"
	_help_cont "${w}" "root in the same command with --ssh-host and"
	_help_cont "${w}" "--ssh-path"
	_help "${w}" "--ssh-host USER@HOST" "the account and server holding the repository;"
	_help_cont "${w}" "written as SSH_HOST"
	_help "${w}" "--ssh-path DIR" "the repository root as the SERVER sees it, not"
	_help_cont "${w}" "a local path; written as SSH_PATH. With"
	_help_cont "${w}" "--transport ssh it is the destination:"
	_help_cont "${w}" "DESTINATION and any local mount are ignored"
	_help "${w}" "--reinit" "record the volume's fingerprint again, in"
	_help_cont "${w}" "<destination>/.backupsystem/identity.json — the disk was"
	_help_cont "${w}" "replaced or reformatted. Nothing is written to the"
	_help_cont "${w}" "configuration file"

	_usage_marker RESTORE
	cat <<EOF

${C_BOLD}RESTORE${C_RESET}
EOF
	w=17
	_help "${w}" "--snapshot REF" "latest (default), exact identifier or unique prefix"
	_help "${w}" "--part PART" "system, data or all. system reads the system tree, data"
	_help_cont "${w}" "the data tree; all restores both trees (one snapshot of"
	_help_cont "${w}" "each, same identifier). Without --part, both trees are"
	_help_cont "${w}" "restored."
	_help "${w}" "--source DIR" "with --part data: restore ONLY this recorded entry,"
	_help_cont "${w}" "given absolute (/home/alice) or relative to DATA_ROOT"
	_help_cont "${w}" "(alice). Without it, every recorded entry is restored."
	_help "${w}" "--chroot" "after a successful restore, enter the restored system tree"
	_help_cont "${w}" "(a shell inside the system, to repair it)"
	_help "${w}" "--layout-map=LIST" "impose the device of one or more mountpoints:"
	_help_cont "${w}" "\"/boot=/dev/sdb1,/home=/dev/sdc1\". Used when the"
	_help_cont "${w}" "snapshot's fstab names a UUID that no longer exists"
	_help_cont "${w}" "(partition recreated, disk replaced) and several"
	_help_cont "${w}" "partitions would fit: this settles the ambiguity"
	_help_cont "${w}" "instead of guessing. Each device must exist now; it"
	_help_cont "${w}" "fixes what the layout report says and what gets"
	_help_cont "${w}" "mounted, never the data written."
	_help "${w}" "--layout=MODE" "filesystem layout:"
	printf '  %*s    %-6s %s\n' "${w}" '' auto "(default) reports, asks, mounts if confirmed"
	printf '  %*s    %-6s %s\n' "${w}" '' smart "requires the original layout"
	printf '  %*s    %-6s %s\n' "${w}" '' flat "accepts a flattened restore"
	_help "${w}" "--to DIR" "restore directory (one target, so one tree)"
	_help "${w}" "--only PATH" "restore one file or directory (path relative to the tree"
	_help_cont "${w}" "named by --part: / for system, DATA_ROOT for data; it"
	_help_cont "${w}" "recreates the tree under --to)"
	_help "${w}" "--mkdir" "create the restore directory"
	_help "${w}" "--in-place" "restore data to its original path (also allows --to /)"
	_help "${w}" "--no-capabilities" "do not set file capabilities (setcap) after the restore"

	cat <<EOF

${C_BOLD}LAYOUT${C_RESET}
  A backup is a file-level image — files copied as files, not a filesystem
  snapshot, and the copy does not stop at mountpoints — so restoring into a
  directory flattens /boot/efi, /home and /var: /boot/efi lands on the root
  filesystem and /home or /var folds into /. --layout=auto reads the layout
  from the snapshot's fstab, reports it, asks, and mounts the matching
  partitions under the target when you agree; smart requires that layout and
  refuses (exit code 4) when a device is missing; flat accepts the flattened
  tree, explicitly. A partition is accepted on its filesystem type and the
  room it has for the data to write — not on its original size — and only
  when it is the single candidate: two candidates are an ambiguity, nothing
  is mounted, and --layout-map names the device you mean. Partitions mounted
  for the restore are unmounted on exit, Ctrl-C included.
EOF

	_usage_marker RETENTION
	cat <<EOF

${C_BOLD}RETENTION${C_RESET}
  Each tree has its own policy, read from KEEP_<FAMILY>_LAST / _DAILY / _WEEKLY
  / _MONTHLY; the flags below re-decide it for one run.
EOF
	w=25
	_help "${w}" "--only FAMILY" "prune one tree; without it, both ENABLED trees"
	_help_cont "${w}" "are pruned, each with its own policy"
	_help "${w}" "--keep-system-last N" "snapshots kept outright (default 2)"
	_help "${w}" "--keep-system-daily N" "days kept, one snapshot per day (0)"
	_help "${w}" "--keep-system-weekly N" "weeks kept (4)"
	_help "${w}" "--keep-system-monthly N" "months kept (6)"
	_help "${w}" "--keep-data-last N" "snapshots kept outright (3)"
	_help "${w}" "--keep-data-daily N" "days kept, one snapshot per day (7)"
	_help "${w}" "--keep-data-weekly N" "weeks kept (4)"
	_help "${w}" "--keep-data-monthly N" "months kept (6)"
	cat <<EOF
  A family turned off by BACKUP_SYSTEM=false / BACKUP_DATA=false is not pruned
  behind your back: name it with --only to clean up what it left.
EOF

	_usage_marker LIST
	cat <<EOF

${C_BOLD}LIST${C_RESET}
  Reading only: nothing here writes to the destination, and the table is built
  from the manifests alone — so it stays quick over ssh, where each separate
  read would cost a session.
EOF
	w=17
	_help "${w}" "snapshots" "every snapshot of this host, both trees, newest"
	_help_cont "${w}" "first: identifier, tree, status, size, parts, and a"
	_help_cont "${w}" "« ← latest » marker on the one each tree points at"
	_help_cont "${w}" "That is what 'list' alone does"
	_help "${w}" "parts" "one snapshot's layout: where it lives, and each"
	_help_cont "${w}" "part it holds, with its size"
	_help "${w}" "parts-of" "the same, under its older name"
	_help "${w}" "files [N]" "the files of one part, one path per line; N stops"
	_help_cont "${w}" "after N lines"
	_help "${w}" "archives" "the archive files in the archive output directory,"
	_help_cont "${w}" "newest first, with size, date and encryption"
	_help "${w}" "--snapshot REF" "which snapshot 'parts' and 'files' read: latest"
	_help_cont "${w}" "(default), an exact identifier, or a unique prefix"
	_help "${w}" "--part TREE" "which part 'files' reads; without it, the part"
	_help_cont "${w}" "named after the tree (system or data)"
	_help "${w}" "--json" "objects instead of the table: snapshots, parts, files,"
	_help_cont "${w}" "archives"
	_usage_marker SCHEDULING
	cat <<EOF

${C_BOLD}SCHEDULING${C_RESET} (systemd timers, or cron where systemd is absent)
  Two pairs of jobs, backup+prune per family, plus an archive pair. A job is
  installed only if ITS calendar is set: an empty calendar means "nothing for
  this job", and removes one that was installed. 'schedule install --dry-run'
  prints the plan and touches nothing. Where systemd does not run (Devuan, part
  of Gentoo, Alpine, containers) the same calendars go into a managed block of
  the crontab this machine really uses; a calendar cron cannot express is
  refused by name rather than approximated.
EOF
	w=31
	_help "${w}" "--backend systemd|cron|auto" "which scheduler to write to; auto (the"
	_help_cont "${w}" "default) uses the one actually installed"
	_help "${w}" "--backup-calendar-system EXPR" "system backup calendar (empty = no timer)"
	_help "${w}" "--backup-calendar-data EXPR" "data backup calendar (empty = no timer)"
	_help "${w}" "--prune-calendar-system EXPR" "system prune calendar (empty = no timer)"
	_help "${w}" "--prune-calendar-data EXPR" "data prune calendar (empty = no timer)"
	_help "${w}" "--daily HH:MM" "time of both daily snapshots (both backup calendars)"
	_help "${w}" "--calendar EXPR" "complete OnCalendar for both families"
	_help "${w}" "--prune-calendar EXPR" "pruning for both families"
	_help "${w}" "--archive-calendar EXPR" "archive each tree's latest, then push it (adds the"
	_help_cont "${w}" "archive unit; e.g. \"*-*-1,15 04:30\")"
	_help "${w}" "--random-delay SPAN" "timer random delay (default 15m)"
	_help "${w}" "--no-prune" "do not install the pruning units"
	_help "${w}" "--no-archive" "do not install the archive + push unit"
	_help "${w}" "--no-enable" "write the units without enabling the timers"
	_help "${w}" "--no-systemctl" "do not call systemctl (tests, packaging)"
	_help "${w}" "--unit-dir DIR" "unit directory (default /etc/systemd/system)"
	_help "${w}" "--timer NAME" "with 'remove': remove ONLY this timer, and nothing"
	_help_cont "${w}" "else. Repeatable. The short name ('backup-data',"
	_help_cont "${w}" "'prune-system', 'archive', 'update-check') or the unit"
	_help_cont "${w}" "name, with or without .timer. A name this"
	_help_cont "${w}" "configuration does not own is refused, never guessed"
	_help_cont "${w}" "at. Without --timer, every timer of the"
	_help_cont "${w}" "configuration goes — that is 'schedule remove'."
	_help "${w}" "--dry-run" "with 'remove': list what would go, change nothing"
	cat <<EOF
  A family disabled by BACKUP_SYSTEM=false / BACKUP_DATA=false gets neither
  unit: this configuration does not write that tree, so it has nothing to prune
  there either. The archive pair needs ARCHIVE_DIR and RCLONE_REMOTE.
  Unit names carry the configuration's file stem unless it is the default one:
  local.conf gives backupsystem-backup-system-local.service, so two
  configurations can schedule the same family without overwriting each other.
  Under --user every name ends with -user: the units live in another manager,
  and nothing else in 'systemctl', a journal or a 'ps' says which one they belong to.
EOF

	_usage_marker ARCHIVE
	cat <<EOF

${C_BOLD}ARCHIVE${C_RESET}
EOF
	w=18
	_help "${w}" "--snapshot REF" "latest (default), exact identifier or unique prefix"
	_help "${w}" "--part PART" "which tree to archive (system or data); without it, both"
	_help "${w}" "--output DIR" "where the tarball is written (push looks there too)"
	_help_cont "${w}" "a LOCAL directory: over ssh the snapshot is fetched"
	_help_cont "${w}" "here first, and DESTINATION is the server's path,"
	_help_cont "${w}" "never the output"
	_help "${w}" "--no-encrypt" "leave the tarball in clear even when AGE_KEY is set"
	_help "${w}" "--skip-existing" "keep an archive that already exists instead of failing"
	_help_cont "${w}" "(the scheduled archive + push unit uses it)"
	_help "${w}" "--test FILE" "test an archive: decompress it into ~/.cache/testbsng"
	_help_cont "${w}" "(a .age archive also needs --key)"
	_help "${w}" "--key FILE" "age private key used by --test on an encrypted archive"
	cat <<EOF
  The tarball is HOST-tree-SNAPSHOT.tar.zst, with .age appended when AGE_KEY
  encrypts it. Sending it is 'backupsystem push' — see 'push help'.
  '--test FILE' cleans ~/.cache/testbsng and extracts the archive there, so a
  '.age' one needs its private key (--key FILE); it touches nothing else.
EOF

	_usage_marker PUSH
	cat <<EOF

${C_BOLD}PUSH${C_RESET}
EOF
	w=18
	_help "${w}" "--snapshot REF" "latest (default), exact identifier or unique prefix"
	_help "${w}" "--part PART" "which tree to send (system or data); without it, both"
	_help "${w}" "--output DIR" "where the archive is looked for (the archive output)"
	_help "${w}" "--remote REMOTE" "rclone destination (e.g. PCloud:backups); default"
	_help_cont "${w}" "RCLONE_REMOTE from the configuration"
	_help "${w}" "--archive FILE" "send exactly this file, instead of the archive named"
	_help_cont "${w}" "after the snapshot in --output. --snapshot and --part are"
	_help_cont "${w}" "then not consulted, and a missing file is refused"
	_help_cont "${w}" "(exit code 4) before any transfer"
	cat <<EOF
  Nothing is built here: the archive must already exist — 'backupsystem
  archive' builds it, see 'archive help'.
EOF
	_usage_marker DELETE
	cat <<EOF

${C_BOLD}DELETE${C_RESET}
  Each target below says what it removes; nothing else is touched, and nothing
  here is undoable. Every target asks a yes/no question; 'store' and 'all' add
  one more step: you type the repository name (the destination directory of
  this host, e.g. 'ordi'). --yes answers the yes/no questions, never that one.
EOF
	w=17
	_help "${w}" "backups REF" "one snapshot: both trees, unless --part names one"
	_help "${w}" "backups all" "every snapshot of this host, both trees"
	_help "${w}" "system [REF]" "that part of ONE snapshot; without a reference,"
	_help_cont "${w}" "that part of EVERY snapshot (a bulk operation,"
	_help_cont "${w}" "hence the question it asks)"
	_help "${w}" "data [REF]" "the same for the data tree"
	_help "${w}" "logs" "the journals at the repository root"
	_help_cont "${w}" "(<destination>/.backupsystem/logs). There are only some"
	_help_cont "${w}" "after a FAILED run or a restore: a successful run"
	_help_cont "${w}" "writes its journal inside its own snapshot, and this"
	_help_cont "${w}" "target does not touch those. Reads --keep N."
	_help "${w}" "restore" "the CONTENTS of RESTORE_DIR_SYSTEM and"
	_help_cont "${w}" "RESTORE_DIR_DATA; the directories themselves stay"
	_help "${w}" "config" "the configuration FILE of this run only. The files"
	_help_cont "${w}" "next to it serve every configuration in that"
	_help_cont "${w}" "directory and stay: exclude-system.txt,"
	_help_cont "${w}" "exclude-data.txt, mail.conf, and the other .conf"
	_help "${w}" "store" "this host's repository: every snapshot, every log,"
	_help_cont "${w}" "and the repository metadata (identity, lock). The"
	_help_cont "${w}" "configuration file stays — that is 'config'"
	_help "${w}" "all" "'store' plus 'config': snapshots, logs and the"
	_help_cont "${w}" "configuration file of this run. The shared files stay"
	_help "${w}" "--part TREE" "with 'backups': system or data only"
	_help "${w}" "--older-than AGE" "with 'backups': every snapshot older than AGE (3d,"
	_help_cont "${w}" "12h, 4w; a bare number means days). The age comes"
	_help_cont "${w}" "from the snapshot's identifier, never from file"
	_help_cont "${w}" "dates. A tree is never emptied this way — 'delete"
	_help_cont "${w}" "backups all' is the word for that."
	_help "${w}" "--keep N" "with 'logs': keep the N most recent of those"
	_help_cont "${w}" "journals and delete the rest. With 0, or without"
	_help_cont "${w}" "the option, all of them go."
	cat <<'EOF'

  While a backup runs, it locks the repository. 'backups', 'system', 'data',
  'store' and 'all' then refuse to start (exit code 8: another backup is
  already running) — deleting a snapshot that run is still using would break
  it. 'logs' and 'restore' touch nothing a run depends on, so they work
  during a backup.
EOF

	_usage_marker FOOTER
	cat <<EOF

Exit codes: 0 ok, 1 unexpected failure, 2 usage, 3 config, 4 preflight,
5 backup, 6 restore, 7 archive/cloud, 8 lock held, 9 cancelled,
10 verification failed.

Configuration centre: ${BSNG_CONFIG_DIR}
EOF
}

# Sections d'aide propres à une commande. Une commande absente de cette table n'a
# pas de section à elle : son aide montre ce qu'elle fait et ce qui l'entoure (la
# liste des commandes), pas des options qu'elle n'a pas.
_usage_sections_for() {
	case $1 in
	init) printf '%s\n' "INITIALISATION" ;;
	backup) printf '%s\n' "BACKUP DATA-FAMILY LOCK" ;;
	restore) printf '%s\n' "RESTORE" ;;
	prune) printf '%s\n' "RETENTION" ;;
	list) printf '%s\n' "LIST" ;;
	archive) printf '%s\n' "ARCHIVE" ;;
	push) printf '%s\n' "PUSH" ;;
	delete) printf '%s\n' "DELETE" ;;
	verify) printf '%s\n' "VERIFICATION" ;;
	chroot) printf '%s\n' "CHROOT" ;;
	schedule) printf '%s\n' "SCHEDULING" ;;
	*) printf '%s\n' "" ;;
	esac
}

# Imprime les sections retenues d'une aide capturée (l'argument est une liste de
# marqueurs séparés par des espaces). Le marqueur lui-même ne sort jamais.
_usage_print_sections() {
	awk -v keep="$1" '
		BEGIN { n = split(keep, W, " "); for (i = 1; i <= n; i++) K[W[i]] = 1 }
		/^\001/ { sec = substr($0, 2); next }
		K[sec] { print }'
}

# Une seule entrée de la liste des commandes : son nom, sa description, et les
# lignes de continuation qui suivent (colonne du nom vide). Sans correspondance,
# la liste entière est rendue — mieux vaut trop que rien.
_usage_print_command() {
	awk -v verb="$1" '
		{ line = $0; gsub(/\033\[[0-9;]*m/, "", line)
		  name = substr(line, 3, 12); sub(/ +$/, "", name) }
		name ~ /[^ ]/ { on = (name == verb); if (on) { found = 1; print }; next }
		{ if (on) print }'
}

# `backupsystem <commande> help` : la même aide, réduite à cette commande.
#
# Le découpage se fait sur les marqueurs posés dans `usage_main` (invisibles hors
# capture) : aucune reconnaissance de texte, donc aucun pari sur la casse d'un
# titre ni sur les mots qui traînent dans un paragraphe. Une seule source d'aide,
# deux façons de la lire.
usage_command() {
	local verb=${1:-} sections out
	if [[ -z ${verb} ]]; then
		usage_main
		return 0
	fi
	if ! in_array "${verb}" init backup restore list prune archive push delete \
		verify chroot schedule server-setup doctor config tui update version help; then
		die "${EX_USAGE}" "unknown command: ${verb} (see 'backupsystem help')"
	fi
	sections=$(_usage_sections_for "${verb}")
	out=$(USAGE_CAPTURE=1 usage_main)
	printf '%s\n' "${out}" | _usage_print_sections PREAMBLE
	if [[ -n ${sections} ]]; then
		printf '%s\n' "${out}" | _usage_print_sections "${sections} FOOTER"
	else
		# Pas de section propre à cette commande : on montre ce qu'elle fait, son
		# entrée dans la liste, plutôt qu'une page d'options qui ne la concerne pas.
		printf '%s\n' "${out}" | _usage_print_sections COMMANDS | _usage_print_command "${verb}"
		printf '%s\n' "${out}" | _usage_print_sections FOOTER
	fi
	if [[ -n ${sections} ]]; then
		printf '\n%s\n' "  Global options, and the commands this one works with: backupsystem help"
	fi
}

main() {
	ui_init_early
	core_trap_err
	parse_args "$@"
	ui_init
	# --user fixe la source de la configuration et refuse tôt ce que le mode
	# n'ouvre pas : un refus qui tombe après trois minutes de rsync ne vaut rien.
	user_mode_bootstrap

	# `backupsystem <commande> help` : l'aide de CETTE commande. Placé avant le
	# dispatch des commandes, sinon `backup help` lancerait une sauvegarde — et
	# avant `version`, sinon `version help` se contenterait du numéro.
	#
	# `config` est exclu : `config help DATA_ROOT` documente une CLÉ (type, valeurs,
	# valeur courante), ce n'est pas l'aide de la commande. Le dispatcher générique
	# l'avalait, et renvoyait la page des commandes à la place — la phrase
	# « See 'config help DATA_ROOT' » de l'aide BACKUP ne menait donc nulle part.
	if [[ ${CMD} != help && ${CMD} != config && ${ARGS[0]:-} == help ]]; then
		usage_command "${CMD}"
		return "${EX_OK}"
	fi

	case ${CMD} in
	help)
		# `backupsystem help backup` : l'aide de la commande nommée, pas la
		# générale. Sans argument, la page complète.
		local want=${ARGS[0]:-${USAGE_HELP_FOR:-}}
		if [[ -n ${want} ]]; then
			usage_command "${want}"
		else
			usage_main
		fi
		return "${EX_OK}"
		;;
	version)
		printf '%s %s\n' "${BSNG_APP}" "${BSNG_VERSION}"
		return "${EX_OK}"
		;;
	init | backup | restore | list | prune | archive | push | delete | doctor | config | schedule | verify | chroot | server-setup | tui | update) ;;
	*)
		ui_err "commande inconnue : ${CMD}"
		usage_main
		return "${EX_USAGE}"
		;;
	esac

	if ((${OPT_CHECK:-0} != 0)) && [[ ${CMD} != update ]]; then
		die "${EX_USAGE}" "--check only applies to 'update' (got: ${CMD})"
	fi

	case ${CMD} in
	init) cmd_init ;;
	backup) cmd_backup ;;
	restore) cmd_restore ;;
	list) cmd_list ;;
	prune) cmd_prune ;;
	archive) cmd_archive ;;
	push) cmd_push ;;
	delete) cmd_delete ;;
	doctor) cmd_doctor ;;
	config) cmd_config ;;
	schedule) cmd_schedule ;;
	verify) cmd_verify ;;
	chroot) cmd_chroot ;;
	server-setup) cmd_server_setup ;;
	tui) cmd_tui ;;
	update) cmd_update ;;
	*) die "${EX_USAGE}" "commande non implémentée : ${CMD}" ;;
	esac
}
