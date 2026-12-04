#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 130 — le repli cron, quand systemd n'est pas là.
#
# Devuan, une partie de Gentoo, Alpine, les conteneurs : le binaire y tourne
# (mesuré sur Alpine 3.23, musl et busybox), mais il n'y a pas de minuteur. Le
# calendrier demandé doit atterrir dans un crontab, au bon moment, sans écraser
# les tâches du système et sans jamais *approximer* une expression qu'il ne sait
# pas traduire — un cron décalé sauvegarde à la mauvaise heure sans le dire.
#
# Le fichier est forcé par BSNG_CRON_FILE : ce cas ne touche aucun crontab réel.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

export BSNG_CRON_FILE="${TS}/cron.d/backupsystemNG"
export BSNG_CRON_USER_FIELD=1
cron_dir=$(dirname -- "${BSNG_CRON_FILE}")
mkdir -p -- "${cron_dir}"
# Une tâche qui n'est pas la nôtre : elle doit survivre à tout.
printf '# tâche du système\n0 1 * * * /usr/bin/autre-chose\n' >"${BSNG_CRON_FILE}"

# --- 1. installation -------------------------------------------------------
run_capture bsng schedule install --backend cron --no-prune
assert_eq "0" "${RC}" "installation cron : ${OUTPUT}"
assert_exists "${BSNG_CRON_FILE}"
assert_contains "Sun *-*-* 03:00:00" "${OUTPUT}" "le plan est montré"
# Dimanche 03:00 → « 0 3 * * 0 », avec le champ utilisateur du fichier.
assert_contains "0 3 * * 0 root " "$(cat -- "${BSNG_CRON_FILE}")" "sauvegarde système traduite"
# Quotidien 02:00 → « 0 2 * * * ».
assert_contains "0 2 * * * root " "$(cat -- "${BSNG_CRON_FILE}")" "sauvegarde données traduite"
# La veille des releases est fixe (17:05) comme le minuteur systemd.
assert_contains "5 17 * * * root " "$(cat -- "${BSNG_CRON_FILE}")" "veille des releases posée"
# Rien de notre bloc ne remplace la tâche existante.
assert_contains "0 1 * * * /usr/bin/autre-chose" "$(cat -- "${BSNG_CRON_FILE}")" "tâche étrangère préservée"
# Le binaire est nommé en entier, et la configuration avec lui : un cron tourne
# sans environnement, donc sans le confort d'un PATH ou d'une conf par défaut.
assert_contains -- "--config" "$(cat -- "${BSNG_CRON_FILE}")" "configuration nommée dans la ligne"

# --- 2. idempotence --------------------------------------------------------
avant=$(grep -cE '^[0-9*]' "${BSNG_CRON_FILE}")
run_capture bsng schedule install --backend cron --no-prune
assert_eq "0" "${RC}" "seconde installation : ${OUTPUT}"
assert_eq "1" "$(grep -c -- "BEGIN backupsystemNG" "${BSNG_CRON_FILE}")" "un seul bloc"
assert_eq "${avant}" "$(grep -cE '^[0-9*]' "${BSNG_CRON_FILE}")" "autant de tâches après réinstallation"

# --- 3. état ---------------------------------------------------------------
run_capture bsng schedule status
assert_eq "0" "${RC}" "status : ${OUTPUT}"
assert_contains "cron" "${OUTPUT}" "status annonce l'ordonnanceur"
assert_contains "entries" "${OUTPUT}" "status compte les entrées"

# --- 4. ce qui n'est pas traduisible est refusé, pas approximé -------------
for expr in '*-*-* 03:00/15' '2027-*-* 03:00:00' 'Sat..Mon *-*-* 03:00:00' '*-*-* 03:00:30'; do
	run_capture bsng schedule install --backend cron --no-prune --calendar "${expr}"
	assert_eq "2" "${RC}" "calendrier refusé (${expr}) : ${OUTPUT}"
	assert_contains "${expr}" "${OUTPUT}" "le refus nomme l'expression"
done
# Et le refus n'a rien écrit : les cinq champs du bloc n'ont pas bougé.
assert_eq "${avant}" "$(grep -cE '^[0-9*]' "${BSNG_CRON_FILE}")" "un refus ne modifie pas le crontab"

# --- 5. les raccourcis de systemd.time(7) qui ont un équivalent ------------
essai() { # $1 expression, $2 première ligne attendue
	run_capture bsng schedule install --backend cron --no-prune --calendar "$1"
	assert_eq "0" "${RC}" "calendrier ${1} accepté : ${OUTPUT}"
	assert_contains "$2 root " "$(cat -- "${BSNG_CRON_FILE}")" "${1} → ${2}"
}
essai 'daily' '0 0 * * *'
essai 'Mon..Fri *-*-* 04:30:00' '30 4 * * 1-5'
essai '*:0/20' '0,20,40 * * * *'
essai 'Mon,Wed *-*-* 05:15' '15 5 * * 1,3'

# --- 6. retrait ------------------------------------------------------------
run_capture bsng schedule remove
assert_eq "0" "${RC}" "retrait : ${OUTPUT}"
if [[ $(cat -- "${BSNG_CRON_FILE}") == *"BEGIN backupsystemNG"* ]]; then
	fail "le bloc est resté après 'schedule remove'"
fi
assert_contains "0 1 * * * /usr/bin/autre-chose" "$(cat -- "${BSNG_CRON_FILE}")" "retrait : tâche étrangère intacte"

exit 0
