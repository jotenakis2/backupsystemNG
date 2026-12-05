#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : `schedule remove --timer` retire CELLES-CI, pas tout.
#
# Le retrait était « tout ou rien » : le seul moyen de n'en enlever qu'une était
# d'éditer son calendrier et de réinstaller — et le calendrier ne dit rien de
# l'unité d'archive ni de celle des releases. La TUI s'appuie sur `--timer` pour
# offrir « au choix » : ce cas tient le contrat de la CLI (nom court, nom
# d'unité, refus d'un inconnu, `--dry-run` qui ne touche rien) et la liste que la
# TUI présente, qui ne doit contenir que ce qui est réellement installé.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
units=${TS}/units
mkdir -p -- "${units}"

run_capture bsng schedule install --unit-dir "${units}" --no-systemctl
assert_eq 0 "${RC}" "installation de référence : ${OUTPUT}"
for fam in system data; do
	assert_exists "${units}/backupsystem-backup-${fam}.timer"
done

# --- 1. --dry-run ne retire rien --------------------------------------------
run_capture bsng schedule remove --timer backup-data --unit-dir "${units}" --no-systemctl --dry-run
assert_eq 0 "${RC}" "dry-run : ${OUTPUT}"
assert_contains "would remove" "${OUTPUT}" "le dry-run dit ce qui partirait"
assert_exists "${units}/backupsystem-backup-data.timer"
assert_exists "${units}/backupsystem-backup-data.service"

# --- 2. une seule paire s'en va --------------------------------------------
run_capture bsng schedule remove --timer backup-data --unit-dir "${units}" --no-systemctl
assert_eq 0 "${RC}" "retrait ciblé : ${OUTPUT}"
assert_missing "${units}/backupsystem-backup-data.timer"
assert_missing "${units}/backupsystem-backup-data.service"
# Le reste est intact : c'est la moitié qui compte, et le timer jumeau (prune)
# ne part pas avec celui de la sauvegarde.
assert_exists "${units}/backupsystem-prune-data.timer"
assert_exists "${units}/backupsystem-backup-system.timer"
assert_exists "${units}/backupsystem-update-check.timer"

# --- 3. le nom d'unité, avec extension, désigne la même paire ---------------
run_capture bsng schedule remove --timer backupsystem-prune-data.timer \
	--unit-dir "${units}" --no-systemctl
assert_eq 0 "${RC}" "nom d'unité complet : ${OUTPUT}"
assert_missing "${units}/backupsystem-prune-data.timer"
assert_missing "${units}/backupsystem-prune-data.service"

# --- 4. deux noms dans un seul appel ---------------------------------------
run_capture bsng schedule remove --timer backup-system --timer prune-system \
	--unit-dir "${units}" --no-systemctl
assert_eq 0 "${RC}" "deux timers : ${OUTPUT}"
assert_missing "${units}/backupsystem-backup-system.timer"
assert_missing "${units}/backupsystem-prune-system.timer"
assert_exists "${units}/backupsystem-update-check.timer"

# --- 5. un inconnu est refusé, et rien ne bouge ----------------------------
run_capture bsng schedule remove --timer prun-data --unit-dir "${units}" --no-systemctl
assert_eq 2 "${RC}" "faute de frappe : code d'usage (${RC})"
assert_contains "no unit of this configuration matches" "${OUTPUT}" \
	"le refus nomme le nom fautif"
assert_exists "${units}/backupsystem-update-check.timer"

# --- 6. --timer n'accompagne pas `install` ---------------------------------
run_capture bsng schedule install --timer backup-data --unit-dir "${units}" --no-systemctl
assert_eq 2 "${RC}" "--timer avec install : code d'usage (${RC})"

# ... ni aucune autre commande : l'accepter en silence ferait croire à un
# retrait ciblé qui n'a pas eu lieu.
run_capture bsng list --timer backup-data
assert_eq 2 "${RC}" "--timer hors de schedule : code d'usage (${RC})"

# --- 7. ce que la TUI propose, c'est ce qui est installé --------------------
# La TUI lit `schedule_known_units` et ne garde que les fichiers présents : une
# unité absente n'est pas offerte, une unité présente l'est. C'est ce qui rend
# le choix multiple honnête.
mkdir -p -- "${units}"
run_capture bsng schedule install --unit-dir "${units}" --no-systemctl
assert_eq 0 "${RC}" "réinstallation pour la liste TUI : ${OUTPUT}"
# Les deux formes vivent dans le même répertoire : les noms du mode (ceux
# qu'écrit une installation récente) et ceux d'avant le marqueur de mode (une
# planification plus ancienne). Les deux tournent, donc les deux s'offrent.
printf '[Unit]\n' >"${units}/backupsystem-backup-data-user.timer"
printf '[Unit]\n' >"${units}/backupsystem-archive.timer"

cat >"${TS}/probe.sh" <<'PROBE'
set -Eeuo pipefail
lib=$1 conf=$2 unit_dir=$3
for m in util core ui config snapshot dest repo cmd_schedule cmd_tui; do source "${lib}/${m}.sh"; done
OPT_CONFIG=${conf}
OPT_USER=1
OPT_UNIT_DIR=${unit_dir}
OPT_UNIT_DIR_SET=1
_tui_schedule_units
PROBE
bash "${TS}/probe.sh" "${BSNG_ROOT}/lib" "${CONF}" "${units}" \
	>"${TS}/offered.txt" 2>"${TS}/offered.err" ||
	fail "la liste de la TUI n'a pas pu être construite : $(tail -3 "${TS}/offered.err")"

offered=$(cat -- "${TS}/offered.txt")
# Les noms portent le suffixe du mode : la sonde déclare OPT_USER=1.
assert_contains "backupsystem-backup-data-user" "${offered}" \
	"la TUI offre les unités du mode, suffixe -user compris"
assert_contains "backupsystem-backup-system" "${offered}" \
	"la TUI offre aussi une unité d'avant le marqueur de mode"
# Rien de ce qui n'existe pas ne doit être proposé : `backupsystem-backup-data`
# (sans -user) n'est pas installé, et le proposer mènerait à un retrait qui ne
# trouve rien.
while IFS= read -r line; do
	[[ -n ${line} ]] || continue
	[[ -e ${units}/${line}.timer || -e ${units}/${line}.service ]] ||
		fail "la TUI propose une unité absente : ${line}"
done <<<"${offered}"

ok "schedule remove --timer retire les unités nommées, et seulement elles"
