# shellcheck enable=all
# shellcheck shell=bash
#
# schedule : génère et installe les unités systemd **système** (root) de
# sauvegarde et d'élagage. Aucune crontab, aucune unité utilisateur.
#
# Les fichiers sont écrits dans /etc/systemd/system (ou --unit-dir) : ce sont
# des unités propres à la machine, pas des fichiers de paquet.

SCHEDULE_UNIT_BACKUP="backupsystem-backup"
SCHEDULE_UNIT_PRUNE="backupsystem-prune"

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

# Expression OnCalendar de la sauvegarde : soit --calendar, soit --daily HH:MM.
schedule_backup_calendar() {
	if [[ -n ${OPT_CALENDAR:-} ]]; then
		printf '%s\n' "${OPT_CALENDAR}"
	else
		printf '*-*-* %s:00\n' "${OPT_DAILY}"
	fi
}

schedule_calendar() {
	if [[ -n ${OPT_CALENDAR:-} ]]; then
		schedule_check_calendar "${OPT_CALENDAR}" "--calendar"
	else
		schedule_check_time "${OPT_DAILY}" "--daily"
		schedule_check_calendar "$(schedule_backup_calendar)" "--daily"
	fi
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
	local bin conf
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	_schedule_common_service "snapshot creation" \
		"${bin}" "${conf}" "backup --quiet" "10"
}

schedule_emit_service_prune() {
	local bin conf
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	_schedule_common_service "retention enforcement" \
		"${bin}" "${conf}" "prune --yes --quiet" "19"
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
	schedule_emit_timer "backupsystemNG — scheduled snapshot" "$(schedule_backup_calendar)" "${SCHEDULE_UNIT_BACKUP}"
}

schedule_emit_prune_timer() {
	schedule_emit_timer "backupsystemNG — scheduled prune" "${OPT_PRUNE_CALENDAR}" "${SCHEDULE_UNIT_PRUNE}"
}

# Écrit un fichier d'unité de façon atomique.
schedule_write_unit() {
	local file=$1 generator=$2
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "writing ${file}"
		return 0
	fi
	local tmp="${file}.tmp.$$"
	"${generator}" >"${tmp}"
	chmod 644 -- "${tmp}"
	mv -f -- "${tmp}" "${file}"
	log_info "unit written: ${file}"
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

schedule_install() {
	schedule_calendar
	if ((${OPT_NO_PRUNE:-0} == 0)); then
		schedule_check_calendar "${OPT_PRUNE_CALENDAR}" "--prune-calendar"
	fi
	schedule_check_span "${OPT_RANDOM_DELAY}"

	local unit_dir=${OPT_UNIT_DIR}
	if [[ ! -d ${unit_dir} ]]; then
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "mkdir -p ${unit_dir}"
		else
			mkdir -p -- "${unit_dir}" || die "${EX_PREFLIGHT}" "cannot create ${unit_dir}"
		fi
	fi

	ui_step "installing the systemd schedule"
	ui_kv "backup" "$(schedule_backup_calendar)"
	if ((${OPT_NO_PRUNE:-0} == 0)); then
		ui_kv "prune" "${OPT_PRUNE_CALENDAR}"
	else
		ui_kv "prune" "disabled (--no-prune)"
	fi
	ui_kv "random delay" "${OPT_RANDOM_DELAY}"
	ui_kv "directory" "${unit_dir}"

	schedule_write_unit "${unit_dir}/${SCHEDULE_UNIT_BACKUP}.service" schedule_emit_service_backup
	schedule_write_unit "${unit_dir}/${SCHEDULE_UNIT_BACKUP}.timer" schedule_emit_backup_timer
	if ((${OPT_NO_PRUNE:-0} == 0)); then
		schedule_write_unit "${unit_dir}/${SCHEDULE_UNIT_PRUNE}.service" schedule_emit_service_prune
		schedule_write_unit "${unit_dir}/${SCHEDULE_UNIT_PRUNE}.timer" schedule_emit_prune_timer
	else
		# --no-prune doit aussi retirer un élagage précédemment installé
		local prune_unit
		for prune_unit in "${SCHEDULE_UNIT_PRUNE}.service" "${SCHEDULE_UNIT_PRUNE}.timer"; do
			if [[ -e ${unit_dir}/${prune_unit} ]]; then
				if ((${OPT_DRY_RUN:-0} != 0)); then
					ui_dry "removing ${unit_dir}/${prune_unit}"
				else
					rm -f -- "${unit_dir}/${prune_unit}"
					log_info "unit removed: ${unit_dir}/${prune_unit}"
				fi
			fi
		done
		if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
			schedule_systemctl "disabling the prune timer" disable --now "${SCHEDULE_UNIT_PRUNE}.timer" || true
		fi
	fi

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)); then
		if ! schedule_systemd_available; then
			die "${EX_PREFLIGHT}" "systemd is not active (${unit_dir}): units written but not enabled."
		fi
		if ! schedule_systemctl "reloading systemd" daemon-reload; then
			die "${EX_PREFLIGHT}" "systemctl daemon-reload failed."
		fi
		if ((${OPT_NO_ENABLE:-0} == 0)); then
			if ! schedule_systemctl "enabling the backup timer" enable --now "${SCHEDULE_UNIT_BACKUP}.timer"; then
				die "${EX_PREFLIGHT}" "systemctl enable failed for ${SCHEDULE_UNIT_BACKUP}.timer (unit directory outside the systemd path?)."
			fi
			if ((${OPT_NO_PRUNE:-0} == 0)); then
				if ! schedule_systemctl "enabling the prune timer" enable --now "${SCHEDULE_UNIT_PRUNE}.timer"; then
					die "${EX_PREFLIGHT}" "systemctl enable failed for ${SCHEDULE_UNIT_PRUNE}.timer."
				fi
			fi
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
	local -a files=(
		"${SCHEDULE_UNIT_BACKUP}.timer"
		"${SCHEDULE_UNIT_BACKUP}.service"
		"${SCHEDULE_UNIT_PRUNE}.timer"
		"${SCHEDULE_UNIT_PRUNE}.service"
	)

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		schedule_systemctl "disabling the backup timer" disable --now "${SCHEDULE_UNIT_BACKUP}.timer" || true
		schedule_systemctl "disabling the prune timer" disable --now "${SCHEDULE_UNIT_PRUNE}.timer" || true
	fi

	local file
	for file in "${files[@]}"; do
		if [[ -e ${unit_dir}/${file} ]]; then
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry "removing ${unit_dir}/${file}"
			else
				rm -f -- "${unit_dir}/${file}"
				log_info "unit removed: ${unit_dir}/${file}"
			fi
		fi
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		schedule_systemctl "reloading systemd" daemon-reload
	fi
	log_ok "schedule removed"
	return "${EX_OK}"
}

schedule_show() {
	schedule_calendar
	if ((${OPT_NO_PRUNE:-0} == 0)); then
		schedule_check_calendar "${OPT_PRUNE_CALENDAR}" "--prune-calendar"
	fi
	schedule_check_span "${OPT_RANDOM_DELAY}"

	local unit_dir=${OPT_UNIT_DIR}
	ui_say "# ${unit_dir}/${SCHEDULE_UNIT_BACKUP}.service"
	schedule_emit_service_backup
	ui_say ""
	ui_say "# ${unit_dir}/${SCHEDULE_UNIT_BACKUP}.timer"
	schedule_emit_backup_timer
	if ((${OPT_NO_PRUNE:-0} == 0)); then
		ui_say ""
		ui_say "# ${unit_dir}/${SCHEDULE_UNIT_PRUNE}.service"
		schedule_emit_service_prune
		ui_say ""
		ui_say "# ${unit_dir}/${SCHEDULE_UNIT_PRUNE}.timer"
		schedule_emit_prune_timer
	fi
	return "${EX_OK}"
}

schedule_status() {
	local unit_dir=${OPT_UNIT_DIR}
	local -a files=(
		"${SCHEDULE_UNIT_BACKUP}.service"
		"${SCHEDULE_UNIT_BACKUP}.timer"
		"${SCHEDULE_UNIT_PRUNE}.service"
		"${SCHEDULE_UNIT_PRUNE}.timer"
	)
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
	local unit
	for unit in "${SCHEDULE_UNIT_BACKUP}.timer" "${SCHEDULE_UNIT_PRUNE}.timer"; do
		if [[ -f ${unit_dir}/${unit} ]]; then
			local enabled active
			enabled=$(systemctl is-enabled "${unit}" 2>/dev/null) || enabled="not installed"
			active=$(systemctl is-active "${unit}" 2>/dev/null) || active="inactive"
			ui_kv "${unit}" "${enabled} / ${active}"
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
