#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : relevé des minuteries systemd dans meta/.
#
# Une minuterie se reconstitue de mémoire et donc de travers : on archive la
# liste (ce qui doit tourner) ET le contenu des unités activées (comment).
# Les minuteries --user vivent sur le bus de chaque compte, pas sur celui de
# root : elles sont relevées par compte, dans un fichier par compte.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

mkdir -p -- "${TS}/fakebin"
SDLOG=${TS}/systemctl.log
: >"${SDLOG}"

# systemctl bouchonné : il trace ses arguments et répond comme le vrai.
cat >"${TS}/fakebin/systemctl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${SDLOG}"
case $* in
*"list-timers --all"*)
	printf 'NEXT LEFT LAST PASSED UNIT ACTIVATES\n'
	printf 'Fri 2026-11-20 04:00:00 CET 10min Fri 2026-11-20 03:50:00 CET 1min ago expurge.timer expurge.service\n'
	;;
*"list-unit-files --type=timer"*)
	printf 'UNIT FILE STATE PRESET\n'
	printf 'expurge.timer enabled enabled\n'
	;;
*"cat --no-pager expurge.timer"*)
	printf '[Timer]\nOnCalendar=daily\nPersistent=true\n'
	;;
*) : ;;
esac
FAKE
chmod +x -- "${TS}/fakebin/systemctl"

run_capture env PATH="${TS}/fakebin:${PATH}" SDLOG="${SDLOG}" \
	"${BSNG_BIN}" --no-color --config "${CONF}" backup --only system
assert_eq "0" "${RC}" "backup system : ${OUTPUT}"

snap=${SYSSNAPS}/$(latest_id)
sd=${snap}/meta/systemd

# --- 1. la liste des minuteries système -----------------------------------
assert_exists "${sd}/timers-system.list"
assert_contains "expurge.timer" "$(cat "${sd}/timers-system.list")" "la liste nomme la minuterie"
assert_contains "list-unit-files" "$(cat "${sd}/timers-system.list")" "l'état des unités est dans le même fichier"

# --- 2. le contenu des unités activées ------------------------------------
assert_exists "${sd}/timers-system.units"
units=$(cat "${sd}/timers-system.units")
assert_contains "### expurge.timer" "${units}" "l'unité est nommée avant son contenu"
assert_contains "OnCalendar=daily" "${units}" "le contenu du fichier .timer est archivé"

# --- 3. les minuteries du compte -----------------------------------------
# Relevées seulement si le compte a une session (son bus n'existe qu'alors).
uid=$(id -u)
if [[ -d /run/user/${uid} ]]; then
	assert_exists "${sd}/timers-user-${USER}.list"
	assert_contains "expurge.timer" "$(cat "${sd}/timers-user-${USER}.list")" \
		"les minuteries du compte sont relevées"
	assert_exists "${sd}/timers-user-${USER}.units"
	assert_contains "OnCalendar=daily" "$(cat "${sd}/timers-user-${USER}.units")" \
		"le contenu des unités du compte est archivé, comme pour le système"
fi

# --- 4. les appels attendus ont bien eu lieu -----------------------------
calls=$(cat "${SDLOG}")
assert_contains "list-timers --all" "${calls}" "list-timers interrogé"
assert_contains "list-unit-files --type=timer --state=enabled --no-legend" "${calls}" \
	"les unités activées sont énumérées"
assert_contains "cat --no-pager expurge.timer" "${calls}" "le contenu de l'unité est lu"

exit 0
