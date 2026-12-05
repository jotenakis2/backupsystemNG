#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : les minuteries du BUS DU COMPTE entrent dans le résumé d'une partie.
#
# La partie système relève déjà `meta/systemd/timers-user-<compte>` pour chaque
# compte. La partie data, elle, ne le faisait pas : restaurer un home — le cas
# de tout run `--user` — redonnait les fichiers et laissait deviner ce qui se
# réveille, et quand. Les unités sont pourtant DANS l'arbre ; c'est le relevé
# qui manquait, et un `systemctl --user` ne se devine pas.
#
# Le bus d'un compte n'existe que tant que sa session tourne (/run/user/<uid>) :
# le cas appelle donc la fonction avec un `systemctl` sonde, plutôt que de
# dépendre d'une session graphique.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

uid=$(id -u)
if [[ ! -d /run/user/${uid} ]]; then
	ok "pas de bus de session (/run/user/${uid}) — rien à relever ici"
	exit 0
fi

mkdir -p -- "${TS}/fakebin"
cat >"${TS}/fakebin/systemctl" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
*list-timers*)
	printf 'NEXT LEFT LAST PASSED UNIT ACTIVATES\n'
	printf 'Sun 2026-12-06 02:05:42 CET backupsystem-backup-data-user.timer backupsystem-backup-data-user.service\n'
	;;
*list-unit-files*--state=enabled*)
	printf 'backupsystem-backup-data-user.timer enabled enabled\n'
	;;
*list-unit-files*)
	printf 'UNIT FILE STATE PRESET\n'
	printf 'backupsystem-backup-data-user.timer enabled enabled\n'
	;;
*cat*)
	printf '[Timer]\nOnCalendar=*-*-* 02:05:42\nPersistent=true\n'
	;;
esac
exit 0
FAKE
chmod +x -- "${TS}/fakebin/systemctl"

# La fonction est chargée telle quelle : le cas juge le relevé, pas le binaire
# ni la boucle d'installation. Seul le CHOIX du compte est neutralisé — dans le
# harnais, le home factice n'est pas celui de /etc/passwd.
runner=${TS}/probe.sh
cat >"${runner}" <<'PROBE'
set -Eeuo pipefail
lib=$1 meta=$2
for m in util core ui config snapshot dest repo cmd_backup; do source "${lib}/${m}.sh"; done
_package_users() { printf '%s\n' "${PROBE_USER}"; }
_account_in_data() { return 0; }
_user_home() { printf '%s\n' "${PROBE_HOME}"; }
_backup_packages_tools() { :; }
_backup_account_records "${meta}" data
PROBE

PATH="${TS}/fakebin:${PATH}" PROBE_USER="${USER}" PROBE_HOME="${HOME}" \
	bash "${runner}" "${BSNG_ROOT}/lib" "${TS}/meta" || fail "le relevé des comptes a échoué"

list=${TS}/meta/systemd/timers-user-${USER}.list
units=${TS}/meta/systemd/timers-user-${USER}.units
assert_exists "${list}"
assert_exists "${units}"
assert_contains "backupsystem-backup-data-user.timer" "$(cat -- "${list}")" \
	"la liste des minuteries du compte est relevée"
assert_contains "OnCalendar" "$(cat -- "${units}")" \
	"le contenu des unités est relevé avec la liste"

# Le cron reste relevé comme avant : le relevé des minuteries ne doit pas avoir
# remplacé celui des crontabs, ni l'avoir rendu conditionnel au bus.
if command -v crontab >/dev/null 2>&1; then
	assert_is_dir "${TS}/meta/cron"
fi

ok "les minuteries du compte entrent dans le résumé de la partie data"
