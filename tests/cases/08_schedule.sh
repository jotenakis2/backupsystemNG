#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : planification à DEUX PAIRES D'UNITÉS (étape 6 de la v3).
#
# Le contenu est prouvé fichier par fichier, pas par un message : quatre noms
# qui portent la famille, quatre calendriers distincts venus de la
# configuration, et un --only <famille> dans CHAQUE ExecStart. Une unité qui
# oublierait --only écrirait ou élaguerait les deux arbres à chaque tick.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
UNITS=${TS}/units

# --- show : quatre unités, quatre calendriers, rien d'écrit ---------------
run_capture bsng schedule show --unit-dir "${UNITS}"
assert_eq "0" "${RC}" "schedule show : ${OUTPUT}"
assert_contains "backupsystem-backup-system.service" "${OUTPUT}" "unité backup system"
assert_contains "backupsystem-backup-data.service" "${OUTPUT}" "unité backup data"
assert_contains "backupsystem-prune-system.service" "${OUTPUT}" "unité prune system"
assert_contains "backupsystem-prune-data.service" "${OUTPUT}" "unité prune data"
assert_contains "OnCalendar=Sun *-*-* 03:00:00" "${OUTPUT}" "calendrier system par défaut"
assert_contains "OnCalendar=*-*-* 02:00:00" "${OUTPUT}" "calendrier data par défaut"
assert_contains "OnCalendar=Mon *-*-* 04:00:00" "${OUTPUT}" "calendrier prune system"
assert_contains "OnCalendar=*-*-* 04:30:00" "${OUTPUT}" "calendrier prune data"
assert_contains "backup --quiet --only system" "${OUTPUT}" "backup system passe --only system"
assert_contains "backup --quiet --only data" "${OUTPUT}" "backup data passe --only data"
assert_contains "prune --yes --quiet --only system" "${OUTPUT}" "prune system passe --only system"
assert_contains "prune --yes --quiet --only data" "${OUTPUT}" "prune data passe --only data"
assert_missing "${UNITS}"

# --- install : huit fichiers, quatre unités ------------------------------
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "schedule install : ${OUTPUT}"
for fam in system data; do
	for kind in backup prune; do
		assert_exists "${UNITS}/backupsystem-${kind}-${fam}.service"
		assert_exists "${UNITS}/backupsystem-${kind}-${fam}.timer"
	done
done
# les anciens noms sans famille ne sont plus produits
assert_missing "${UNITS}/backupsystem-backup.service"
assert_missing "${UNITS}/backupsystem-prune.service"

calendar_of() {
	sed -n 's/^OnCalendar=//p' "$1"
}
assert_eq "Sun *-*-* 03:00:00" "$(calendar_of "${UNITS}/backupsystem-backup-system.timer")" \
	"le timer system porte SON calendrier"
assert_eq "*-*-* 02:00:00" "$(calendar_of "${UNITS}/backupsystem-backup-data.timer")" \
	"le timer data porte SON calendrier"
assert_eq "Mon *-*-* 04:00:00" "$(calendar_of "${UNITS}/backupsystem-prune-system.timer")" \
	"le timer prune system porte SON calendrier"
assert_eq "*-*-* 04:30:00" "$(calendar_of "${UNITS}/backupsystem-prune-data.timer")" \
	"le timer prune data porte SON calendrier"

# ExecStart : le --only est dans le fichier, pas seulement dans l'aperçu
assert_contains "backup --quiet --only system" "$(cat "${UNITS}/backupsystem-backup-system.service")" \
	"backup system : --only system"
assert_contains "backup --quiet --only data" "$(cat "${UNITS}/backupsystem-backup-data.service")" \
	"backup data : --only data"
assert_contains "prune --yes --quiet --only system" "$(cat "${UNITS}/backupsystem-prune-system.service")" \
	"prune system : --only system"
assert_contains "prune --yes --quiet --only data" "$(cat "${UNITS}/backupsystem-prune-data.service")" \
	"prune data : --only data"
assert_contains "--config" "$(cat "${UNITS}/backupsystem-backup-system.service")" "configuration référencée"
# pas de croisement : le service system ne nomme jamais data
if grep -q -- "--only data" "${UNITS}/backupsystem-backup-system.service"; then
	fail "le service system porte --only data"
fi
if grep -q -- "--only system" "${UNITS}/backupsystem-backup-data.service"; then
	fail "le service data porte --only system"
fi

# timer → service du même nom (pas de croisement de familles non plus)
assert_contains "Unit=backupsystem-backup-system.service" \
	"$(cat "${UNITS}/backupsystem-backup-system.timer")" "lien timer → service system"
assert_contains "Unit=backupsystem-backup-data.service" \
	"$(cat "${UNITS}/backupsystem-backup-data.timer")" "lien timer → service data"

# les unités générées sont syntaxiquement valides pour systemd
if command -v systemd-analyze >/dev/null 2>&1; then
	run_capture systemd-analyze verify \
		"${UNITS}/backupsystem-backup-system.service" "${UNITS}/backupsystem-backup-system.timer" \
		"${UNITS}/backupsystem-backup-data.service" "${UNITS}/backupsystem-backup-data.timer" \
		"${UNITS}/backupsystem-prune-system.service" "${UNITS}/backupsystem-prune-system.timer" \
		"${UNITS}/backupsystem-prune-data.service" "${UNITS}/backupsystem-prune-data.timer"
	assert_eq "0" "${RC}" "unités valides pour systemd : ${OUTPUT}"
fi

# --- les calendriers viennent de la configuration ------------------------
bsng config set SCHEDULE_SYSTEM_CALENDAR "Fri *-*-* 05:00:00" >/dev/null
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "install avec calendrier de configuration : ${OUTPUT}"
assert_eq "Fri *-*-* 05:00:00" "$(calendar_of "${UNITS}/backupsystem-backup-system.timer")" \
	"SCHEDULE_SYSTEM_CALENDAR pilote le timer system"
assert_eq "*-*-* 02:00:00" "$(calendar_of "${UNITS}/backupsystem-backup-data.timer")" \
	"le calendrier data n'est pas touché par celui du system"

bsng config set PRUNE_DATA_CALENDAR "*-*-* 06:45:00" >/dev/null
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "*-*-* 06:45:00" "$(calendar_of "${UNITS}/backupsystem-prune-data.timer")" \
	"PRUNE_DATA_CALENDAR pilote le timer prune data"
assert_eq "Mon *-*-* 04:00:00" "$(calendar_of "${UNITS}/backupsystem-prune-system.timer")" \
	"le calendrier prune system n'est pas touché"

# --- --daily et --calendar écrasent les deux calendriers de sauvegarde ---
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl --daily 03:30
assert_eq "0" "${RC}" "install --daily : ${OUTPUT}"
assert_eq "*-*-* 03:30:00" "$(calendar_of "${UNITS}/backupsystem-backup-system.timer")" \
	"--daily s'applique au system"
assert_eq "*-*-* 03:30:00" "$(calendar_of "${UNITS}/backupsystem-backup-data.timer")" \
	"--daily s'applique au data"

run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl --calendar "Mon,Thu *-*-* 05:15"
assert_eq "0" "${RC}" "install --calendar : ${OUTPUT}"
assert_eq "Mon,Thu *-*-* 05:15" "$(calendar_of "${UNITS}/backupsystem-backup-system.timer")" \
	"--calendar s'applique au system"
assert_eq "Mon,Thu *-*-* 05:15" "$(calendar_of "${UNITS}/backupsystem-backup-data.timer")" \
	"--calendar s'applique au data"

# --- --no-prune retire les DEUX paires d'élagage -------------------------
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl --no-prune
assert_eq "0" "${RC}" "install --no-prune : ${OUTPUT}"
for fam in system data; do
	assert_missing "${UNITS}/backupsystem-prune-${fam}.timer"
	assert_missing "${UNITS}/backupsystem-prune-${fam}.service"
	assert_exists "${UNITS}/backupsystem-backup-${fam}.timer"
done

# --- famille désactivée : pas d'unité de sauvegarde, et c'est dit -------
bsng config set BACKUP_DATA false >/dev/null
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "install avec BACKUP_DATA=false : ${OUTPUT}"
assert_contains "BACKUP_DATA=false" "${OUTPUT}" "la désactivation est dite"
assert_missing "${UNITS}/backupsystem-backup-data.service"
assert_missing "${UNITS}/backupsystem-backup-data.timer"
assert_exists "${UNITS}/backupsystem-backup-system.timer"
# Une famille que cette configuration n'écrit pas n'a rien à élaguer ici : son
# unité d'élagage n'est pas installée non plus, et le calendrier d'élagage n'y
# change rien. La rétention vieillit des snapshots de CE dépôt ; une famille
# jamais écrite ici n'en a aucun.
assert_contains "prune data" "${OUTPUT}" "l'élagage de la famille désactivée est annoncé"
assert_contains "BACKUP_DATA=false" "${OUTPUT}" "…avec SA raison, pas celle du calendrier"
assert_missing "${UNITS}/backupsystem-prune-data.timer"
assert_missing "${UNITS}/backupsystem-prune-data.service"
bsng config set BACKUP_DATA true >/dev/null

bsng config set BACKUP_SYSTEM false >/dev/null
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "install avec BACKUP_SYSTEM=false : ${OUTPUT}"
assert_contains "BACKUP_SYSTEM=false" "${OUTPUT}" "la désactivation est dite"
assert_missing "${UNITS}/backupsystem-backup-system.service"
assert_missing "${UNITS}/backupsystem-backup-system.timer"
assert_exists "${UNITS}/backupsystem-backup-data.timer"
assert_missing "${UNITS}/backupsystem-prune-system.timer"
bsng config set BACKUP_SYSTEM true >/dev/null

# --- validations ---------------------------------------------------------
run_capture bsng schedule show --daily "25:00"
assert_eq "2" "${RC}" "heure invalide => usage"
assert_contains "HH:MM" "${OUTPUT}" "message d'heure"

run_capture bsng schedule show --random-delay "quinze minutes"
assert_eq "2" "${RC}" "délai invalide => usage"

if command -v systemd-analyze >/dev/null 2>&1; then
	run_capture bsng schedule show --calendar "n'importe quoi"
	assert_eq "2" "${RC}" "calendrier invalide => usage"
	assert_contains "invalid" "${OUTPUT}" "message de calendrier"
fi

# --- un calendrier vide n'installe pas d'unité (et n'est plus une faute) ---
# `schedule install` n'applique que les calendriers renseignés. Vider une clé,
# c'est dire « pas de timer pour ce travail » — pas une configuration cassée,
# puisqu'une machine peut ne faire que recevoir, ou reporter un envoi.
cp -- "${CONF}" "${TS}/conf.orig"
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "installation complète avant le test : ${OUTPUT}"
conf_put SCHEDULE_DATA_CALENDAR ""
conf_put PRUNE_DATA_CALENDAR ""
run_capture bsng config check
assert_eq "0" "${RC}" "calendriers vides : la configuration reste valide : ${OUTPUT}"
run_capture bsng schedule show --unit-dir "${UNITS}"
assert_eq "0" "${RC}" "schedule show sur une configuration partielle : ${OUTPUT}"
assert_contains "SCHEDULE_DATA_CALENDAR is empty" "${OUTPUT}" "la raison est dite (backup data)"
assert_contains "PRUNE_DATA_CALENDAR is empty" "${OUTPUT}" "la raison est dite (prune data)"
case ${OUTPUT} in
*"# ${UNITS}/backupsystem-backup-data.timer"*) fail "show annonce un timer data sans calendrier : ${OUTPUT}" ;;
*) : ;;
esac
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "install sans les calendriers data : ${OUTPUT}"
assert_contains "SCHEDULE_DATA_CALENDAR is empty" "${OUTPUT}" "l'installation dit pourquoi"
assert_missing "${UNITS}/backupsystem-backup-data.service"
assert_missing "${UNITS}/backupsystem-backup-data.timer"
assert_missing "${UNITS}/backupsystem-prune-data.timer"
# l'autre famille n'est pas touchée
assert_exists "${UNITS}/backupsystem-backup-system.timer"
assert_exists "${UNITS}/backupsystem-prune-system.timer"
cp -- "${TS}/conf.orig" "${CONF}"

# --- status et remove ----------------------------------------------------
run_capture bsng schedule install --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "réinstallation avant status"
run_capture bsng schedule status --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "schedule status"
assert_contains "backupsystem-backup-system.timer" "${OUTPUT}" "timer system listé"
assert_contains "backupsystem-prune-data.timer" "${OUTPUT}" "timer prune data listé"

run_capture bsng schedule remove --unit-dir "${UNITS}" --no-systemctl
assert_eq "0" "${RC}" "schedule remove"
for fam in system data; do
	for kind in backup prune; do
		assert_missing "${UNITS}/backupsystem-${kind}-${fam}.service"
		assert_missing "${UNITS}/backupsystem-${kind}-${fam}.timer"
	done
done

run_capture bsng schedule status --unit-dir "${UNITS}" --no-systemctl
assert_contains "no unit installed" "${OUTPUT}" "plus d'unité installée"

printf 'schedule : ok\n'
