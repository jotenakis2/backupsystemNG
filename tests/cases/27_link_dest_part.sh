#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : la référence --link-dest doit contenir la partie qu'elle sert.
#
# Un snapshot qui n'a pas copié `system` (run `--only data`) ne peut pas
# servir de référence à `system`. Choisir « le snapshot précédent » sans regarder
# son contenu donne à rsync un --link-dest inexistant : il se contente d'une
# ligne « --link-dest arg does not exist » dans son journal et recopie tout —
# le run suivant repaie l'intégralité du transfert, en silence.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Le journal rsync de CETTE partie, dans son arbre.
journal_of() {
	local id=$1
	printf '%s/system/%s/logs/rsync.log.gz\n' "${SNAPS}" "${id}"
}

# --- 1. un snapshot `system` seul -----------------------------------------
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup system : ${OUTPUT}"
snap_a=$(latest_id)
assert_contains "system reference" "${OUTPUT}" "le bloc nomme la référence de la partie complète"

# --- 2. un snapshot `data` seul -------------------------------------------
# sa référence pour `data` ne peut pas être le run A, qui n'a pas copié
# cette partie
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup data : ${OUTPUT}"
assert_contains "data reference" "${OUTPUT}" "référence de la partie data affichée"

# --- 3. un nouveau `system` : la référence doit être A, pas B -------------
run_capture bsng backup --only system
assert_eq "0" "${RC}" "second backup system : ${OUTPUT}"
snap_c=$(latest_id)
# La largeur de la colonne des libellés peut changer : on exige le libellé,
# au moins une espace, puis l'identifiant attendu — et rien d'autre ensuite.
# Comparaison littérale : un identifiant contient « +0100 », et « + » est un
# opérateur de répétition en expression régulière — d'où deux filtres -F.
if ! grep -F "system reference" <<<"${OUTPUT}" | grep -Fq -- "${snap_a}"; then
	fail "référence = le dernier snapshot qui contient system"
fi
assert_contains "--link-dest=${SYSSNAPS}/${snap_a}/system" "$(zcat "$(journal_of "${snap_c}")")" "argv : link-dest vers le bon snapshot"

# et la référence a réellement servi : le fichier inchangé est le même inode
ino_a=$(stat -c %i "${SYSSNAPS}/${snap_a}/system/etc/motd")
ino_c=$(stat -c %i "${SYSSNAPS}/${snap_c}/system/etc/motd")
assert_eq "${ino_a}" "${ino_c}" "déduplication effective (même inode)"
