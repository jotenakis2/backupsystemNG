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
		bin=$(command -v backupsystem 2>/dev/null) || die "${EX_CONFIG}" "binaire backupsystem introuvable."
	fi
	readlink -f -- "${bin}"
}

schedule_conf_path() {
	config_file_path
}

schedule_check_time() {
	local time=$1 label=$2
	if [[ ! ${time} =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
		die "${EX_USAGE}" "${label} invalide : '${time}' (format HH:MM attendu)."
	fi
}

schedule_check_span() {
	local span=$1
	if [[ ! ${span} =~ ^[0-9]+(s|m|h|d|min|sec|hr)?$ ]]; then
		die "${EX_USAGE}" "--random-delay invalide : '${span}' (ex. 15m, 900s, 1h)."
	fi
}

schedule_check_calendar() {
	local expr=$1 label=$2
	if [[ -z ${expr} ]]; then
		die "${EX_USAGE}" "${label} vide."
	fi
	if have_cmd systemd-analyze; then
		if ! systemd-analyze calendar "${expr}" >/dev/null 2>&1; then
			die "${EX_USAGE}" "${label} invalide pour systemd : '${expr}' (voir 'systemd.time(7)')."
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
	_schedule_common_service "création d'un snapshot" \
		"${bin}" "${conf}" "backup --quiet" "10"
}

schedule_emit_service_prune() {
	local bin conf
	bin=$(schedule_binary)
	conf=$(schedule_conf_path)
	_schedule_common_service "application de la rétention" \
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
	schedule_emit_timer "backupsystemNG — snapshot planifié" "$(schedule_backup_calendar)" "${SCHEDULE_UNIT_BACKUP}"
}

schedule_emit_prune_timer() {
	schedule_emit_timer "backupsystemNG — élagage planifié" "${OPT_PRUNE_CALENDAR}" "${SCHEDULE_UNIT_PRUNE}"
}

# Écrit un fichier d'unité de façon atomique.
schedule_write_unit() {
	local file=$1 generator=$2
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "écriture de ${file}"
		return 0
	fi
	local tmp="${file}.tmp.$$"
	"${generator}" >"${tmp}"
	chmod 644 -- "${tmp}"
	mv -f -- "${tmp}" "${file}"
	log_info "unité écrite : ${file}"
}

schedule_systemd_available() {
	[[ -d /run/systemd/system ]] && have_cmd systemctl
}

schedule_systemctl() {
	local description=$1
	shift
	if ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		ui_dry "${description} (systemctl ignoré)"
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
			mkdir -p -- "${unit_dir}" || die "${EX_PREFLIGHT}" "impossible de créer ${unit_dir}"
		fi
	fi

	ui_step "installation de la planification systemd"
	ui_kv "sauvegarde" "$(schedule_backup_calendar)"
	if ((${OPT_NO_PRUNE:-0} == 0)); then
		ui_kv "élagage" "${OPT_PRUNE_CALENDAR}"
	else
		ui_kv "élagage" "désactivé (--no-prune)"
	fi
	ui_kv "délai aléatoire" "${OPT_RANDOM_DELAY}"
	ui_kv "répertoire" "${unit_dir}"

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
					ui_dry "suppression de ${unit_dir}/${prune_unit}"
				else
					rm -f -- "${unit_dir}/${prune_unit}"
					log_info "unité supprimée : ${unit_dir}/${prune_unit}"
				fi
			fi
		done
		if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
			schedule_systemctl "désactivation du timer d'élagage" disable --now "${SCHEDULE_UNIT_PRUNE}.timer" || true
		fi
	fi

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)); then
		if ! schedule_systemd_available; then
			die "${EX_PREFLIGHT}" "systemd n'est pas actif (${unit_dir}) : unités écrites mais non activées."
		fi
		if ! schedule_systemctl "rechargement de systemd" daemon-reload; then
			die "${EX_PREFLIGHT}" "systemctl daemon-reload a échoué."
		fi
		if ((${OPT_NO_ENABLE:-0} == 0)); then
			if ! schedule_systemctl "activation du timer de sauvegarde" enable --now "${SCHEDULE_UNIT_BACKUP}.timer"; then
				die "${EX_PREFLIGHT}" "systemctl enable a échoué pour ${SCHEDULE_UNIT_BACKUP}.timer (répertoire d'unités hors du chemin systemd ?)."
			fi
			if ((${OPT_NO_PRUNE:-0} == 0)); then
				if ! schedule_systemctl "activation du timer d'élagage" enable --now "${SCHEDULE_UNIT_PRUNE}.timer"; then
					die "${EX_PREFLIGHT}" "systemctl enable a échoué pour ${SCHEDULE_UNIT_PRUNE}.timer."
				fi
			fi
		else
			log_info "timers non activés (--no-enable)"
		fi
	fi

	log_ok "planification installée"
	ui_say ""
	ui_say "Vérifier :  backupsystem schedule status"
	ui_say "Prochaines échéances :  systemctl list-timers 'backupsystem-*'"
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
		schedule_systemctl "désactivation du timer de sauvegarde" disable --now "${SCHEDULE_UNIT_BACKUP}.timer" || true
		schedule_systemctl "désactivation du timer d'élagage" disable --now "${SCHEDULE_UNIT_PRUNE}.timer" || true
	fi

	local file
	for file in "${files[@]}"; do
		if [[ -e ${unit_dir}/${file} ]]; then
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry "suppression de ${unit_dir}/${file}"
			else
				rm -f -- "${unit_dir}/${file}"
				log_info "unité supprimée : ${unit_dir}/${file}"
			fi
		fi
	done

	if ((${OPT_NO_SYSTEMCTL:-0} == 0)) && schedule_systemd_available; then
		schedule_systemctl "rechargement de systemd" daemon-reload
	fi
	log_ok "planification supprimée"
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
			ui_kv "fichier" "${unit_dir}/${file}"
		fi
	done
	if ((present == 0)); then
		ui_info "aucune unité installée dans ${unit_dir}"
		return "${EX_OK}"
	fi
	if ! schedule_systemd_available; then
		ui_warn "systemd n'est pas actif : état des timers indisponible"
		return "${EX_OK}"
	fi
	if ((${OPT_NO_SYSTEMCTL:-0} != 0)); then
		return "${EX_OK}"
	fi
	local unit
	for unit in "${SCHEDULE_UNIT_BACKUP}.timer" "${SCHEDULE_UNIT_PRUNE}.timer"; do
		if [[ -f ${unit_dir}/${unit} ]]; then
			local enabled active
			enabled=$(systemctl is-enabled "${unit}" 2>/dev/null) || enabled="non installé"
			active=$(systemctl is-active "${unit}" 2>/dev/null) || active="inactif"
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
		die "${EX_USAGE}" "action inconnue : ${action} (install, remove, show, status)"
		;;
	esac
}
