# shellcheck enable=all
# shellcheck shell=bash
#
# schedule : génère et installe les unités systemd **système** (root) de
# sauvegarde et d'élagage, une PAIRE PAR FAMILLE. Aucune crontab, aucune unité
# utilisateur.
#
# Quatre unités nommées par famille :
#   backupsystem-backup-system   backupsystem-prune-system
#   backupsystem-backup-data     backupsystem-prune-data
# Chaque service porte --only <famille> : une unité ne peut pas écrire ni
# élaguer l'arbre de l'autre. Les calendriers viennent de la configuration
# (SCHEDULE_<FAMILLE>_CALENDAR, PRUNE_<FAMILLE>_CALENDAR).
#
# Une famille désactivée (BACKUP_SYSTEM=false / BACKUP_DATA=false) ne reçoit pas
# d'unité de sauvegarde : planifier un run qui ne ferait rien serait un mensonge
# dans `systemctl list-timers`. Son unité d'élagage, elle, reste installée : les
# snapshots déjà écrits gardent une politique, même si l'on cesse d'en créer.
#
# Les fichiers sont écrits dans /etc/systemd/system (ou --unit-dir) : ce sont
# des unités propres à la machine, pas des fichiers de paquet.

SCHEDULE_FAMILIES=(system data)

schedule_binary() {
	local bin=${BSNG_BIN_DIR}/backupsystem
	if [[ ! -x ${bin} ]]; then
		bin=$(command -v backupsystem 2>/dev/null) || die "${EX_CONFIG}" "backupsystem binary not found."
	fi
	readlink -f -- "${bin}"
}

schedule_conf_path() {
	config_file_path
}

# Charge la configuration pour lire les calendriers. Une configuration absente
# n'est pas une erreur : les défauts de config_defaults suffisent, et un
# `schedule install` avant `init` écrivait déjà des unités sans la lire. Une
# configuration PRÉSENTE mais invalide, en revanche, doit arrêter : installer
# des timers sur une configuration cassée ne produirait que des échecs à 4 h.
schedule_load_config() {
	local file
	file=$(schedule_conf_path)
	if [[ -e ${file} ]]; then
		# PRÉSENT mais illisible n'est pas « pas de configuration » : le fichier
		# est en 600 root, et un `schedule show` lancé sans sudo lisait alors les
		# calendriers PAR DÉFAUT (03:00, 02:00…) — un plan qui n'existe nulle
		# part, présenté comme celui de la configuration. `config_load` refuse
		# et nomme le fichier.
		config_load "${file}"
		config_validate
	else
		# Absent : les défauts suffisent (un `schedule install` avant `init`
		# écrivait déjà des unités sans lire de configuration).
		config_defaults
	fi
}

# Suffixe de la CONFIGURATION : la part qui vient du nom du fichier.
#
# Les unités système vivent dans UN seul répertoire (/etc/systemd/system) : deux
# configurations qui planifient la même famille écriraient le même fichier, et la
# seconde remplacerait la première en silence — le service pointe le fichier de
# configuration reçu à l'installation, donc les snapshots d'une destination
# cesseraient d'être pris pendant que l'autre prendrait deux fois.
#
# `local.conf` → `-local`, `nas-data.conf` → `-nas-data`. La configuration par
# défaut (backupsystemNG.conf) ne suffixe rien, pour ne pas réécrire une
# installation existante.
schedule_conf_suffix() {
	local file base
	file=$(schedule_conf_path) || return 0
	base=${file##*/}
	base=${base%.conf}
	[[ ${base} == backupsystemNG ]] && return 0
	base=$(printf '%s' "${base}" | tr -c 'A-Za-z0-9._-' '-' | sed -e 's/--*/-/g' -e 's/-*$//')
	[[ -n ${base} ]] || return 0
	printf -- '-%s\n' "${base}"
}

# Suffixe COMPLET : la configuration, puis le MODE.
#
# Deux gestionnaires distincts portent des unités de même nom — celui de la
# machine (/etc/systemd/system, root) et celui du compte
# (${XDG_CONFIG_HOME:-~/.config}/systemd/user, `systemctl --user`). Ni un
# `systemctl list-timers`, ni un journal, ni un `ps` ne dit de quel gestionnaire
# il parle, alors que `--user` est justement ce qu'un run affiche pour annoncer
# son mode. Le nom le dit donc aussi : `backupsystem-backup-data-user`.
schedule_unit_suffix() {
	local suf=''
	suf=$(schedule_conf_suffix) || suf=''
	user_mode_on && suf+='-user'
	printf '%s\n' "${suf}"
}

# Noms d'AVANT le marqueur de mode.
#
# Une planification `--user` installée avant ce changement s'appelle
# `backupsystem-backup-data`. La laisser en place à côté du nouveau nom donnerait
# DEUX minuteries pour la même famille — deux sauvegardes, deux verrous, deux
# fois l'espace. `schedule install` et `schedule remove` la retirent.
schedule_legacy_units() {
	user_mode_on || return 0
	local suf fam
	local -a fams=("${SCHEDULE_FAMILIES[@]}")
	((${#fams[@]} > 0)) || fams=(system data)
	suf=$(schedule_conf_suffix) || suf=''
	for fam in "${fams[@]}"; do
		printf '%s\n' "backupsystem-backup-${fam}${suf}" "backupsystem-prune-${fam}${suf}"
	done
	printf '%s\n' "backupsystem-archive${suf}" "backupsystem-update-check${suf}"
}

# Retire les unités d'avant le marqueur de mode, si elles existent encore.
schedule_drop_legacy_units() {
	local unit_dir=$1 unit
	user_mode_on || return 0
	while IFS= read -r unit; do
		[[ -n ${unit} ]] || continue
		[[ -e ${unit_dir}/${unit}.timer || -e ${unit_dir}/${unit}.service ]] || continue
		if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
			schedule_systemctl "disarming the pre-rename unit ${unit}" \
				disable --now "${unit}.timer" || true
		fi
		rm -f -- "${unit_dir}/${unit}.timer" "${unit_dir}/${unit}.service"
		log_warn_row "schedule" "removed ${unit}.* (pre-rename unit, now ${unit}-user.*)"
	done < <(schedule_legacy_units)
}

schedule_backup_unit() {
	printf 'backupsystem-backup-%s%s\n' "$1" "$(schedule_unit_suffix)"
}

schedule_prune_unit() {
	printf 'backupsystem-prune-%s%s\n' "$1" "$(schedule_unit_suffix)"
}

# L'archive n'est pas par famille : `archive` et `push` prennent les deux arbres
# quand on ne leur dit rien. Une seule paire d'unités, donc.
schedule_archive_unit() {
	printf 'backupsystem-archive%s\n' "$(schedule_unit_suffix)"
}

# Veille des releases : une vérification par jour, sans réseau ailleurs.
schedule_update_unit() {
	printf 'backupsystem-update-check%s\n' "$(schedule_unit_suffix)"
}

schedule_check_time() {
	local time=$1 label=$2
	if [[ ! ${time} =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
		die "${EX_USAGE}" "${label} invalid: '${time}' (HH:MM expected)."
	fi
}

schedule_check_span() {
	local span=$1
	if [[ ! ${span} =~ ^[0-9]+(s|m|h|d|min|sec|hr)?$ ]]; then
		die "${EX_USAGE}" "--random-delay invalid: '${span}' (e.g. 15m, 900s, 1h)."
	fi
}

schedule_check_calendar() {
	local expr=$1 label=$2
	if [[ -z ${expr} ]]; then
		die "${EX_USAGE}" "${label} is empty."
	fi
	if have_cmd systemd-analyze; then
		if ! systemd-analyze calendar "${expr}" >/dev/null 2>&1; then
			die "${EX_USAGE}" "${label} invalid for systemd: '${expr}' (see 'systemd.time(7)')."
		fi
	fi
}

# Calendrier de sauvegarde d'une famille, par ordre de priorité : le drapeau
# NOMMÉ de cette famille (qui peut être vide = pas de minuterie), puis --calendar
# et --daily qui écrasent les deux familles, puis la clé de CETTE famille.
schedule_backup_calendar() {
	local fam=$1 key
	case ${fam} in
	system)
		if ((${OPT_BACKUP_SYSTEM_CALENDAR_SET:-0} != 0)); then
			printf '%s\n' "${OPT_BACKUP_SYSTEM_CALENDAR:-}"
			return 0
		fi
		;;
	data)
		if ((${OPT_BACKUP_DATA_CALENDAR_SET:-0} != 0)); then
			printf '%s\n' "${OPT_BACKUP_DATA_CALENDAR:-}"
			return 0
		fi
		;;
		*) ;;
	esac
	if [[ -n ${OPT_CALENDAR:-} ]]; then
		printf '%s\n' "${OPT_CALENDAR}"
		return 0
	fi
	if ((${OPT_DAILY_SET:-0} != 0)); then
		printf '*-*-* %s:00\n' "${OPT_DAILY}"
		return 0
	fi
	key="SCHEDULE_${fam^^}_CALENDAR"
	printf '%s\n' "${CFG[${key}]:-}"
}

# D'où vient ce calendrier : le nom du drapeau ou de la clé qui l'a fourni. Le
# bloc d'installation s'en sert pour dire POURQUOI une unité n'est pas installée
# — nommer la clé de la configuration quand la réponse vient d'un drapeau
# enverrait corriger un fichier qui n'y est pour rien.
schedule_backup_calendar_from() {
	local fam=$1
	case ${fam} in
	system) ((${OPT_BACKUP_SYSTEM_CALENDAR_SET:-0} != 0)) && {
		printf '%s\n' "--backup-calendar-system"
		return 0
	} ;;
	data) ((${OPT_BACKUP_DATA_CALENDAR_SET:-0} != 0)) && {
		printf '%s\n' "--backup-calendar-data"
		return 0
	} ;;
	*) ;;
	esac
	if [[ -n ${OPT_CALENDAR:-} ]]; then
		printf '%s\n' "--calendar"
	elif ((${OPT_DAILY_SET:-0} != 0)); then
		printf '%s\n' "--daily"
	else
		printf '%s\n' "SCHEDULE_${fam^^}_CALENDAR"
	fi
}

schedule_prune_calendar() {
	local fam=$1 key
	case ${fam} in
	system)
		if ((${OPT_PRUNE_SYSTEM_CALENDAR_SET:-0} != 0)); then
			printf '%s\n' "${OPT_PRUNE_SYSTEM_CALENDAR:-}"
			return 0
		fi
		;;
	data)
		if ((${OPT_PRUNE_DATA_CALENDAR_SET:-0} != 0)); then
			printf '%s\n' "${OPT_PRUNE_DATA_CALENDAR:-}"
			return 0
		fi
		;;
		*) ;;
	esac
	if [[ -n ${OPT_PRUNE_CALENDAR:-} ]]; then
		printf '%s\n' "${OPT_PRUNE_CALENDAR}"
		return 0
	fi
	key="PRUNE_${fam^^}_CALENDAR"
	printf '%s\n' "${CFG[${key}]:-}"
}

schedule_prune_calendar_from() {
	local fam=$1
	case ${fam} in
	system) ((${OPT_PRUNE_SYSTEM_CALENDAR_SET:-0} != 0)) && {
		printf '%s\n' "--prune-calendar-system"
		return 0
	} ;;
	data) ((${OPT_PRUNE_DATA_CALENDAR_SET:-0} != 0)) && {
		printf '%s\n' "--prune-calendar-data"
		return 0
	} ;;
	*) ;;
	esac
	if [[ -n ${OPT_PRUNE_CALENDAR:-} ]]; then
		printf '%s\n' "--prune-calendar"
	else
		printf '%s\n' "PRUNE_${fam^^}_CALENDAR"
	fi
}

# Calendrier du couple archive + push. Vide = unité non installée : elle
# suppose ARCHIVE_DIR, RCLONE_REMOTE et la commande rclone, qu'une machine peut
# n'avoir ni l'un ni l'autre. --no-archive l'emporte sur la configuration.
schedule_archive_calendar() {
	((${OPT_NO_ARCHIVE:-0} == 0)) || return 0
	if [[ -n ${OPT_ARCHIVE_CALENDAR:-} ]]; then
		printf '%s\n' "${OPT_ARCHIVE_CALENDAR}"
		return 0
	fi
	printf '%s\n' "${CFG[ARCHIVE_CALENDAR]:-}"
}

# Le remote rclone est-il connu du fichier par DÉFAUT (celui que lira l'unité) ?
schedule_rclone_has_remote() {
	local name=$1
	grep -Fxq -- "${name}:" < <(rclone listremotes 2>/dev/null)
}

# Fichier rclone de l'utilisateur qui a lancé sudo. L'unité, elle, tourne sans
# SUDO_USER : ce chemin doit être INSCRIT dans l'unité, sinon chaque run de
# 4 h 30 échouerait sur « unknown rclone remote ».
schedule_archive_remote_conf() {
	local name=$1 conf
	conf=$(_rclone_sudo_config) || return 1
	[[ -n ${conf} ]] || return 1
	grep -Fxq -- "${name}:" < <(rclone listremotes --config "${conf}" 2>/dev/null) || return 1
	printf '%s\n' "${conf}"
}

schedule_archive_env() {
	local remote=${CFG[RCLONE_REMOTE]:-} name conf=""
	name=${remote%%:*}
	schedule_rclone_has_remote "${name}" && return 0
	conf=$(schedule_archive_remote_conf "${name}") || conf=""
	[[ -n ${conf} ]] || return 0
	printf 'Environment=RCLONE_CONFIG=%s\n' "${conf}"
}

# Ce que l'unité archive doit avoir pour ne pas échouer à chaque déclenchement :
# un dossier de sortie local, un remote, la commande, et un remote atteignable
# par l'utilisateur root (celui qui exécute l'unité).
schedule_validate_archive() {
	local cal
	cal=$(schedule_archive_calendar)
	[[ -n ${cal} ]] || return 0
	schedule_check_calendar "${cal}" "--archive-calendar"
	if [[ -z ${CFG[ARCHIVE_DIR]:-} ]]; then
		die "${EX_CONFIG}" "ARCHIVE_CALENDAR is set but ARCHIVE_DIR is empty: 'archive' needs a local output directory (in the ssh transport, DESTINATION is a path on the server)."
	fi
	if [[ -z ${CFG[RCLONE_REMOTE]:-} ]]; then
		die "${EX_CONFIG}" "ARCHIVE_CALENDAR is set but RCLONE_REMOTE is empty: the unit runs 'push', which needs a remote."
	fi
	if ! have_cmd rclone; then
		die "${EX_CLOUD}" "missing command: rclone (the archive unit pushes through it)"
	fi
	local name=${CFG[RCLONE_REMOTE]%%:*}
	schedule_rclone_has_remote "${name}" && return 0
	schedule_archive_remote_conf "${name}" >/dev/null && return 0
	die "${EX_CLOUD}" "unknown rclone remote: ${name}: for the archive unit (looked in the default rclone configuration and in the caller's)."
}

schedule_validate() {
	local fam
	if ((${OPT_DAILY_SET:-0} != 0)); then
		schedule_check_time "${OPT_DAILY}" "--daily"
	fi
	# Un calendrier VIDE n'installe pas d'unité : ce n'est pas une faute de
	# configuration, c'est « pas de timer pour ce travail ». Seules les
	# expressions réellement utilisées sont vérifiées.
	local cal
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		cal=$(schedule_backup_calendar "${fam}")
		# L'erreur nomme ce que l'utilisateur a écrit : le drapeau s'il vient de
		# la ligne de commande, la clé sinon.
		[[ -z ${cal} ]] || schedule_check_calendar "${cal}" "$(schedule_backup_calendar_from "${fam}")"
		if ((${OPT_NO_PRUNE:-0} == 0)); then
			cal=$(schedule_prune_calendar "${fam}")
			[[ -z ${cal} ]] || schedule_check_calendar "${cal}" "$(schedule_prune_calendar_from "${fam}")"
		fi
	done
	schedule_check_span "${OPT_RANDOM_DELAY}"
	schedule_validate_archive
}

# En-tête commun des unités. Dans une unité UTILISATEUR, After/Wants sur
# network-online.target n'ont pas de sens (cible système, hors de la portée du
# gestionnaire de session) : on les omet, et le mode est dans la ligne de
# commande pour que le run sache sous quelle identité il tourne.
_schedule_unit_head() {
	local what=$1 doc=''
	doc=$(schedule_doc_url)
	printf '[Unit]\nDescription=backupsystemNG — %s\n' "${what}"
	[[ -z ${doc} ]] || printf 'Documentation=%s\n' "${doc}"
	if ! user_mode_on; then
		printf 'After=network-online.target\nWants=network-online.target\n'
	fi
}

# `--user` en tête de chaque ExecStart d'un dépôt de compte : le minuteur doit
# tourner dans le mode, pas dans celui de la machine.
schedule_exec_mode_flag() {
	if user_mode_on; then
		printf '%s\n' '--user'
	fi
}

# Documentation= pointe le README installé. Un compte a le sien sous
# ${XDG_DATA_HOME:-~/.local/share} ; vide = pas de ligne, une URL morte ne
# documente rien.
schedule_doc_url() {
	local doc
	for doc in /usr/local/share/doc/backupsystemNG/README.md \
		"${XDG_DATA_HOME:-${HOME}/.local/share}/doc/backupsystemNG/README.md"; do
		[[ -f ${doc} ]] || continue
		printf 'file://%s\n' "${doc}"
		return 0
	done
	return 0
}

_schedule_common_service() {
	local what=$1 bin=$2 conf=$3 args=$4 niceness=$5
	{
		_schedule_unit_head "${what}"
		cat <<EOF

[Service]
Type=oneshot
ExecStart="${bin}" $(schedule_exec_mode_flag) --config "${conf}" ${args}
Nice=${niceness}
IOSchedulingClass=idle
TimeoutStartSec=infinity
EOF
	}
}

schedule_emit_service_backup() {
	local fam=$1 bin conf
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	_schedule_common_service "${fam} snapshot creation" \
		"${bin}" "${conf}" "backup --quiet --only ${fam}" "10"
}

schedule_emit_service_prune() {
	local fam=$1 bin conf
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	_schedule_common_service "${fam} retention enforcement" \
		"${bin}" "${conf}" "prune --yes --quiet --only ${fam}" "19"
}

# Deux ExecStart, dans l'ordre : `archive` puis `push`. En Type=oneshot, systemd
# exécute plusieurs ExecStart l'un après l'autre et s'arrête au premier échec —
# donc pas d'envoi d'une archive qui n'a pas été écrite.
schedule_emit_service_archive() {
	local bin conf env env_line=""
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	# La substitution retire le saut de ligne final : sans ce $'\n', la ligne
	# Environment se collait au premier ExecStart.
	env=$(schedule_archive_env)
	[[ -z ${env} ]] || env_line="${env}"$'\n' 
	{
		_schedule_unit_head "archive + cloud upload"
		cat <<EOF

[Service]
Type=oneshot
${env_line}ExecStart="${bin}" $(schedule_exec_mode_flag) --config "${conf}" archive --quiet --skip-existing
ExecStart="${bin}" $(schedule_exec_mode_flag) --config "${conf}" push --quiet
Nice=10
IOSchedulingClass=idle
TimeoutStartSec=infinity
EOF
	}
}

# `--check` seulement : le service compare et écrit l'état, il n'installe
# jamais rien. L'installation reste une décision humaine (`sudo backupsystem
# update`), même quand le minuteur est armé.
schedule_emit_service_update() {
	local bin conf
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	{
		_schedule_unit_head "release watch"
		cat <<EOF

[Service]
Type=oneshot
# Pas de --quiet : un service qui n'écrit rien ne se diagnostique pas. Le journal
# du minuteur doit dire, chaque jour, ce qu'il a vu (version disponible, à jour,
# ou pas de réponse) — c'est trois lignes par jour, pas du bruit.
ExecStart="${bin}" $(schedule_exec_mode_flag) --config "${conf}" update --check
Nice=19
IOSchedulingClass=idle
TimeoutStartSec=120
EOF
	}
}

schedule_emit_update_timer() {
	# Pas de RandomizedDelaySec, contrairement aux minuteries de sauvegarde :
	# ce délai existe pour qu'un parc ne se réveille pas d'un coup sur le même
	# serveur. Une machine seule n'a personne à désynchroniser, et « 17:05 » doit
	# vouloir dire 17:05 — l'heure où l'on regarde sa machine, pas celle où elle
	# dort. Persistent=true rattrape le run si elle était éteinte.
	cat <<EOF
[Unit]
Description=backupsystemNG — release watch

[Timer]
OnCalendar=*-*-* 17:05:00
Persistent=true
Unit=$(schedule_update_unit).service

[Install]
WantedBy=timers.target
EOF
}

schedule_emit_timer() {
	local description=$1 calendar=$2 unit=$3
	cat <<EOF
[Unit]
Description=${description}

[Timer]
OnCalendar=${calendar}
RandomizedDelaySec=${OPT_RANDOM_DELAY}
Persistent=true
Unit=${unit}.service

[Install]
WantedBy=timers.target
EOF
}

schedule_emit_backup_timer() {
	local fam=$1 unit
	unit=$(schedule_backup_unit "${fam}")
	schedule_emit_timer "backupsystemNG — ${fam} snapshot" \
		"$(schedule_backup_calendar "${fam}")" "${unit}"
}

schedule_emit_archive_timer() {
	schedule_emit_timer "backupsystemNG — archive + cloud" \
		"$(schedule_archive_calendar)" "$(schedule_archive_unit)"
}

schedule_emit_prune_timer() {
	local fam=$1 unit
	unit=$(schedule_prune_unit "${fam}")
	schedule_emit_timer "backupsystemNG — ${fam} prune" \
		"$(schedule_prune_calendar "${fam}")" "${unit}"
}

# Écrit un fichier d'unité de façon atomique.
schedule_write_unit() {
	local file=$1 generator=$2
	shift 2
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "writing ${file}"
		return 0
	fi
	local tmp="${file}.tmp.$$"
	"${generator}" "$@" >"${tmp}"
	chmod 644 -- "${tmp}"
	mv -f -- "${tmp}" "${file}"
	log_info_row "unit written" "${file}"
}

# Retire un fichier d'unité s'il existe (réinstallation d'une famille
# nouvellement désactivée, --no-prune, --remove).
schedule_remove_unit() {
	local unit_dir=$1 file=$2
	[[ -e ${unit_dir}/${file} ]] || return 0
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "removing ${unit_dir}/${file}"
		return 0
	fi
	rm -f -- "${unit_dir}/${file}"
	log_info_row "unit removed" "${unit_dir}/${file}"
}

schedule_systemd_available() {
	[[ -d /run/systemd/system ]] && have_cmd systemctl || return 1
	# En --user il faut en plus un gestionnaire de session joignable : sans
	# session ni linger, `systemctl --user` répond « Failed to connect to bus »,
	# et les minuteurs ne tournent pas.
	if user_mode_on; then
		systemctl --user show-environment >/dev/null 2>&1 || return 1
	fi
	return 0
}

# systemctl, dont la sortie n'a d'intérêt qu'en cas d'échec : « Created symlink
# … » quatre fois au milieu d'un bloc aligné faisait quatre lignes de bruit.
# --verbose la rend, un échec la montre entière.
schedule_systemctl() {
	local description=$1
	shift
	if ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		ui_dry "${description} (systemctl skipped)"
		return 0
	fi
	# En --user, tout passe par le gestionnaire du compte : c'est lui qui possède
	# les unités écrites dans ~/.config/systemd/user.
	local -a base=(systemctl)
	if user_mode_on; then
		base+=(--user)
	fi
	local quoted out rc=0
	printf -v quoted '%q ' "${base[@]}" "$@"
	log_debug "${description} : ${quoted}"
	out=$("${base[@]}" "$@" 2>&1) || rc=$?
	if ((rc != 0)); then
		[[ -n ${out} ]] && printf '%s\n' "${out}" >&2
		return "${rc}"
	fi
	[[ -z ${out} ]] || log_debug "${description}: ${out}"
	return 0
}

# ---------------------------------------------------------------------------
# Ordonnanceur de repli : cron
#
# systemd n'est pas partout — Devuan, une partie de Gentoo, Alpine, les
# conteneurs. Le calendrier demandé reste le même ; ce qui change est qui
# réveille le binaire. La traduction est volontairement PARTIELLE : une
# expression qu'on ne sait pas écrire en cron est refusée en la nommant, jamais
# approximée. Un cron décalé sauvegarde à la mauvaise heure sans le dire, et
# personne ne s'en aperçoit avant d'avoir besoin du snapshot.
# ---------------------------------------------------------------------------

CRON_BEGIN="# BEGIN backupsystemNG — managed by 'bsng schedule install'; edits inside are lost"
CRON_END='# END backupsystemNG'

# Le backend est décidé UNE fois par exécution, puis relu partout. Deux tests
# indépendants finissent par répondre différemment après une mise à jour du
# système, et l'utilisateur cherche alors pourquoi `schedule status` parle de
# minuteries que `install` n'a jamais écrites.
SCHEDULE_BACKEND=""
schedule_backend() {
	if [[ -z ${SCHEDULE_BACKEND} ]]; then
		case ${OPT_SCHEDULE_BACKEND:-auto} in
		systemd)
			schedule_systemd_available ||
				die "${EX_PREFLIGHT}" "--backend systemd was asked for, but systemd is not active here (no /run/systemd/system, or no reachable manager)."
			SCHEDULE_BACKEND=systemd
			;;
		cron)
			schedule_cron_target >/dev/null ||
				die "${EX_PREFLIGHT}" "--backend cron was asked for, but no crontab was found (looked for /etc/crontabs, /etc/cron.d, /var/spool/cron/crontabs)."
			SCHEDULE_BACKEND=cron
			;;
		*)
			# auto : ce qui est INSTALLÉ d'abord. Sur une machine à systemd où
			# l'on a posé le repli cron (ou l'inverse d'un conteneur migré),
			# répondre par l'autre ordonnanceur ferait écrire ailleurs que là où
			# le run tourne — et `status` mentirait sur ce qui existe.
			if schedule_cron_installed; then
				SCHEDULE_BACKEND=cron
				printf '%s\n' "${SCHEDULE_BACKEND}"
				return 0
			fi
			if schedule_systemd_available; then
				SCHEDULE_BACKEND=systemd
			elif schedule_cron_target >/dev/null; then
				SCHEDULE_BACKEND=cron
			else
				die "${EX_PREFLIGHT}" "no scheduler on this machine: systemd is not active and no crontab exists (looked for /etc/crontabs, /etc/cron.d, /var/spool/cron/crontabs). Nothing was scheduled."
			fi
			;;
		esac
	fi
	printf '%s\n' "${SCHEDULE_BACKEND}"
}

# Où écrire, et si la ligne porte un champ utilisateur. Trois dispositions
# réelles, pas une devinette :
#   /etc/crontabs/<compte>       busybox crond (Alpine, OpenWrt) : le fichier EST
#                                le compte, donc pas de champ.
#   /etc/cron.d/<nom>            Debian, Devuan, Gentoo : une ligne par tâche,
#                                avec le compte.
#   /var/spool/cron/crontabs/…   Vixie cron là où /etc/cron.d manque.
# busybox est testé en premier : sur Alpine les deux répertoires peuvent exister,
# et cron.d n'y est pas lu par défaut.
# BSNG_CRON_FILE force le chemin (tests, installation non standard) ;
# BSNG_CRON_USER_FIELD dit s'il faut le champ utilisateur.
schedule_cron_target() { # -> "<fichier> <champ utilisateur : 1|0>"
	if [[ -n ${BSNG_CRON_FILE:-} ]]; then
		printf '%s %s\n' "${BSNG_CRON_FILE}" "${BSNG_CRON_USER_FIELD:-0}"
		return 0
	fi
	if [[ -d /etc/crontabs ]]; then
		printf '/etc/crontabs/root 0\n'
		return 0
	fi
	if [[ -d /etc/cron.d ]]; then
		printf '/etc/cron.d/backupsystemNG 1\n'
		return 0
	fi
	if [[ -d /var/spool/cron/crontabs ]]; then
		printf '/var/spool/cron/crontabs/root 0\n'
		return 0
	fi
	return 1
}

# Le bloc est-il réellement posé ? C'est la question de l'état, pas du
# matériel : elle décide du backend en mode auto et du compte rendu de `status`.
schedule_cron_installed() {
	local target file
	target=$(schedule_cron_target) || return 1
	file=${target% *}
	[[ -f ${file} ]] && grep -qF -- "${CRON_BEGIN}" "${file}"
}

# Jour de la semaine en numérotation cron (0 et 7 sont dimanche).
_schedule_cron_day() {
	case ${1,,} in
	sun | 7) printf '0' ;;
	mon) printf '1' ;;
	tue) printf '2' ;;
	wed) printf '3' ;;
	thu) printf '4' ;;
	fri) printf '5' ;;
	sat) printf '6' ;;
	*) return 1 ;;
	esac
}

# « Mon..Fri » → « 1-5 », « Mon,Wed » → « 1,3 ». Une plage qui enjambe dimanche
# (Sat..Mon) n'a pas d'équivalent direct : elle est refusée plutôt qu'écrite à
# l'envers — cron lirait « 6-1 » comme une plage vide.
_schedule_cron_dow() {
	local spec=$1 part a b
	local -a parts=() out=()
	IFS=',' read -r -a parts <<<"${spec}"
	for part in "${parts[@]}"; do
		if [[ ${part} == *..* ]]; then
			a=$(_schedule_cron_day "${part%%..*}") || return 1
			b=$(_schedule_cron_day "${part##*..}") || return 1
			((a <= b)) || return 1
			out+=("${a}-${b}")
		else
			a=$(_schedule_cron_day "${part}") || return 1
			out+=("${a}")
		fi
	done
	local IFS=','
	printf '%s' "${out[*]}"
}

# « HH:MM:SS » ou « HH:MM » → « minute heure ». Les secondes non nulles sont
# refusées : cron ne les connaît pas, et les arrondir déplacerait l'heure dite.
_schedule_cron_time() {
	local time=$1 h m s
	if [[ ${time} =~ ^([0-9]{1,2}):([0-9]{2})(:([0-9]{2}))?$ ]]; then
		h=$((10#${BASH_REMATCH[1]}))
		m=$((10#${BASH_REMATCH[2]}))
		s=$((10#${BASH_REMATCH[4]:-00}))
		((h <= 23 && m <= 59 && s == 0)) || return 1
		printf '%d %d' "${m}" "${h}"
		return 0
	fi
	# « *:MM » : chaque heure à cette minute.
	if [[ ${time} =~ ^\*:([0-9]{2})$ ]]; then
		printf '%d *' "$((10#${BASH_REMATCH[1]}))"
		return 0
	fi
	# « *:M/N » : toutes les N minutes. La liste est écrite explicitement : cron
	# ne sait pas exprimer « /N » quand le pas ne divise pas 60, et une liste
	# juste vaut mieux qu'une syntaxe qui ne se lit pas partout.
	if [[ ${time} =~ ^\*:([0-9]{1,2})/([0-9]{1,2})$ ]]; then
		local start=$((10#${BASH_REMATCH[1]})) step=$((10#${BASH_REMATCH[2]})) list='' n
		((step > 0 && step <= 60)) || return 1
		for ((n = start; n < 60; n += step)); do
			list+="${list:+,}${n}"
		done
		[[ -n ${list} ]] || return 1
		printf '%s *' "${list}"
		return 0
	fi
	return 1
}

# Calendrier systemd → cinq champs cron. Rend 1 pour tout ce qui n'est pas dans
# le sous-ensemble, et l'appelant refuse alors l'expression en la nommant.
schedule_cron_spec() {
	local expr=$1 date time dow='*' mh
	case ${expr} in
	hourly) printf '0 * * * *\n' ; return 0 ;;
	daily) printf '0 0 * * *\n' ; return 0 ;;
	weekly) printf '0 0 * * 1\n' ; return 0 ;;
	monthly) printf '0 0 1 * *\n' ; return 0 ;;
	yearly | annually) printf '0 0 1 1 *\n' ; return 0 ;;
	*) : ;;
	esac
	if [[ ${expr} =~ [[:space:]] ]]; then
		date=${expr%[[:space:]]*}
		time=${expr##*[[:space:]]}
	else
		date='*-*-*'
		time=${expr}
	fi
	case ${date} in
	'*-*-*') ;;
	*-*-*)
		# Un jour de semaine nommé, et rien d'autre : ni année, ni jour du mois.
		[[ ${date#*[[:space:]]} == '*-*-*' ]] || return 1
		dow=$(_schedule_cron_dow "${date%%[[:space:]]*}") || return 1
		;;
	*) return 1 ;;
	esac
	mh=$(_schedule_cron_time "${time}") || return 1
	printf '%s * * %s\n' "${mh}" "${dow}"
}

# Décalage d'attente, en secondes. systemd tire au hasard à chaque déclenchement ;
# cron ne sait pas le faire, et un `sleep` tiré au lancement demanderait un
# interpréteur supplémentaire sur chaque ligne. On prend donc un décalage FIXE
# par machine, tiré du nom d'hôte : l'objectif réel — ne pas faire frapper toutes
# les machines de la maison à la même seconde — est atteint, et il est reproductible.
_schedule_cron_offset() {
	local span secs h
	span=${OPT_RANDOM_DELAY:-}
	[[ -z ${span} ]] && {
		printf '0'
		return 0
	}
	case ${span} in
	*min) secs=$((${span%min} * 60)) ;;
	*s?|*s) secs=${span%s} ;;
	*m?) secs=$((${span%m} * 60)) ;;
	*h) secs=$((${span%h} * 3600)) ;;
	*d) secs=$((${span%d} * 86400)) ;;
	*) secs=900 ;;
	esac
	((secs > 0)) || {
		printf '0'
		return 0
	}
	h=$(printf '%s' "${HOST_LABEL:-$(uname -n)}" | cksum | cut -d' ' -f1)
	printf '%d' "$((h % secs))"
}

# La commande d'une tâche, identique à ce que l'unité aurait lancé : même
# binaire, même --user, même --config. %q protège les chemins à espaces, que
# /etc/cron.d accepterait mal autrement.
schedule_cron_command() {
	local -a cmd=("$(schedule_binary)")
	user_mode_on && cmd+=(--user)
	cmd+=(--config "$(schedule_conf_path)")
	cmd+=("$@")
	local delay
	delay=$(_schedule_cron_offset)
	if ((delay > 0)); then
		printf 'sleep %d; %s' "${delay}" "$(printf '%q ' "${cmd[@]}")"
	else
		printf '%s' "$(printf '%q ' "${cmd[@]}")"
	fi
}

# Le bloc géré : entre ses deux marqueurs, et rien d'autre. Le fichier peut
# contenir les tâches du système (c'est le cas de /etc/crontabs/root) : les
# réécrire serait une faute, les préserver avec un bloc reconnaissable est la
# seule façon de le retirer proprement plus tard.
schedule_cron_render() { # $1 fichier courant, $2 champ utilisateur, $3… lignes "spec|commande"
	local current=$1 userfield=$2
	shift 2
	if [[ -f ${current} ]]; then
		awk -v begin="${CRON_BEGIN}" -v end="${CRON_END}" '
			$0 == begin { skip = 1; next }
			$0 == end { skip = 0; next }
			skip != 1 { print }
		' "${current}"
	fi
	printf '%s\n' "${CRON_BEGIN}"
	# MAILTO vide : cron envoie sinon un courriel par run, depuis un compte qui
	# n'a peut-être même pas de MTA — et le binaire, lui, sait déjà notifier.
	printf 'MAILTO=""\n'
	local line
	for line in "$@"; do
		[[ -n ${line} ]] || continue
		if ((userfield != 0)); then
			printf '%s root %s\n' "${line%%|*}" "${line#*|}"
		else
			printf '%s %s\n' "${line%%|*}" "${line#*|}"
		fi
	done
	printf '%s\n' "${CRON_END}"
}

# Retrait : on garde tout sauf le bloc. Écrire un bloc vide ferait croire que
# quelque chose est installé — c'est ce que le premier jet faisait, et le
# marqueur restait dans le crontab après `schedule remove`.
schedule_cron_strip() { # $1 fichier
	local file=$1
	[[ -f ${file} ]] || return 0
	awk -v begin="${CRON_BEGIN}" -v end="${CRON_END}" '
		$0 == begin { skip = 1; next }
		$0 == end { skip = 0; next }
		skip != 1 { print }
	' "${file}"
}

# Les tâches du plan, dans l'ordre où un humain les lirait : sauvegardes, élagage,
# archive, veille des releases.
CRON_JOBS=()
schedule_cron_jobs() {
	local fam spec
	CRON_JOBS=()
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		[[ -n ${PLAN_BACKUP_CAL[${fam}]} ]] || continue
		spec=$(schedule_cron_spec "${PLAN_BACKUP_CAL[${fam}]}") ||
			die "${EX_USAGE}" "calendar '${PLAN_BACKUP_CAL[${fam}]}' (backup ${fam}) has no cron equivalent: systemd-specific syntax. Use a daily or weekly calendar (e.g. '*-*-* 02:00:00', 'Sun *-*-* 03:00:00', 'Mon..Fri *-*-* 04:30:00'), or keep --backend systemd."
		CRON_JOBS+=("${spec}|$(schedule_cron_command backup --quiet --only "${fam}")")
	done
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		[[ -n ${PLAN_PRUNE_CAL[${fam}]} ]] || continue
		spec=$(schedule_cron_spec "${PLAN_PRUNE_CAL[${fam}]}") ||
			die "${EX_USAGE}" "calendar '${PLAN_PRUNE_CAL[${fam}]}' (prune ${fam}) has no cron equivalent: systemd-specific syntax."
		CRON_JOBS+=("${spec}|$(schedule_cron_command prune --yes --quiet --only "${fam}")")
	done
	if [[ -n ${PLAN_ARCHIVE_CAL} ]]; then
		spec=$(schedule_cron_spec "${PLAN_ARCHIVE_CAL}") ||
			die "${EX_USAGE}" "calendar '${PLAN_ARCHIVE_CAL}' (archive) has no cron equivalent: systemd-specific syntax."
		# Deux commandes, une seule ligne : `archive` puis `push`, et le second ne
		# part que si le premier a réussi — même règle que les deux ExecStart.
		local archive_cmd push_cmd
		archive_cmd=$(schedule_cron_command archive --quiet --skip-existing)
		push_cmd=$(printf '%q' "$(schedule_binary)")
		user_mode_on && push_cmd+=" --user"
		push_cmd+=" --config $(printf '%q' "$(schedule_conf_path)") push --quiet"
		CRON_JOBS+=("${spec}|${archive_cmd} && ${push_cmd}")
	fi
	if ((PLAN_UPDATE != 0)); then
		CRON_JOBS+=("5 17 * * *|$(schedule_cron_command update --check)")
	fi
}

# Écrit (ou retire) le bloc, en préservant tout ce qui n'est pas à nous.
schedule_cron_apply() { # $1 write|remove
	local action=$1 target file userfield tmp
	target=$(schedule_cron_target) || die "${EX_PREFLIGHT}" "no crontab to write."
	file=${target% *}
	userfield=${target##* }
	if [[ ${action} == remove ]]; then
		if [[ ! -f ${file} ]]; then
			log_info_row "cron" "nothing to remove (${file} does not exist)"
			return 0
		fi
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "removing the backupsystemNG block from ${file}"
			return 0
		fi
		tmp="${file}.tmp.$$"
		if ! { schedule_cron_strip "${file}" >"${tmp}" && mv -f -- "${tmp}" "${file}"; }; then
			die "${EX_PREFLIGHT}" "cannot rewrite ${file}"
		fi
		log_info_row "cron removed" "${file}"
		return 0
	fi
	local -a jobs=()
	schedule_cron_jobs
	jobs=("${CRON_JOBS[@]}")
	if ((${#jobs[@]} == 0)); then
		log_info "nothing to schedule: the plan is empty"
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "writing ${#jobs[@]} job(s) into ${file}"
		local line
		for line in "${jobs[@]}"; do
			ui_say "  ${line%%|*} ${line#*|}"
		done
		return 0
	fi
	mkdir -p -- "$(dirname -- "${file}")" 2>/dev/null || true
	tmp="${file}.tmp.$$"
	if ! { schedule_cron_render "${file}" "${userfield}" "${jobs[@]}" >"${tmp}" &&
		chmod 644 -- "${tmp}" &&
		mv -f -- "${tmp}" "${file}"; }; then
		die "${EX_PREFLIGHT}" "cannot write ${file}"
	fi
	log_info_row "cron written" "${file}"
	ui_kv "jobs" "$(plural "${#jobs[@]}" entry entries)"
	local line
	for line in "${jobs[@]}"; do
		ui_kv "${line%%|*}" "${line#*|}"
	done
}

schedule_backup_enabled() {
	local fam=$1
	is_true "${CFG[BACKUP_${fam^^}]:-true}"
}

# Même cadre que les autres commandes : un titre au début, un à la fin.
# `show` n'en a pas : sa sortie EST le texte des unités (comme `config show`),
# et un titre y entrerait dans un fichier redirigé.
schedule_start_title() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank
}

schedule_end_title() {
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
}

# Répertoire des unités. Un compte écrit les SIENNES, dans son home, et les
# pilote par `systemctl --user` : /etc/systemd/system lui est fermé, et y écrire
# demanderait précisément le root que le mode supprime. --unit-dir (ou
# BSNG_UNIT_DIR) reste prioritaire quand il est donné.
schedule_unit_dir() {
	if user_mode_on && ((${OPT_UNIT_DIR_SET:-0} == 0)); then
		printf '%s/systemd/user\n' "${XDG_CONFIG_HOME:-${HOME}/.config}"
		return 0
	fi
	printf '%s\n' "${OPT_UNIT_DIR}"
}

# Le plan : ce qui SERAIT installé, décidé une seule fois et dit à l'utilisateur.
# Les deux ordonnanceurs (systemd, cron) le consomment — deux boucles qui rejugent
# les mêmes conditions finissent toujours par diverger, et c'est l'utilisateur qui
# découvre l'écart dans `systemctl list-timers` ou dans son crontab.
declare -gA PLAN_BACKUP_CAL=()
declare -gA PLAN_PRUNE_CAL=()
PLAN_ARCHIVE_CAL=""
PLAN_UPDATE=0
schedule_plan() {
	local fam
	PLAN_BACKUP_CAL=()
	PLAN_PRUNE_CAL=()
	PLAN_ARCHIVE_CAL=$(schedule_archive_calendar)
	PLAN_UPDATE=0
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		PLAN_BACKUP_CAL[${fam}]=""
		PLAN_PRUNE_CAL[${fam}]=""
		if ! schedule_backup_enabled "${fam}"; then
			# Une famille que cette configuration n'écrit pas : ni sauvegarde ni
			# élagage, quel que soit le calendrier d'élagage. La politique de
			# rétention vieillit des snapshots de CE dépôt ; une famille jamais
			# écrite ici n'en a aucun, et une famille arrêtée après usage se
			# nettoie à la main (`delete backups`) — une unité qui tourne pour
			# ne rien faire est un mensonge dans `systemctl list-timers`.
			ui_kv "backup ${fam}" "not installed (BACKUP_${fam^^}=false)"
			ui_kv "prune ${fam}" "not installed (BACKUP_${fam^^}=false)"
			continue
		fi
		if [[ -z $(schedule_backup_calendar "${fam}") ]]; then
			ui_kv "backup ${fam}" "not installed ($(schedule_backup_calendar_from "${fam}") is empty)"
		else
			PLAN_BACKUP_CAL[${fam}]=$(schedule_backup_calendar "${fam}")
			ui_kv "backup ${fam}" "${PLAN_BACKUP_CAL[${fam}]}"
		fi
		if ((${OPT_NO_PRUNE:-0} != 0)); then
			ui_kv "prune ${fam}" "disabled (--no-prune)"
		elif [[ -z $(schedule_prune_calendar "${fam}") ]]; then
			ui_kv "prune ${fam}" "not installed ($(schedule_prune_calendar_from "${fam}") is empty)"
		else
			PLAN_PRUNE_CAL[${fam}]=$(schedule_prune_calendar "${fam}")
			ui_kv "prune ${fam}" "${PLAN_PRUNE_CAL[${fam}]}"
		fi
	done
	if [[ -n ${PLAN_ARCHIVE_CAL} ]]; then
		ui_kv "archive + push" "${PLAN_ARCHIVE_CAL}"
	elif ((${OPT_NO_ARCHIVE:-0} != 0)); then
		ui_kv "archive + push" "disabled (--no-archive)"
	else
		ui_kv "archive + push" "not installed (ARCHIVE_CALENDAR is empty)"
	fi
	if [[ ${CFG[UPDATE_CHECK]:-notice} == off ]]; then
		ui_kv "release watch" "not installed (UPDATE_CHECK=off)"
	else
		PLAN_UPDATE=1
		ui_kv "release watch" "daily 17:05 (check only)"
	fi
}

schedule_install() {
	# --json décrit un PLAN : sans --dry-run il faudrait rendre compte de chaque
	# écriture et de chaque activation, ce qu'un objet unique ne ferait pas
	# honnêtement. Même règle que `prune --json`.
	if ((${OPT_JSON:-0} != 0)) && ((${OPT_DRY_RUN:-0} == 0)); then
		die "${EX_USAGE}" "schedule install --json describes a plan: add --dry-run (or drop --json to install)."
	fi
	schedule_start_title
	schedule_load_config
	schedule_validate

	local backend
	backend=$(schedule_backend)
	local unit_dir
	unit_dir=$(schedule_unit_dir)
	if [[ ${backend} == cron ]]; then
		# Aucune unité à écrire : créer /etc/systemd/system sur une machine
		# sans systemd laisserait un répertoire qui ne sert à rien.
		unit_dir=""
	elif [[ ! -d ${unit_dir} ]]; then
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "mkdir -p ${unit_dir}"
		else
			mkdir -p -- "${unit_dir}" || die "${EX_PREFLIGHT}" "cannot create ${unit_dir}"
		fi
	fi

	# INFO comme le reste du bloc : « >>> » était le seul endroit de la sortie
	# avec une autre étiquette, et le cadre horodaté dit déjà où l'on en est.
	if [[ ${backend} == cron ]]; then
		log_info "installing the cron schedule (systemd is not active here)"
	else
		log_info "installing the systemd schedule"
	fi
	schedule_plan
	local fam archive_unit backup_unit prune_unit update_unit
	local -a backup_timers=() prune_timers=() archive_timers=() update_timers=()
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		[[ -n ${PLAN_BACKUP_CAL[${fam}]} ]] && backup_timers+=("$(schedule_backup_unit "${fam}").timer")
		[[ -n ${PLAN_PRUNE_CAL[${fam}]} ]] && prune_timers+=("$(schedule_prune_unit "${fam}").timer")
	done
	archive_unit=$(schedule_archive_unit)
	[[ -n ${PLAN_ARCHIVE_CAL} ]] && archive_timers+=("${archive_unit}.timer")
	update_unit=$(schedule_update_unit)
	((PLAN_UPDATE != 0)) && update_timers+=("${update_unit}.timer")
	local sfx
	sfx=$(schedule_unit_suffix)
	if [[ -n ${sfx} ]]; then
		# Les noms ne sont plus les mêmes que ceux de la configuration par défaut
		# du mode : le dire ici évite de chercher longtemps dans systemctl.
		local why=''
		[[ -n $(schedule_conf_suffix) ]] && why='secondary configuration'
		user_mode_on && why="${why:+${why} · }mode --user"
		ui_kv "unit suffix" "${sfx} (${why})"
	fi
	ui_kv "random delay" "${OPT_RANDOM_DELAY}"
	if [[ ${backend} == cron ]]; then
		ui_kv "directory" "$(schedule_cron_target | cut -d' ' -f1)"
	else
		ui_kv "directory" "${unit_dir}"
	fi

	if [[ ${backend} == cron ]]; then
		if ((${OPT_JSON:-0} != 0)); then
			local -a jobs=()
			schedule_cron_jobs
			jobs=("${CRON_JOBS[@]}")
			local first=1 item
			printf '{"backend":"cron","file":"%s","jobs":%d,"entries":[' \
				"$(json_escape "$(schedule_cron_target | cut -d' ' -f1)")" "${#jobs[@]}"
			for item in "${jobs[@]}"; do
				((first == 1)) || printf ','
				first=0
				printf '"%s"' "$(json_escape "${item%%|*} ${item#*|}")"
			done
			printf ']}\n'
			schedule_end_title
			return "${EX_OK}"
		fi
		schedule_cron_apply write
		schedule_end_title
		return "${EX_OK}"
	fi

	if ((${OPT_JSON:-0} != 0)); then
		# Un plan, en une ligne : les minuteries qui SERAIENT installées, et
		# celles qui seraient retirées (une unité présente qui n'est plus dans
		# le plan). La TUI ne demande « installer ? » que s'il y a une action —
		# un plan vide qui retirerait quelque chose n'en est pas un.
		local -a planned=("${backup_timers[@]}" "${prune_timers[@]}" "${archive_timers[@]}" "${update_timers[@]}")
		local -a stale=()
		local u f
		for fam in "${SCHEDULE_FAMILIES[@]}"; do
			for u in "$(schedule_backup_unit "${fam}")" "$(schedule_prune_unit "${fam}")"; do
				# Dans le plan ? Alors rien à retirer pour cette unité.
				local -i in_plan=0
				for f in "${planned[@]}"; do
					[[ ${f} == "${u}.timer" ]] && in_plan=1
				done
				((in_plan != 0)) && continue
				for f in "${u}.timer" "${u}.service"; do
					[[ -e ${unit_dir}/${f} ]] && stale+=("${f}")
				done
			done
		done
		local -i in_plan=0
		for f in "${planned[@]}"; do
			[[ ${f} == "$(schedule_archive_unit).timer" ]] && in_plan=1
		done
		if ((in_plan == 0)); then
			for f in "$(schedule_archive_unit).timer" "$(schedule_archive_unit).service"; do
				[[ -e ${unit_dir}/${f} ]] && stale+=("${f}")
			done
		fi
		in_plan=0
		for f in "${planned[@]}"; do
			[[ ${f} == "${update_unit}.timer" ]] && in_plan=1
		done
		if ((in_plan == 0)); then
			for f in "${update_unit}.timer" "${update_unit}.service"; do
				[[ -e ${unit_dir}/${f} ]] && stale+=("${f}")
			done
		fi
		local first=1 item
		printf '{"unit_dir":"%s","timers":%d,"removals":%d,"units":[' \
			"$(json_escape "${unit_dir}")" "${#planned[@]}" "${#stale[@]}"
		for item in "${planned[@]}"; do
			((first == 1)) || printf ','
			first=0
			printf '"%s"' "$(json_escape "${item}")"
		done
		printf '],"remove":['
		first=1
		for item in "${stale[@]}"; do
			((first == 1)) || printf ','
			first=0
			printf '"%s"' "$(json_escape "${item}")"
		done
		printf ']}\n'
		schedule_end_title
		return "${EX_OK}"
	fi

	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		backup_unit=$(schedule_backup_unit "${fam}")
		prune_unit=$(schedule_prune_unit "${fam}")
		if [[ -n ${PLAN_BACKUP_CAL[${fam}]} ]]; then
			schedule_write_unit "${unit_dir}/${backup_unit}.service" \
				schedule_emit_service_backup "${fam}"
			schedule_write_unit "${unit_dir}/${backup_unit}.timer" \
				schedule_emit_backup_timer "${fam}"
		else
			schedule_remove_unit "${unit_dir}" "${backup_unit}.service"
			schedule_remove_unit "${unit_dir}" "${backup_unit}.timer"
		fi
		if [[ -n ${PLAN_PRUNE_CAL[${fam}]} ]]; then
			schedule_write_unit "${unit_dir}/${prune_unit}.service" \
				schedule_emit_service_prune "${fam}"
			schedule_write_unit "${unit_dir}/${prune_unit}.timer" \
				schedule_emit_prune_timer "${fam}"
		else
			schedule_remove_unit "${unit_dir}" "${prune_unit}.service"
			schedule_remove_unit "${unit_dir}" "${prune_unit}.timer"
		fi
	done
	if [[ -n ${PLAN_ARCHIVE_CAL} ]]; then
		schedule_write_unit "${unit_dir}/${archive_unit}.service" \
			schedule_emit_service_archive
		schedule_write_unit "${unit_dir}/${archive_unit}.timer" \
			schedule_emit_archive_timer
	else
		schedule_remove_unit "${unit_dir}" "${archive_unit}.service"
		schedule_remove_unit "${unit_dir}" "${archive_unit}.timer"
	fi
	if [[ ${CFG[UPDATE_CHECK]:-notice} == off ]]; then
		schedule_remove_unit "${unit_dir}" "${update_unit}.service"
		schedule_remove_unit "${unit_dir}" "${update_unit}.timer"
	else
		schedule_write_unit "${unit_dir}/${update_unit}.service" \
			schedule_emit_service_update
		schedule_write_unit "${unit_dir}/${update_unit}.timer" \
			schedule_emit_update_timer
	fi

	# Une planification `--user` d'avant le marqueur de mode porte le nom nu : la
	# désarmer et l'effacer AVANT d'armer la nouvelle, sinon deux minuteries
	# tourneraient pour la même famille. Fait ici, avant daemon-reload, pour que
	# la disparition et l'apparition soient prises en compte ensemble.
	if ((${OPT_DRY_RUN:-0} == 0)) && [[ ${backend} != cron ]]; then
		schedule_drop_legacy_units "${unit_dir}"
	fi

	# --dry-run ne touche à RIEN : l'écriture des unités était déjà sautée, pas
	# l'activation — un « essai » laissait donc des minuteries armées, et il
	# n'existait aucun moyen de montrer un plan sans l'appliquer.
	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && ((${OPT_DRY_RUN:-0} == 0)); then
		if ! schedule_systemd_available; then
			die "${EX_PREFLIGHT}" "systemd is not active (${unit_dir}): units written but not enabled."
		fi
		if ! schedule_systemctl "reloading systemd" daemon-reload; then
			die "${EX_PREFLIGHT}" "systemctl daemon-reload failed."
		fi
		if ((${OPT_NO_ENABLE:-0} == 0)); then
			local timer
			for timer in "${backup_timers[@]}" "${prune_timers[@]}" "${archive_timers[@]}" "${update_timers[@]}"; do
				if ! schedule_systemctl "enabling ${timer}" enable --now "${timer}"; then
					die "${EX_PREFLIGHT}" "systemctl enable failed for ${timer} (unit directory outside the systemd path?)."
				fi
				log_info_row "timer enabled" "${timer}"
			done
		else
			log_info "timers not enabled (--no-enable)"
		fi
	elif ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		log_info "timers not enabled (--no-systemctl)"
	else
		log_info "nothing enabled (--dry-run)"
	fi

	local -i installed=$(( ${#backup_timers[@]} + ${#prune_timers[@]} + ${#archive_timers[@]} + ${#update_timers[@]} ))
	# En simulation, « installed » serait faux : rien n'a été écrit ni activé.
	if ((${OPT_DRY_RUN:-0} != 0)); then
		log_ok_row "schedule (dry run)" "$(plural "${installed}" timer) · ${unit_dir}"
	else
		log_ok_row "schedule installed" "$(plural "${installed}" timer) · ${unit_dir}"
	fi
	# Aucun timer installé : il n'y a ni état à consulter ni prochaine exécution
	# à voir. Les deux conseils ne servent que s'il y a quelque chose à regarder.
	if ((installed > 0)); then
		ui_say ""
		if user_mode_on; then
			ui_say "Check:  backupsystem --user schedule status"
			ui_say "Next runs:  systemctl --user list-timers 'backupsystem-*'"
		else
			ui_say "Check:  backupsystem schedule status"
			ui_say "Next runs:  systemctl list-timers 'backupsystem-*'"
		fi
	fi
	schedule_end_title
	return "${EX_OK}"
}

# Ce que CETTE configuration possède : les noms d'aujourd'hui, puis ceux d'avant
# le marqueur de mode. C'est la liste blanche de `--timer` — un nom absent d'ici
# (faute de frappe, unité d'une autre configuration) est refusé, jamais retiré
# par ressemblance.
schedule_known_units() {
	local fam
	local -a fams=("${SCHEDULE_FAMILIES[@]}")
	((${#fams[@]} > 0)) || fams=(system data)
	for fam in "${fams[@]}"; do
		printf '%s\n' "$(schedule_backup_unit "${fam}")" "$(schedule_prune_unit "${fam}")"
	done
	printf '%s\n' "$(schedule_archive_unit)" "$(schedule_update_unit)"
	schedule_legacy_units
}

# Traduit un nom écrit à la main en nom d'unité de cette configuration.
# `backup-data`, `backupsystem-backup-data`, `backupsystem-backup-data.timer`
# désignent la même paire : la forme courte est celle qui se tape, la longue
# celle que `ls` montre. Le suffixe de mode est essayé aussi, pour que
# `backup-data` marche en `--user` comme en root.
schedule_resolve_unit() {
	local want=$1 known suf try
	want=${want%.timer}
	want=${want%.service}
	want=${want#backupsystem-}
	suf=$(schedule_unit_suffix)
	while IFS= read -r known; do
		[[ -n ${known} ]] || continue
		for try in "backupsystem-${want}" "backupsystem-${want}${suf}"; do
			if [[ ${known} == "${try}" ]]; then
				printf '%s\n' "${known}"
				return 0
			fi
		done
	done < <(schedule_known_units)
	return 1
}

schedule_remove() {
	schedule_start_title
	schedule_load_config
	if [[ $(schedule_backend) == cron ]]; then
		schedule_cron_apply remove
		schedule_end_title
		return "${EX_OK}"
	fi
	local unit_dir
	unit_dir=$(schedule_unit_dir)
	local -a timers=() files=() bases=()
	local fam unit

	# --timer : « celles-ci ». Sans nom, tout part — le comportement d'avant.
	# Le nom choisi est confronté à ce que cette configuration possède.
	if ((${#OPT_TIMERS[@]} > 0)); then
		local want got
		for want in "${OPT_TIMERS[@]}"; do
			if ! got=$(schedule_resolve_unit "${want}"); then
				die "${EX_USAGE}" "no unit of this configuration matches '${want}' (known: $(schedule_known_units | tr '\n' ' '))"
			fi
			in_array "${got}" "${bases[@]}" || bases+=("${got}")
		done
	else
		for fam in "${SCHEDULE_FAMILIES[@]}"; do
			bases+=("$(schedule_backup_unit "${fam}")" "$(schedule_prune_unit "${fam}")")
		done
		bases+=("$(schedule_archive_unit)" "$(schedule_update_unit)")
		# Une planification d'AVANT le marqueur de mode porte encore le nom nu
		# dans le répertoire du compte : `remove` la retire aussi, sinon elle
		# continuerait de tourner après un « schedule removed » qui aurait l'air
		# complet. Seules les unités présentes entrent dans la liste — sinon le
		# bilan annoncerait des timers absents.
		while IFS= read -r unit; do
			[[ -n ${unit} ]] || continue
			[[ -e ${unit_dir}/${unit}.timer || -e ${unit_dir}/${unit}.service ]] || continue
			in_array "${unit}" "${bases[@]}" || bases+=("${unit}")
		done < <(schedule_legacy_units)
	fi
	for unit in "${bases[@]}"; do
		timers+=("${unit}.timer")
		files+=("${unit}.timer" "${unit}.service")
	done

	# --dry-run : dire ce qui partirait, ne rien toucher. Un retrait « pour voir »
	# qui désarme les minuteries serait le pire des essais.
	if ((${OPT_DRY_RUN:-0} != 0)); then
		local -i would=0
		for unit in "${bases[@]}"; do
			if [[ -e ${unit_dir}/${unit}.timer || -e ${unit_dir}/${unit}.service ]]; then
				ui_dry_row "would remove" "${unit}.timer (+ .service)"
				would=$((would + 1))
			else
				log_info_row "timer not installed" "${unit}.timer"
			fi
		done
		log_ok_row "schedule remove (dry run)" "$(plural "${would}" "unit" "units") · ${unit_dir}"
		schedule_end_title
		return "${EX_OK}"
	fi

	# Seuls les timers RÉELLEMENT installés sont désarmés : `systemctl disable`
	# sur un timer absent écrit « Failed to disable unit: … does not exist » sur
	# la sortie d'erreur, au milieu d'un retrait qui se passe bien. Et on le dit
	# en clair, une fois par timer, plutôt que de laisser un « failed ».
	local timer file
	local -a installed_timers=()
	for timer in "${timers[@]}"; do
		if [[ -e ${unit_dir}/${timer} ]]; then
			installed_timers+=("${timer}")
		else
			log_info_row "timer not installed" "${timer}"
		fi
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		for timer in "${installed_timers[@]}"; do
			schedule_systemctl "disabling ${timer}" disable --now "${timer}" || true
		done
	fi

	# Le bilan compte ce qui a été RETIRÉ, pas ce qu'on a essayé de retirer.
	local -i removed=0
	for file in "${files[@]}"; do
		if [[ -e ${unit_dir}/${file} ]]; then
			schedule_remove_unit "${unit_dir}" "${file}"
			removed=$((removed + 1))
		fi
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		schedule_systemctl "reloading systemd" daemon-reload
	fi
	log_ok_row "schedule removed" "$(plural "${#installed_timers[@]}" timer) · $(plural "${removed}" "unit file") · ${unit_dir}"
	schedule_end_title
	return "${EX_OK}"
}

schedule_show() {
	schedule_load_config
	schedule_validate
	if [[ $(schedule_backend) == cron ]]; then
		local target file
		target=$(schedule_cron_target) || die "${EX_PREFLIGHT}" "no crontab to show."
		file=${target% *}
		schedule_plan >/dev/null
		ui_say "# ${file}"
		if [[ -f ${file} ]] && grep -qF -- "${CRON_BEGIN}" "${file}"; then
			ui_say "# installed: the block below is what cron reads"
		else
			ui_say "# not installed yet (schedule install would write the block below)"
		fi
		local -a jobs=()
		schedule_cron_jobs
		jobs=("${CRON_JOBS[@]}")
		schedule_cron_render /dev/null "${target##* }" "${jobs[@]}"
		return "${EX_OK}"
	fi

	local unit_dir
	unit_dir=$(schedule_unit_dir)
	local fam backup_unit prune_unit archive_unit archive_cal
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		backup_unit=$(schedule_backup_unit "${fam}")
		prune_unit=$(schedule_prune_unit "${fam}")
		# Même décision qu'à l'installation : ce qui n'a pas de calendrier (ou
		# une famille désactivée) n'apparaît pas comme une unité à installer.
		if ! schedule_backup_enabled "${fam}"; then
			ui_say "# ${unit_dir}/${backup_unit}.service: not installed (BACKUP_${fam^^}=false)"
			ui_say "# ${unit_dir}/${prune_unit}.service: not installed (BACKUP_${fam^^}=false)"
			continue
		fi
		if [[ -z $(schedule_backup_calendar "${fam}") ]]; then
			ui_say "# ${unit_dir}/${backup_unit}.service: not installed (SCHEDULE_${fam^^}_CALENDAR is empty)"
		else
			ui_say "# ${unit_dir}/${backup_unit}.service"
			schedule_emit_service_backup "${fam}"
			ui_say ""
			ui_say "# ${unit_dir}/${backup_unit}.timer"
			schedule_emit_backup_timer "${fam}"
		fi
		if ((${OPT_NO_PRUNE:-0} != 0)); then
			ui_say ""
			ui_say "# ${unit_dir}/${prune_unit}.service: disabled (--no-prune)"
		elif [[ -z $(schedule_prune_calendar "${fam}") ]]; then
			ui_say ""
			ui_say "# ${unit_dir}/${prune_unit}.service: not installed (PRUNE_${fam^^}_CALENDAR is empty)"
		else
			ui_say ""
			ui_say "# ${unit_dir}/${prune_unit}.service"
			schedule_emit_service_prune "${fam}"
			ui_say ""
			ui_say "# ${unit_dir}/${prune_unit}.timer"
			schedule_emit_prune_timer "${fam}"
		fi
		done
	archive_unit=$(schedule_archive_unit)
	archive_cal=$(schedule_archive_calendar)
	ui_say ""
	if [[ -n ${archive_cal} ]]; then
		ui_say "# ${unit_dir}/${archive_unit}.service"
		schedule_emit_service_archive
		ui_say ""
		ui_say "# ${unit_dir}/${archive_unit}.timer"
		schedule_emit_archive_timer
	elif ((${OPT_NO_ARCHIVE:-0} != 0)); then
		ui_say "# ${unit_dir}/${archive_unit}.service: disabled (--no-archive)"
	else
		ui_say "# ${unit_dir}/${archive_unit}.service: not installed (ARCHIVE_CALENDAR is empty)"
	fi
	return "${EX_OK}"
}

schedule_status() {
	schedule_start_title
	schedule_load_config
	if [[ $(schedule_backend) == cron ]]; then
		local target file
		target=$(schedule_cron_target) || die "${EX_PREFLIGHT}" "no crontab to read."
		file=${target% *}
		ui_kv "scheduler" "cron (no systemd)"
		ui_kv "file" "${file}"
		if [[ ! -f ${file} ]]; then
			ui_info "no crontab file yet: nothing is scheduled"
			schedule_end_title
			return "${EX_OK}"
		fi
		local -i count
		count=$(awk -v begin="${CRON_BEGIN}" -v end="${CRON_END}" '
			$0 == begin { inblock = 1; next }
			$0 == end { inblock = 0; next }
			inblock == 1 && $0 !~ /^MAILTO=/ && $0 !~ /^#/ { n++ }
			END { print n + 0 }
		' "${file}")
		if ((count == 0)); then
			ui_info "no backupsystemNG block in ${file}: nothing is scheduled"
		else
			ui_kv "entries" "$(plural "${count}" entry entries)"
			if ! have_cmd crond && ! have_cmd cron; then
				ui_warn "no cron daemon found on this machine: the entries exist but nothing will run them"
			fi
		fi
		schedule_end_title
		return "${EX_OK}"
	fi
	local unit_dir
	unit_dir=$(schedule_unit_dir)
	local -a files=()
	local fam unit
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		unit=$(schedule_backup_unit "${fam}")
		files+=("${unit}.service" "${unit}.timer")
		unit=$(schedule_prune_unit "${fam}")
		files+=("${unit}.service" "${unit}.timer")
	done
	unit=$(schedule_archive_unit)
	files+=("${unit}.service" "${unit}.timer")
	# La veille des releases vit dans le même répertoire : `status` dit ce qui
	# est POSÉ, pas ce que la politique voudrait — les deux ensemble, sinon on
	# croit le minuteur absent alors qu'il tourne (ou l'inverse).
	unit=$(schedule_update_unit)
	files+=("${unit}.service" "${unit}.timer")
	local file
	local -i present=0
	for file in "${files[@]}"; do
		if [[ -f ${unit_dir}/${file} ]]; then
			present=$((present + 1))
			ui_kv "file" "${unit_dir}/${file}"
		fi
	done
	if ((present == 0)); then
		ui_info "no unit installed in ${unit_dir}"
		schedule_end_title
		return "${EX_OK}"
	fi
	if ! schedule_systemd_available; then
		ui_warn "systemd is not active: timer state unavailable"
		schedule_end_title
		return "${EX_OK}"
	fi
	if ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		schedule_end_title
		return "${EX_OK}"
	fi
	local timer
	# Même gestionnaire qu'à l'installation : le système pour un run root, la
	# session du compte pour --user. Sans le préfixe, un run de compte lisait
	# l'état d'unités système qui portent le même nom et annonçait « enabled »
	# pour des minuteurs que le compte n'a jamais activés.
	local -a sc=(systemctl)
	if user_mode_on; then
		sc+=(--user)
	fi
	for timer in "${files[@]}"; do
		[[ ${timer} == *.timer ]] || continue
		if [[ -f ${unit_dir}/${timer} ]]; then
			local enabled active
			enabled=$("${sc[@]}" is-enabled "${timer}" 2>/dev/null) || enabled="not installed"
			active=$("${sc[@]}" is-active "${timer}" 2>/dev/null) || active="inactive"
			ui_kv "${timer}" "${enabled} / ${active}"
		fi
	done
	ui_say ""
	# Le gestionnaire du compte en mode --user : lister les minuteries système
	# y montrerait celles de la machine, pas celles que ce run vient d'écrire.
	if user_mode_on; then
		systemctl --user list-timers --all --no-pager 'backupsystem-*' 2>/dev/null || true
	else
		systemctl list-timers --all --no-pager 'backupsystem-*' 2>/dev/null || true
	fi
	schedule_end_title
	return "${EX_OK}"
}

cmd_schedule() {
	# Familles planifiables, décidées à l'APPEL : les modules sont sourcés avant
	# l'analyse des options, donc une décision prise au chargement ignorerait
	# --user. Un compte ne crée pas d'unité système ; l'écrire quand même
	# produirait un minuteur qui échoue chaque nuit.
	if user_mode_on; then
		SCHEDULE_FAMILIES=(data)
	else
		SCHEDULE_FAMILIES=(system data)
	fi
	local action=${ARGS[0]:-status}
	# --timer nomme des unités à RETIRER : l'accepter pour `install` laisserait
	# croire qu'une installation peut être partielle, alors que c'est le
	# calendrier qui décide de ce qui existe.
	if ((${#OPT_TIMERS[@]} > 0)) && [[ ${action} != remove && ${action} != uninstall ]]; then
		die "${EX_USAGE}" "--timer goes with 'schedule remove' (it names the units to remove; 'install' decides from the calendars)."
	fi
	case ${action} in
	install)
		require_admin_or_user
		schedule_install
		;;
	remove | uninstall)
		require_admin_or_user
		schedule_remove
		;;
	show)
		schedule_show
		;;
	status)
		schedule_status
		;;
	*)
		die "${EX_USAGE}" "unknown action: ${action} (install, remove, show, status)"
		;;
	esac
}
