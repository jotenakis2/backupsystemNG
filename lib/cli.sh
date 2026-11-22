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
		die "${EX_USAGE}" "l'option ${opt} attend un argument."
	fi
}

parse_args() {
	declare -a _only=()
	local _only_given=0
	OPT_HELP=0
	OPT_VERSION=0
	OPT_DRY_RUN=0
	OPT_YES=0
	OPT_QUIET=0
	OPT_VERBOSE=0
	OPT_JSON=0
	OPT_NO_COLOR=0
	OPT_PROGRESS=0
	OPT_DELETE=0
	OPT_FORCE=0
	OPT_IN_PLACE=0
	OPT_MKDIR=0
	OPT_STRICT=0
	OPT_REINIT=0
	OPT_CONFIG=""
	OPT_CONFIG_DIR_SET=0
	OPT_TAG=""
	OPT_SNAPSHOT="latest"
	OPT_PART="all"
	OPT_SOURCE=""
	OPT_TO=""
	OPT_SHELL=""
	OPT_CHROOT=0
	OPT_LAYOUT="auto"
	OPT_LAYOUT_MAP=""
	OPT_ONLY=""
	OPT_OUTPUT=""
	OPT_ARCHIVE=""
	OPT_REMOTE=""
	OPT_KEEP_LAST=""
	OPT_KEEP_DAILY=""
	OPT_KEEP_WEEKLY=""
	OPT_KEEP_MONTHLY=""
	OPT_DESTINATION=""
	OPT_TRANSPORT=""
	OPT_BREAK_LOCK=0
	OPT_DAILY="02:00"
	OPT_CALENDAR=""
	OPT_PRUNE_CALENDAR="Sun *-*-* 04:00:00"
	OPT_RANDOM_DELAY="15m"
	OPT_NO_PRUNE=0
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
		--force)
			OPT_FORCE=1
			shift
			;;
		--break-lock)
			OPT_BREAK_LOCK=1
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
			shift
			;;
		--daily)
			_need_value "${arg}" "$#"
			OPT_DAILY=$2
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
			shift
			;;
		--snapshot)
			_need_value "${arg}" "$#"
			OPT_SNAPSHOT=$2
			shift 2
			;;
		--part=*)
			OPT_PART=${arg#*=}
			shift
			;;
		--part)
			_need_value "${arg}" "$#"
			OPT_PART=$2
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
		--keep-last=*)
			OPT_KEEP_LAST=${arg#*=}
			shift
			;;
		--keep-last)
			_need_value "${arg}" "$#"
			OPT_KEEP_LAST=$2
			shift 2
			;;
		--keep-daily=*)
			OPT_KEEP_DAILY=${arg#*=}
			shift
			;;
		--keep-daily)
			_need_value "${arg}" "$#"
			OPT_KEEP_DAILY=$2
			shift 2
			;;
		--keep-weekly=*)
			OPT_KEEP_WEEKLY=${arg#*=}
			shift
			;;
		--keep-weekly)
			_need_value "${arg}" "$#"
			OPT_KEEP_WEEKLY=$2
			shift 2
			;;
		--keep-monthly=*)
			OPT_KEEP_MONTHLY=${arg#*=}
			shift
			;;
		--keep-monthly)
			_need_value "${arg}" "$#"
			OPT_KEEP_MONTHLY=$2
			shift 2
			;;
		-*)
			# Cas fréquent et muet : une VALEUR qui commence par '-', comme des
			# options rsync. Le message doit dire la sortie, pas seulement l'erreur.
			if ((${#pos[@]} >= 3)) && [[ ${pos[0]} == config && ${pos[1]} == set ]]; then
				die "${EX_USAGE}" "valeur de ${pos[2]} refusée : elle commence par '-'. Placez -- avant elle : ${BSNG_APP} config set -- ${pos[2]} \"…\""
			fi
			die "${EX_USAGE}" "option inconnue : ${arg} (voir --help ; les options de l'ancienne CLI ont été retirées, migrer vers les commandes modernes)"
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
	# - backup : liste des parties (full, specific, meta, all)
	# - restore : un seul chemin relatif au snapshot
	if ((${#_only[@]} > 0)); then
		local raw
		raw=$(printf '%s ' "${_only[@]}")
		OPT_ONLY_RAW=${raw% }
	else
		OPT_ONLY_RAW=""
	fi
	if ((_only_given != 0)) && [[ -z ${OPT_ONLY_RAW} ]]; then
		die "${EX_USAGE}" "--only attend au moins une partie (full, specific, meta, all)."
	fi
	case ${OPT_LAYOUT} in
	auto | smart | flat) ;;
	*) die "${EX_USAGE}" "--layout : auto, smart ou flat (reçu : ${OPT_LAYOUT})" ;;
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
				die "${EX_USAGE}" "--layout-map : format attendu « /point=/dev/périphérique » (reçu : ${_pair})"
			fi
			[[ ${_mp} == /* ]] || _mp="/${_mp}"
			if [[ ! -e ${_dev} ]]; then
				die "${EX_PREFLIGHT}" "--layout-map : ${_dev} n'existe pas"
			fi
			_LAYOUT_MAP["${_mp}"]=${_dev}
		done
		unset IFS
	fi

	OPT_PARTS=$(normalize_parts "full specific meta")
	OPT_ONLY=""
	case ${CMD} in
	backup)
		if [[ -n ${OPT_ONLY_RAW} ]]; then
			OPT_PARTS=$(normalize_parts "${OPT_ONLY_RAW}")
		fi
		;;
	restore)
		OPT_ONLY=${OPT_ONLY_RAW}
		;;
	esac
}

# Normalise et valide la liste des parties.
normalize_parts() {
	local raw=$1
	raw=${raw//,/ }
	local -a items=()
	read -r -a items <<<"${raw}"
	local -a out=()
	local item
	for item in "${items[@]}"; do
		case ${item} in
		all) out+=(full specific meta) ;;
		full | specific | meta) out+=("${item}") ;;
		'') ;;
		*) die "${EX_USAGE}" "partie inconnue : ${item} (attendu : full, specific, meta, all)" ;;
		esac
	done
	# dédoublonne en conservant l'ordre
	local -a uniq=()
	for item in "${out[@]}"; do
		in_array "${item}" "${uniq[@]}" || uniq+=("${item}")
	done
	if ((${#uniq[@]} == 0)); then
		die "${EX_USAGE}" "aucune partie sélectionnée (attendu : full, specific, meta, all)."
	fi
	printf '%s\n' "${uniq[*]}"
}

usage_full() {
	cat <<EOF
${BSNG_APP} ${BSNG_VERSION} — sauvegardes système par snapshots rsync

USAGE
  backupsystem <commande> [options]

COMMANDES
  init        initialise la configuration et la destination
  backup      crée un snapshot (complet, spécifique, métadonnées)
  restore     restaure un snapshot vers un dossier
  list        liste les snapshots, parties ou fichiers
  prune       applique la politique de rétention
  archive     crée une archive tar.zst d'un snapshot
  push        envoie une archive vers un remote rclone
  delete      supprime sauvegardes, logs ou configuration
  verify      contrôle l'intégrité d'un snapshot (empreintes SHA-256)
  chroot      entre dans un système restauré (--to DIR) pour le réparer
  schedule    génère et installe les timers systemd (système, root)
  doctor      vérifie l'installation et la destination
  config      affiche / vérifie / modifie la configuration (help <clé> : type et valeurs)
  tui         interface interactive (Gum, glyphes Nerd Font)
  version     affiche la version
  help        affiche cette aide

OPTIONS GLOBALES
  -c, --config FILE    fichier de configuration
      --config-dir DIR répertoire de configuration (défaut /etc/backupsystemNG)
  -n, --dry-run        n'exécute aucune modification
  -y, --yes            répond oui aux confirmations
  -q, --quiet          sortie minimale
  -v, --verbose        sortie détaillée
      --json           sortie JSON (list, doctor)
      --no-color       désactive les couleurs
      --ascii          icônes ASCII au lieu des glyphes Nerd Font (TUI)
      --progress       progression rsync (terminal uniquement)

SAUVEGARDE
  --only PARTS         parties à traiter : full, specific, meta, all
  --tag NAME           suffixe lisible ajouté à l'identifiant du snapshot
  --checksums          force le calcul des empreintes SHA-256 pour ce run
                       (équivaut à CHECKSUMS=full ; en ssh, calcul sur le serveur)
  --break-lock         lève un verrou resté d'un run interrompu (voir plus bas)

VERROU
  Un seul run à la fois par dépôt. En transport ssh le verrou est un répertoire
  créé sur le serveur : il ne se relâche pas tout seul, contrairement à un flock.
  Il est donc levé automatiquement dans un seul cas — détenteur de CETTE machine
  et pid disparu — et refusé sinon, avec le nom de l'hôte, du pid et de l'heure.
  --break-lock le lève sans rien supprimer d'autre : à n'utiliser que si l'on est
  sûr qu'aucune sauvegarde ne tourne (run tué, machine relancée).

VÉRIFICATION
  verify compare le snapshot à ses empreintes : c'est un contrôle d'INTÉGRITÉ.
  Sans empreintes il refuse (code 4) et nomme les remèdes. --health est le
  contrôle léger, il ne lit que la structure et la lisibilité.

  --snapshot REF       latest (défaut), identifiant exact ou préfixe unique
  --health             structure + lisibilité seulement (aucune empreinte)
  --sample N           en --health : nombre de fichiers lus ; avec empreintes :
                       nombre d'empreintes contrôlées (0 = toutes)

CHROOT
  chroot --to DIR      ouvre un shell DANS le système restauré, avec /proc, /sys,
                       /dev et /dev/pts montés pour la durée de la session.
  --shell CHEMIN       interpréteur à lancer (défaut : /bin/bash, sinon /bin/sh)
  --force              entrer même si des systèmes de fichiers sont déjà montés
                       sous DIR (ils ne seront pas démontés à la sortie)

INITIALISATION
  --destination DIR    destination à créer et/ou configurer
  --transport MODE     comment la destination est atteinte :
                       mountpoint (défaut) exige un volume monté, local accepte
                       un chemin sur ce système (montage ou pas), ssh écrit
                       depuis le serveur sans rien monter
  --reinit             réenregistre l'empreinte du système de fichiers
                       (destination déplacée sur un autre disque)

RESTAURATION
  --snapshot REF       latest (défaut), identifiant exact ou préfixe unique
  --part PART          full, specific, meta ou all
  --source DIR         source précise pour --part specific
  --chroot             après une restauration réussie, entrer dans l'arbre
                       restauré (shell dans le système, pour le réparer)
  --layout-map=LISTE   impose les périphériques : "/boot=/dev/sdb1,/home=/dev/sdc1"
                       (tranche l'ambiguïté et les UUID inconnus)
  --layout=MODE        disposition des systèmes de fichiers :
                         auto  (défaut) annonce, demande, monte si validé
                         smart          exige la disposition d'origine
                         flat           assume une restauration aplatie
  --to DIR             dossier de restauration
  --only PATH          restaure un seul fichier ou dossier (chemin relatif à la
                       racine du snapshot ; recrée l'arborescence sous --to)
  --mkdir              crée le dossier de restauration
  --in-place           autorise --to /
  --no-capabilities    ne repose pas les capacités de fichier (setcap) après
                       la restauration

RÉTENTION
  --keep-last N --keep-daily N --keep-weekly N --keep-monthly N

PLANIFICATION (systemd système, pas de cron)
  --daily HH:MM         heure du snapshot quotidien (défaut 02:00)
  --calendar EXPR       expression OnCalendar complète (remplace --daily)
  --prune-calendar EXPR élagage (défaut "Sun *-*-* 04:00:00")
  --random-delay SPAN   délai aléatoire du timer (défaut 15m)
  --no-prune            n'installe pas le timer d'élagage
  --no-enable           écrit les unités sans activer les timers
  --no-systemctl        n'appelle pas systemctl (tests, packaging)
  --unit-dir DIR        répertoire des unités (défaut /etc/systemd/system)

ARCHIVE / CLOUD
  --output DIR         dossier de sortie de l'archive
  --archive FILE       archive à envoyer
  --remote REMOTE      destination rclone (ex. PCloud:backups)

Codes de sortie : 0 ok, 1 échec inattendu, 2 usage, 3 config, 4 préflight,
5 sauvegarde, 6 restauration, 7 archive/cloud, 8 verrou occupé, 9 annulé,
10 vérification en échec.

Centre de configuration : ${BSNG_CONFIG_DIR}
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
		usage_full
		return "${EX_OK}"
		;;
	version)
		printf '%s %s\n' "${BSNG_APP}" "${BSNG_VERSION}"
		return "${EX_OK}"
		;;
	init | backup | restore | list | prune | archive | push | delete | doctor | config | schedule | verify | chroot | tui) ;;
	*)
		ui_err "commande inconnue : ${CMD}"
		usage_full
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
	tui) cmd_tui ;;
	*) die "${EX_USAGE}" "commande non implémentée : ${CMD}" ;;
	esac
}
