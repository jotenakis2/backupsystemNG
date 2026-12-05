#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : la planification en mode --user.
#
# Un compte planifie ses propres runs : unités sous
# ${XDG_CONFIG_HOME:-~/.config}/systemd/user, pilotées par `systemctl --user`,
# avec `--user` dans chaque ExecStart pour que le minuteur tourne dans le mode.
# Trois choses ne doivent PAS apparaître : une famille système (le compte n'en
# écrit pas), un ordre sur network-online.target (cible système, hors de portée
# d'un gestionnaire de session), et /etc/systemd/system.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

home=${TS}/home/alice
mkdir -p -- "${home}/docs"
printf 'x\n' >"${home}/notes.txt"

export BSNG_TEST_HOME=${home}
export XDG_CONFIG_HOME=${TS}/xdg
center=${XDG_CONFIG_HOME}/backupsystemNG
dest=${TS}/repo
mkdir -p -- "${dest}"

ub() { "${BSNG_BIN}" --no-color --user "$@"; }

run_capture ub init --destination "${dest}" --transport local
assert_eq "0" "${RC}" "init --user — ${OUTPUT}"
CONF=${center}/backupsystemNG.conf
export CONF

unit_dir=${XDG_CONFIG_HOME}/systemd/user
# Une planification d'AVANT le marqueur de mode : les unités portaient le nom nu.
# `schedule install` doit les retirer — les laisser en place donnerait deux
# minuteries pour la même famille, donc deux sauvegardes.
mkdir -p -- "${unit_dir}"
printf '[Unit]\n' >"${unit_dir}/backupsystem-backup-data.timer"
printf '[Unit]\n' >"${unit_dir}/backupsystem-backup-data.service"
printf '[Unit]\n' >"${unit_dir}/backupsystem-update-check.timer"
run_capture ub schedule install --no-systemctl
assert_eq "0" "${RC}" "schedule install --user — ${OUTPUT}"
assert_contains "${unit_dir}" "${OUTPUT}" "les unités vont dans le répertoire du compte"
assert_missing "${unit_dir}/backupsystem-backup-data.timer"
assert_missing "${unit_dir}/backupsystem-backup-data.service"
assert_missing "${unit_dir}/backupsystem-update-check.timer"
assert_contains "pre-rename unit" "${OUTPUT}" "le retrait des noms d'avant est dit"

# --- 1. les fichiers, et où ils sont --------------------------------------
for f in backupsystem-backup-data-user.service backupsystem-backup-data-user.timer \
	backupsystem-prune-data-user.service backupsystem-prune-data-user.timer; do
	assert_exists "${unit_dir}/${f}"
done
# La famille système n'a rien à faire dans un dépôt de compte.
for f in "${unit_dir}"/*-system.service "${unit_dir}"/*-system.timer; do
	[[ -e ${f} ]] || continue
	fail "une unité de la famille système a été écrite : ${f}"
done

# --- 2. le contenu d'un service -------------------------------------------
svc=$(cat -- "${unit_dir}/backupsystem-backup-data-user.service")
assert_contains '--user --config' "${svc}" "l'ExecStart tourne dans le mode"
assert_contains '--only data' "${svc}" "la famille planifiée est data"
case ${svc} in
*network-online.target*) fail "une unité de compte ordonne sur une cible système : ${svc}" ;;
*) ;;
esac
case ${svc} in
*/etc/systemd/system*) fail "une unité de compte pointe /etc/systemd/system : ${svc}" ;;
*) ;;
esac

# --- 3. le statut interroge le gestionnaire du COMPTE ----------------------
: >"${TS}/systemctl.log"
mkdir -p -- "${TS}/fakebin"
cat >"${TS}/fakebin/systemctl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SYSTEMCTL_LOG:-/dev/null}"
case $* in
*list-timers*) printf 'NEXT LEFT LAST PASSED UNIT ACTIVATES\n'; printf '\n0 timers listed.\n' ;;
*is-enabled*) exit 1 ;;
*is-active*) exit 1 ;;
*show-environment*) echo "PATH=/usr/bin" ;;
esac
exit 0
FAKE
chmod +x -- "${TS}/fakebin/systemctl"
SYSTEMCTL_LOG=${TS}/systemctl.log PATH="${TS}/fakebin:${PATH}" \
	run_capture ub schedule status
assert_eq "0" "${RC}" "schedule status --user — ${OUTPUT}"
log=$(cat -- "${TS}/systemctl.log")
assert_contains "--user is-enabled" "${log}" "le statut demande l'état au gestionnaire du compte"
assert_contains "--user list-timers" "${log}" "les prochaines exécutions viennent du compte"
while IFS= read -r line; do
	case ${line} in
	list-timers*) fail "le statut interroge aussi le gestionnaire système : ${line}" ;;
	*) ;;
	esac
done <<<"${log}"

ok "planification en --user : unités du compte, ExecStart en mode, statut par systemctl --user"
