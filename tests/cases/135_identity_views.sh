#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 135 — une vue d'identité par machine, et la migration des dépôts anciens.
#
# Avant 2.3.8, l'empreinte du système de fichiers était unique : celle de la
# machine qui avait créé le dépôt. Un dépôt atteint en ssh (disque du serveur,
# avec UUID) puis en NFS (export, sans UUID) refusait la seconde machine.
# Elle vit maintenant dans .backupsystem/views/<hôte>.json, et l'ancienne
# empreinte d'identity.json est migrée au premier contact.
set -uo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
sandbox_init

IDENTITY="${DEST}/.backupsystem/identity.json"
VIEWS="${DEST}/.backupsystem/views"

label=$(find "${VIEWS}" -name '*.json' -printf '%f\n' 2>/dev/null | head -1 | sed 's/\.json$//')
[[ -n ${label} ]] || fail "init n'a pas enregistré de vue pour cette machine"
grep_avant=$(grep '"fs_uuid"' "${IDENTITY}")
dev_avant=$(sed -n 's/.*"device": "\(.*\)",/\1/p' "${VIEWS}/${label}.json")

# --- 1. dépôt d'avant les vues : l'empreinte de l'identité est migrée ------
rm -rf -- "${VIEWS}"
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "première visite d'un dépôt ancien : ${OUTPUT}"
assert_contains "migrated from the repository identity" "${OUTPUT}" "la migration est nommée"
assert_exists "${VIEWS}/${label}.json" "la vue a été recréée"

# identity.json n'est pas réécrit par la migration.
assert_eq "${grep_avant}" "$(grep '"fs_uuid"' "${IDENTITY}")" \
	"l'identité garde son empreinte d'origine"

# --- 2. chaque machine a la sienne, sans toucher aux autres ----------------
cp "${VIEWS}/${label}.json" "${VIEWS}/autre-machine.json"
bsng --no-color config set HOST_LABEL "autre-machine" >/dev/null 2>&1
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "seconde machine déjà connue : ${OUTPUT}"

# --- 3. vue altérée : refus -----------------------------------------------
sed -i 's/"fs_uuid": "[^"]*"/"fs_uuid": "deadbeef-0000"/' "${VIEWS}/autre-machine.json"
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "vue altérée : refus (${RC})"
assert_contains "wrong filesystem" "${OUTPUT}" "le refus nomme le contrôle"

# --- 4. la vue de la première machine n'a pas bougé -----------------------
assert_eq "${dev_avant}" "$(sed -n 's/.*"device": "\(.*\)",/\1/p' "${VIEWS}/${label}.json")" \
	"la vue de la première machine est intacte"

# --- 5. doctor sur un dépôt d'avant les vues -----------------------------
# Il lit la même empreinte migrée, et ne meurt pas sur un niveau de ligne.
rm -rf -- "${VIEWS}"
run_capture bsng --no-color doctor
if grep -q "unknown level" <<<"${OUTPUT}"; then
	fail "doctor refuse un niveau de ligne : ${OUTPUT}"
fi
assert_contains "taken from the repository identity" "${OUTPUT}" \
	"doctor nomme la source de la vue (empreinte du dépôt)"

exit 0
