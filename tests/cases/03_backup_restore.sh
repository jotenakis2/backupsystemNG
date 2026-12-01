#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- premier snapshot -----------------------------------------------------
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "premier backup"
assert_contains "snapshot" "${OUTPUT}" "message final"

id1=$(latest_id)
assert_exists "${SYSSNAPS}/${id1}/system/etc/motd"
assert_exists "${SYSSNAPS}/${id1}/system/var/log/syslog"
assert_exists "${DATASNAPS}/${id1}/data/alice/notes.txt"
assert_exists "${SYSSNAPS}/${id1}/manifest.env"
assert_missing "${DATASNAPS}/${id1}/data/alice/.cache/junk.bin"
assert_eq "success" "$(sed -n 's/^STATUS=//p' "${SYSSNAPS}/${id1}/manifest.env")" "statut du manifeste"

# --- second snapshot : déduplication par hardlinks ------------------------
sleep 1
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "second backup"
id2=$(latest_id)
[[ ${id1} != "${id2}" ]] || fail "deux snapshots distincts attendus"

inode1=$(stat -c '%i' -- "${SYSSNAPS}/${id1}/system/etc/motd")
inode2=$(stat -c '%i' -- "${SYSSNAPS}/${id2}/system/etc/motd")
assert_eq "${inode1}" "${inode2}" "fichier inchangé = même inode (hardlink)"

# --- l'historique survit à une suppression -------------------------------
rm -f -- "${HOME_SRC}/alice/notes.txt"
sleep 1
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "troisième backup"
id3=$(latest_id)
assert_exists "${DATASNAPS}/${id3}/data/alice/docs/a.txt"
assert_missing "${DATASNAPS}/${id3}/data/alice/notes.txt"
assert_exists "${DATASNAPS}/${id1}/data/alice/notes.txt"
assert_exists "${DATASNAPS}/${id2}/data/alice/notes.txt"

# --- restauration complète ----------------------------------------------
mkdir -p -- "${TS}/restore-system"
run_capture bsng restore --snapshot "${id1}" --part system --to "${TS}/restore-system"
assert_eq "0" "${RC}" "restauration system"
# Même cadre que la sauvegarde : la sortie s'ouvre et se ferme sur un titre
# horodaté, la durée se lit sans calcul.
assert_contains "— start " "$(printf '%s\n' "${OUTPUT}" | head -1)" "titre de début"
assert_contains "— end " "$(printf '%s\n' "${OUTPUT}" | tail -1)" "titre de fin"
# La durée n'est plus à l'écran : elle est au JOURNAL, écrite comme en
# sauvegarde (6m40s), pas en secondes nues.
rlog=$(find "${DEST}/.backupsystem/logs" -maxdepth 1 -name 'restore-*.log' -printf '%T@ %p\n' 2>/dev/null |
	sort -n | tail -1 | cut -d' ' -f2-)
dur_row=$(sed -n 's/.*\[INFO\] duration: //p' "${rlog}" 2>/dev/null | head -1)
[[ ${dur_row} =~ ^([0-9]+s|([0-9]+m)?[0-9]+s|[0-9]+h[0-9]+m)$ ]] ||
	fail "durée absente ou mal formée dans le journal : '${dur_row}'"
if printf '%s\n' "${OUTPUT}" | grep -qE '^ *duration '; then
	fail "la durée s'affiche encore à l'écran"
fi
assert_eq "bienvenue" "$(cat "${TS}/restore-system/etc/motd")" "contenu restauré"
assert_exists "${TS}/restore-system/var/log/syslog"

# Le journal de restauration est écrit en local pendant le transfert puis livré
# au dépôt à la sortie (même traitement que la sauvegarde).
restore_log=$(find "${DEST}/.backupsystem/logs" -maxdepth 1 -name 'restore-*.log' | head -1) || restore_log=""
[[ -n ${restore_log} ]] || fail "journal de restauration absent du dépôt"
# L'en-tête n'est plus la phrase « restoring snapshot … » : ce sont les lignes
# libellé/valeur de la sauvegarde, et elles disent le snapshot, l'arbre et la
# cible réellement utilisée.
restore_text=$(cat -- "${restore_log}")
assert_contains "— start " "${restore_text}" "le journal ouvre sur le titre de début"
assert_contains "transport (local)" "${restore_text}" "le journal nomme le transport"
assert_contains "snapshot ${id1}" "${restore_text}" "le journal nomme le snapshot"
assert_contains "trees system" "${restore_text}" "le journal nomme l'arbre restauré"
assert_contains "target ${TS}/restore-system" "${restore_text}" "le journal nomme la cible"

# La dernière ligne de progression dit que le transfert est ALLÉ AU BOUT. Ce
# n'est pas redondant avec le code de sortie : `progress2` ne compte que les
# octets écrits, donc sur un arbre qui porte des liens durs le pourcentage
# plafonne (87 % sur un vrai système) et la ligne resterait à mi-course.
restore_prog=${TMPDIR:-/tmp}/backupsystem-test/${id1}.restore.progress
[[ -r ${restore_prog} ]] || fail "fichier de progression de restauration absent : ${restore_prog}"
assert_contains "100%" "$(grep -a 'finished' "${restore_prog}" || true)" \
	"la fin de progression annonce 100 %"

# --- restauration spécifique ---------------------------------------------
mkdir -p -- "${TS}/restore-data"
run_capture bsng restore --snapshot "${id1}" --part data --to "${TS}/restore-data"
assert_eq "0" "${RC}" "restauration data"
assert_eq "notes" "$(cat "${TS}/restore-data/alice/notes.txt")" "note restaurée"
assert_eq "doc" "$(cat "${TS}/restore-data/alice/docs/a.txt")" "doc restaurée"

# --- restauration ciblée -------------------------------------------------
mkdir -p -- "${TS}/restore-one"
run_capture bsng restore --snapshot "${id1}" --part system --only /etc/motd --to "${TS}/restore-one"
assert_eq "0" "${RC}" "restauration ciblée"
assert_exists "${TS}/restore-one/etc/motd"

# --- cible relative refusée ----------------------------------------------
run_capture bsng restore --snapshot "${id1}" --part system --to relatif
assert_eq "2" "${RC}" "cible relative => code usage"
assert_contains "must be absolute" "${OUTPUT}" "message de cible relative"

# --- restauration : --delete refusé, aucune suppression côté cible ------
mkdir -p -- "${TS}/restore-nodelete"
printf 'ancien\n' >"${TS}/restore-nodelete/extra.txt"
run_capture bsng restore --snapshot "${id1}" --part system --to "${TS}/restore-nodelete" --delete
assert_eq "2" "${RC}" "restore --delete refusé"
assert_contains "--delete is not supported in restore" "${OUTPUT}" "message restore --delete"
# Le dossier n'est pas vide : la restauration l'exige désormais (--force pour
# l'accepter), et ne supprime toujours rien.
run_capture bsng restore --snapshot "${id1}" --part system --to "${TS}/restore-nodelete"
assert_eq "4" "${RC}" "restauration dans un dossier non vide : refus (4)"
assert_contains "not empty" "${OUTPUT}" "le refus nomme la cause"
run_capture bsng restore --snapshot "${id1}" --part system --to "${TS}/restore-nodelete" --force
assert_eq "0" "${RC}" "restauration sans --delete (--force)"
assert_exists "${TS}/restore-nodelete/extra.txt" "absence de suppression en restauration"

# --- list ----------------------------------------------------------------
run_capture bsng list snapshots
assert_eq "0" "${RC}" "list snapshots"
assert_contains "${id3}" "${OUTPUT}" "dernier snapshot listé"

run_capture bsng list snapshots --json
assert_eq "0" "${RC}" "list --json"
assert_contains '"snapshots"' "${OUTPUT}" "structure JSON"
assert_contains '"latest":true' "${OUTPUT}" "drapeau latest"

# --- métadonnées : capacités de fichier relevées -------------------------
# En dernier : les métadonnées accompagnent toujours la famille écrite, donc
# `--only system` les produit — et ce snapshot ne s'intercale pas dans la
# chaîne de déduplication testée plus haut.
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup --only system"
idm=$(latest_id)
if command -v getcap >/dev/null 2>&1; then
	assert_exists "${SYSSNAPS}/${idm}/meta/capabilities.txt"
	assert_contains "cap_" "$(cat "${SYSSNAPS}/${idm}/meta/capabilities.txt")" "capacités listées"
fi

printf 'backup/restore : ok\n'
