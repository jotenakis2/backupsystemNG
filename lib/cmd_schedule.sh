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
	if [[ -r ${file} ]]; then
		config_load "${file}"
		config_validate
	else
		config_defaults
	fi
}

schedule_backup_unit() {
	printf 'backupsystem-backup-%s\n' "$1"
}

schedule_prune_unit() {
	printf 'backupsystem-prune-%s\n' "$1"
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

# Calendrier de sauvegarde d'une famille : --calendar puis --daily écrasent les
# deux familles (un seul horaire voulu), sinon la clé de CETTE famille décide.
schedule_backup_calendar() {
	local fam=$1 key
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

schedule_prune_calendar() {
	local fam=$1 key
	if [[ -n ${OPT_PRUNE_CALENDAR:-} ]]; then
		printf '%s\n' "${OPT_PRUNE_CALENDAR}"
		return 0
	fi
	key="PRUNE_${fam^^}_CALENDAR"
	printf '%s\n' "${CFG[${key}]:-}"
}

schedule_validate() {
	local fam
	if ((${OPT_DAILY_SET:-0} != 0)); then
		schedule_check_time "${OPT_DAILY}" "--daily"
	fi
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		schedule_check_calendar "$(schedule_backup_calendar "${fam}")" \
			"SCHEDULE_${fam^^}_CALENDAR"
		if ((${OPT_NO_PRUNE:-0} == 0)); then
			schedule_check_calendar "$(schedule_prune_calendar "${fam}")" \
				"PRUNE_${fam^^}_CALENDAR"
		fi
	done
	schedule_check_span "${OPT_RANDOM_DELAY}"
}

_schedule_common_service() {
	local what=$1 bin=$2 conf=$3 args=$4 niceness=$5
	cat <<EOF
[Unit]
Description=backupsystemNG — ${what}
Documentation=file:///usr/local/share/doc/backupsystemNG/README.md
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart="${bin}" --config "${conf}" ${args}
Nice=${niceness}
IOSchedulingClass=idle
TimeoutStartSec=infinity
EOF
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
	log_info "unit written: ${file}"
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
	log_info "unit removed: ${unit_dir}/${file}"
}

schedule_systemd_available() {
	[[ -d /run/systemd/system ]] && have_cmd systemctl
}

schedule_systemctl() {
	local description=$1
	shift
	if ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		ui_dry "${description} (systemctl skipped)"
		return 0
	fi
	run_cmd "" "${description}" systemctl "$@"
}

schedule_backup_enabled() {
	local fam=$1
	is_true "${CFG[BACKUP_${fam^^}]:-true}"
}

schedule_install() {
	schedule_load_config
	schedule_validate

	local unit_dir=${OPT_UNIT_DIR}
	if [[ ! -d ${unit_dir} ]]; then
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "mkdir -p ${unit_dir}"
		else
			mkdir -p -- "${unit_dir}" || die "${EX_PREFLIGHT}" "cannot create ${unit_dir}"
		fi
	fi

	ui_step "installing the systemd schedule"
	local fam backup_unit prune_unit
	local -a backup_timers=() prune_timers=()
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		backup_unit=$(schedule_backup_unit "${fam}")
		prune_unit=$(schedule_prune_unit "${fam}")
		if schedule_backup_enabled "${fam}"; then
			ui_kv "backup ${fam}" "$(schedule_backup_calendar "${fam}")"
			backup_timers+=("${backup_unit}.timer")
		else
			# Le dire, et retirer une unité précédemment installée : sinon
			# « désactivée » continuerait de copier chaque semaine.
			ui_kv "backup ${fam}" "not installed (BACKUP_${fam^^}=false)"
			schedule_remove_unit "${unit_dir}" "${backup_unit}.service"
			schedule_remove_unit "${unit_dir}" "${backup_unit}.timer"
		fi
		if ((${OPT_NO_PRUNE:-0} == 0)); then
			ui_kv "prune ${fam}" "$(schedule_prune_calendar "${fam}")"
			prune_timers+=("${prune_unit}.timer")
		else
			ui_kv "prune ${fam}" "disabled (--no-prune)"
		fi
	done
	ui_kv "random delay" "${OPT_RANDOM_DELAY}"
	ui_kv "directory" "${unit_dir}"

	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		backup_unit=$(schedule_backup_unit "${fam}")
		prune_unit=$(schedule_prune_unit "${fam}")
		if schedule_backup_enabled "${fam}"; then
			schedule_write_unit "${unit_dir}/${backup_unit}.service" \
				schedule_emit_service_backup "${fam}"
			schedule_write_unit "${unit_dir}/${backup_unit}.timer" \
				schedule_emit_backup_timer "${fam}"
		fi
		if ((${OPT_NO_PRUNE:-0} == 0)); then
			schedule_write_unit "${unit_dir}/${prune_unit}.service" \
				schedule_emit_service_prune "${fam}"
			schedule_write_unit "${unit_dir}/${prune_unit}.timer" \
				schedule_emit_prune_timer "${fam}"
		else
			schedule_remove_unit "${unit_dir}" "${prune_unit}.service"
			schedule_remove_unit "${unit_dir}" "${prune_unit}.timer"
		fi
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)); then
		if ! schedule_systemd_available; then
			die "${EX_PREFLIGHT}" "systemd is not active (${unit_dir}): units written but not enabled."
		fi
		if ! schedule_systemctl "reloading systemd" daemon-reload; then
			die "${EX_PREFLIGHT}" "systemctl daemon-reload failed."
		fi
		if ((${OPT_NO_ENABLE:-0} == 0)); then
			local timer
			for timer in "${backup_timers[@]}" "${prune_timers[@]}"; do
				if ! schedule_systemctl "enabling ${timer}" enable --now "${timer}"; then
					die "${EX_PREFLIGHT}" "systemctl enable failed for ${timer} (unit directory outside the systemd path?)."
				fi
			done
		else
			log_info "timers not enabled (--no-enable)"
		fi
	fi

	log_ok "schedule installed"
	ui_say ""
	ui_say "Check:  backupsystem schedule status"
	ui_say "Next runs:  systemctl list-timers 'backupsystem-*'"
	return "${EX_OK}"
}

schedule_remove() {
	local unit_dir=${OPT_UNIT_DIR}
	local -a timers=() files=()
	local fam unit
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		unit=$(schedule_backup_unit "${fam}")
		timers+=("${unit}.timer")
		files+=("${unit}.timer" "${unit}.service")
		unit=$(schedule_prune_unit "${fam}")
		timers+=("${unit}.timer")
		files+=("${unit}.timer" "${unit}.service")
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		local timer
		for timer in "${timers[@]}"; do
			schedule_systemctl "disabling ${timer}" disable --now "${timer}" || true
		done
	fi

	local file
	for file in "${files[@]}"; do
		schedule_remove_unit "${unit_dir}" "${file}"
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		schedule_systemctl "reloading systemd" daemon-reload
	fi
	log_ok "schedule removed"
	return "${EX_OK}"
}

schedule_show() {
	schedule_load_config
	schedule_validate

	local unit_dir=${OPT_UNIT_DIR}
	local fam backup_unit prune_unit
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		backup_unit=$(schedule_backup_unit "${fam}")
		prune_unit=$(schedule_prune_unit "${fam}")
		if schedule_backup_enabled "${fam}"; then
			ui_say "# ${unit_dir}/${backup_unit}.service"
			schedule_emit_service_backup "${fam}"
			ui_say ""
			ui_say "# ${unit_dir}/${backup_unit}.timer"
			schedule_emit_backup_timer "${fam}"
		else
			ui_say "# ${unit_dir}/${backup_unit}.service: not installed (BACKUP_${fam^^}=false)"
		fi
		if ((${OPT_NO_PRUNE:-0} == 0)); then
			ui_say ""
			ui_say "# ${unit_dir}/${prune_unit}.service"
			schedule_emit_service_prune "${fam}"
			ui_say ""
			ui_say "# ${unit_dir}/${prune_unit}.timer"
			schedule_emit_prune_timer "${fam}"
		fi
	done
	return "${EX_OK}"
}

schedule_status() {
	local unit_dir=${OPT_UNIT_DIR}
	local -a files=()
	local fam unit
	for fam in "${SCHEDULE_FAMILIES[@]}"; do
		unit=$(schedule_backup_unit "${fam}")
		files+=("${unit}.service" "${unit}.timer")
		unit=$(schedule_prune_unit "${fam}")
		files+=("${unit}.service" "${unit}.timer")
	done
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
		return "${EX_OK}"
	fi
	if ! schedule_systemd_available; then
		ui_warn "systemd is not active: timer state unavailable"
		return "${EX_OK}"
	fi
	if ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		return "${EX_OK}"
	fi
	local timer
	for timer in "${files[@]}"; do
		[[ ${timer} == *.timer ]] || continue
		if [[ -f ${unit_dir}/${timer} ]]; then
			local enabled active
			enabled=$(systemctl is-enabled "${timer}" 2>/dev/null) || enabled="not installed"
			active=$(systemctl is-active "${timer}" 2>/dev/null) || active="inactive"
			ui_kv "${timer}" "${enabled} / ${active}"
		fi
	done
	ui_say ""
	systemctl list-timers --all --no-pager 'backupsystem-*' 2>/dev/null || true
	return "${EX_OK}"
}

cmd_schedule() {
	local action=${ARGS[0]:-status}
	case ${action} in
	install)
		require_root
		schedule_install
		;;
	remove | uninstall)
		require_root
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
