# shellcheck enable=all
# shellcheck shell=bash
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
	OPT_ONLY=""
	OPT_OUTPUT=""
	OPT_ARCHIVE=""
	OPT_REMOTE=""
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
	OPT_NO_PRUNE=0
	OPT_NO_ARCHIVE=0
	OPT_NO_CAPABILITIES=0
	OPT_NO_ENABLE=0
	OPT_NO_SYSTEMCTL=0
	OPT_UNIT_DIR=${BSNG_UNIT_DIR:-/etc/systemd/system}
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
		--unit-dir=*)
			OPT_UNIT_DIR=${arg#*=}
			shift
			;;
		--unit-dir)
			_need_value "${arg}" "$#"
			OPT_UNIT_DIR=$2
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

	if ((OPT_HELP != 0)); then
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

usage_main() {
	cat <<EOF
${BSNG_APP} ${BSNG_VERSION} — system backups with rsync snapshots

${C_BOLD}USAGE${C_RESET}
  backupsystem <command> [options]

${C_BOLD}COMMANDS${C_RESET}
EOF
	local w=12
	_help "${w}" init "initialise the configuration and the destination"
	_help "${w}" backup "create a snapshot (system, data, each with its metadata)"
	_help "${w}" restore "restore a snapshot into a directory"
	_help "${w}" list "list snapshots, parts or files"
	_help "${w}" prune "apply the retention policy"
	_help "${w}" archive "create a tar.zst archive of a snapshot"
	_help_cont "${w}" "without --part: one archive per tree"
	_help_cont "${w}" "--no-encrypt leaves it in clear even when AGE_KEY is set"
	_help "${w}" push "send an archive to an rclone remote"
	_help_cont "${w}" "without --archive: that snapshot's archives, one per tree"
	_help "${w}" delete "delete backups, store, logs or configuration"
	_help_cont "${w}" "'delete backups REF' one snapshot, 'all' every snapshot"
	_help_cont "${w}" "(the repository name is typed back; --yes is not enough)"
	_help_cont "${w}" "'store' erases the repository itself, keeping the configuration file"

	_help "${w}" verify "check a snapshot's integrity (SHA-256 checksums)"
	_help "${w}" chroot "enter a restored system (--to DIR) to repair it"
	_help "${w}" schedule "generate and install the systemd timers (system-wide, root)"
	_help "${w}" server-setup "prepare the ssh server (helpers + sudoers, one sudo prompt)"
	_help "${w}" doctor "check the installation and the destination"
	_help "${w}" config "show / check / change the configuration (help <key>: type and values)"
	_help "${w}" tui "interactive interface (Gum, Nerd Font glyphs)"
	_help "${w}" version "print the version"
	_help "${w}" help "print this help"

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

	cat <<EOF

${C_BOLD}BACKUP${C_RESET}
EOF
	# 13 : « --only FAMILY » est la plus longue ; une largeur plus courte
	# déborderait et décalerait sa description d'une colonne (mesuré).
	w=13
	_help "${w}" "--only FAMILY" "family to write: system or data (omit it for both;"
	_help_cont "${w}" "a run without --only writes two snapshots)"
	_help "${w}" "--tag NAME" "readable suffix appended to the snapshot identifier"
	_help "${w}" "--sample N" "TEST snapshot: only N files per tree, drawn at random, each"
	_help "${w}" "" "under 10 MiB (adds the 'sample' tag and full checksums, so"
	_help "${w}" "" "verify has something to read back)"
	_help "${w}" "--checksums" "force a FULL SHA-256 read of this run's trees"
	_help_cont "${w}" "(overrides CHECKSUMS, even when it says random)"
	_help_cont "${w}" "(same as CHECKSUMS=full; over ssh, computed on the server)"
	_help "${w}" "--break-lock" "clear a lock left behind by an interrupted run (see below)"
	_help "${w}" "--go-snapshot" "after a successful run, open a shell in the snapshot"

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

${C_BOLD}LOCK${C_RESET}
  One run at a time per repository. With the ssh transport the lock is a
  directory created on the server: it does not clear itself, unlike a flock. It
  is therefore cleared automatically in exactly one case — the holder is on THIS
  machine and its pid is gone — and refused otherwise, naming the host, the pid
  and the time. --break-lock clears it without deleting anything else: use it
  only when no backup can be running (run killed, machine rebooted).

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

	cat <<EOF

${C_BOLD}CHROOT${C_RESET}
EOF
	w=15
	_help "${w}" "chroot --to DIR" "open a shell INSIDE the restored system, with /proc, /sys,"
	_help_cont "${w}" "/dev and /dev/pts mounted for the session."
	_help "${w}" "--shell PATH" "interpreter to run (default /bin/bash, otherwise /bin/sh)"
	_help "${w}" "--force" "enter even when filesystems are already mounted under DIR"
	_help_cont "${w}" "(they will not be unmounted on exit)"

	cat <<EOF

${C_BOLD}INITIALISATION${C_RESET}
EOF
	w=17
	_help "${w}" "--destination DIR" "destination to create and/or configure"
	_help "${w}" "--transport MODE" "how the destination is reached:"
	_help_cont "${w}" "mountpoint (default) requires a mounted volume, local"
	_help_cont "${w}" "accepts a path on this system (mounted or not), ssh writes"
	_help_cont "${w}" "from the server without mounting anything"
	_help "${w}" "--reinit" "re-record the filesystem fingerprint"
	_help_cont "${w}" "(destination moved to another disk)"

	cat <<EOF

${C_BOLD}RESTORE${C_RESET}
EOF
	w=17
	_help "${w}" "--snapshot REF" "latest (default), exact identifier or unique prefix"
	_help "${w}" "--part PART" "system, data or all. system reads the system tree, data"
	_help_cont "${w}" "the data tree; all restores both trees (one snapshot of"
	_help_cont "${w}" "each, same identifier). Without --part, both trees are"
	_help_cont "${w}" "restored."
	_help "${w}" "--source DIR" "exact source for --part data"
	_help "${w}" "--chroot" "after a successful restore, enter the restored tree"
	_help_cont "${w}" "(a shell inside the system, to repair it)"
	_help "${w}" "--layout-map=LIST" "impose the devices: \"/boot=/dev/sdb1,/home=/dev/sdc1\""
	_help_cont "${w}" "(settles ambiguity and unknown UUIDs)"
	_help "${w}" "--layout=MODE" "filesystem layout:"
	printf '  %*s    %-6s %s\n' "${w}" '' auto "(default) reports, asks, mounts if confirmed"
	printf '  %*s    %-6s %s\n' "${w}" '' smart "requires the original layout"
	printf '  %*s    %-6s %s\n' "${w}" '' flat "accepts a flattened restore"
	_help "${w}" "--to DIR" "restore directory (one target, so one tree)"
	_help "${w}" "--only PATH" "restore a single file or directory (path relative to the"
	_help_cont "${w}" "snapshot root; recreates the tree under --to)"
	_help "${w}" "--mkdir" "create the restore directory"
	_help "${w}" "--in-place" "restore data to its original path (also allows --to /)"
	_help "${w}" "--no-capabilities" "do not set file capabilities (setcap) after the restore"

	cat <<EOF

${C_BOLD}RETENTION${C_RESET}
  Each tree has its own policy: KEEP_<FAMILY>_LAST / _DAILY / _WEEKLY /
  _MONTHLY in the configuration, overridable for one run:
  --keep-system-last N --keep-system-daily N --keep-system-weekly N
  --keep-system-monthly N, and the same with --keep-data-*.
  Defaults: system 2/0/4/6, data 3/7/4/6.
  prune --only FAMILY prunes one tree; without --only both ENABLED trees are
  pruned, each with its own policy and its own 'latest' link. A family turned
  off by BACKUP_SYSTEM=false / BACKUP_DATA=false is not pruned behind your back:
  name it with --only to clean up what it left.

${C_BOLD}SCHEDULING${C_RESET} (systemd system units, no cron)
  Two pairs of units: backup+prune for the system family, backup+prune for the
  data family. Calendars come from SCHEDULE_SYSTEM_CALENDAR,
  SCHEDULE_DATA_CALENDAR, PRUNE_SYSTEM_CALENDAR, PRUNE_DATA_CALENDAR.
  A unit is installed only if ITS calendar is set: an empty calendar means "no
  timer for this job" (and removes one that was installed), so a configuration
  that declares only some of them installs only those.
  One job can be re-decided on the command line, the others left to the file:
  --backup-calendar-system EXPR, --backup-calendar-data EXPR,
  --prune-calendar-system EXPR, --prune-calendar-data EXPR (an EMPTY value
  removes that timer), --archive-calendar EXPR or --no-archive.
  'schedule install --dry-run' prints the plan and touches nothing: no unit
  written, no timer enabled.
  A family disabled by BACKUP_SYSTEM=false / BACKUP_DATA=false gets neither
  unit: this configuration does not write that tree, so it has nothing to prune
  there either (the prune calendar is then irrelevant).
  A fifth pair, backupsystem-archive, runs 'archive' then 'push' for both
  trees' latest snapshots; ARCHIVE_CALENDAR names its calendar (empty = not
  installed). It needs ARCHIVE_DIR and RCLONE_REMOTE.
  Unit names carry the configuration's file stem unless it is the default one:
  local.conf gives backupsystem-backup-system-local.service, so two
  configurations can schedule the same family without overwriting each other.

EOF
	w=21
	_help "${w}" "--daily HH:MM" "time of both daily snapshots (overrides both calendars)"
	_help "${w}" "--calendar EXPR" "complete OnCalendar expression (overrides both calendars)"
	_help "${w}" "--prune-calendar EXPR" "pruning for both families (overrides both prune calendars)"
	_help "${w}" "--archive-calendar EXPR" "archive each tree's latest, then push it (adds the"
	_help_cont "${w}" "archive unit; e.g. \"*-*-1,15 04:30\")"
	_help "${w}" "--random-delay SPAN" "timer random delay (default 15m)"
	_help "${w}" "--no-prune" "do not install the pruning units"
	_help "${w}" "--no-archive" "do not install the archive + push unit"
	_help "${w}" "--no-enable" "write the units without enabling the timers"
	_help "${w}" "--no-systemctl" "do not call systemctl (tests, packaging)"
	_help "${w}" "--unit-dir DIR" "unit directory (default /etc/systemd/system)"

	cat <<EOF

${C_BOLD}ARCHIVE / CLOUD${C_RESET}
EOF
	w=15
	_help "${w}" "--snapshot REF" "latest (default), exact identifier or unique prefix"
	_help "${w}" "--part PART" "which tree to read (system or data); without it, both"
	_help "${w}" "--output DIR" "archive output directory (also where push looks)"
	_help "${w}" "--archive FILE" "send exactly this file instead of the snapshot's"
	_help "${w}" "--skip-existing" "archive: keep an archive that already exists instead"
	_help_cont "${w}" "of failing (the scheduled archive + push unit uses it)"
	_help "${w}" "--remote REMOTE" "rclone destination (e.g. PCloud:backups)"

	cat <<EOF

Exit codes: 0 ok, 1 unexpected failure, 2 usage, 3 config, 4 preflight,
5 backup, 6 restore, 7 archive/cloud, 8 lock held, 9 cancelled,
10 verification failed.

Configuration centre: ${BSNG_CONFIG_DIR}
EOF
}

main() {
	ui_init_early
	core_trap_err
	parse_args "$@"
	ui_init

	if ((${OPT_VERBOSE:-0} != 0)); then
		BSNG_LOG_LEVEL=3
	else
		BSNG_LOG_LEVEL=2
	fi

	case ${CMD} in
	help)
		usage_main
		return "${EX_OK}"
		;;
	version)
		printf '%s %s\n' "${BSNG_APP}" "${BSNG_VERSION}"
		return "${EX_OK}"
		;;
	init | backup | restore | list | prune | archive | push | delete | doctor | config | schedule | verify | chroot | server-setup | tui) ;;
	*)
		ui_err "commande inconnue : ${CMD}"
		usage_main
		return "${EX_USAGE}"
		;;
	esac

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
	*) die "${EX_USAGE}" "commande non implémentée : ${CMD}" ;;
	esac
}
