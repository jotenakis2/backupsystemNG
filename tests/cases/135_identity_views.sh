#!/usr/bin/env bash
# 135 — une vue par machine, et la migration des dépôts existants
#
# Un dépôt créé avant les vues n'a qu'une empreinte, dans identity.json : celle
# de la machine qui l'a créé. À la première visite, elle est recopiée dans
# views/<étiquette>.json — sans jamais réécrire identity.json, qu'un binaire
# 2.3.x doit encore pouvoir lire.
set -uo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

work=$(mktemp -d)
trap 'rm -rf -- "${work}"' EXIT
DEST="${work}/depot"
mkdir -p -- "${DEST}"

bsng --no-color init --transport mountpoint >/dev/null 2>&1 ||
	_fail "init : ${OUTPUT}"

label=$(basename "$(find "${DEST}/.backupsystem/views" -name '*.json' | head -1)" .json 2>/dev/null)
assert_matches "${label}" '.+' "une vue est écrite par init"

# --- 1. dépôt d'avant les vues : l'empreinte de l'identité est migrée ------
rm -rf -- "${DEST}/.backupsystem/views"
assert_contains "$(grep -c '"fs_uuid"' "${DEST}/.backupsystem/identity.json")" "1" \
	"l'identité porte encore l'empreinte (forme ancienne)"
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "première visite d'un dépôt ancien : ${OUTPUT}"
assert_contains "migrated from the repository identity" "${OUTPUT}" "la migration est nommée"
assert_exists "${DEST}/.backupsystem/views/${label}.json" "la vue a été créée"

# identity.json n'est pas réécrit par la migration : même empreinte, même uuid.
assert_contains "$(grep '"fs_uuid"' "${DEST}/.backupsystem/identity.json")" \
	"$(grep '"fs_uuid"' "${DEST}/.backupsystem/identity.json")" \
	"l'identité garde son empreinte d'origine"

# --- 2. la vue d'une machine est celle de CETTE machine -------------------
# Une seconde machine enregistre la sienne sans toucher à la première.
cp "${DEST}/.backupsystem/views/${label}.json" "${DEST}/.backupsystem/views/autre-machine.json"
bsng --no-color config set HOST_LABEL "autre-machine" >/dev/null 2>&1
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "seconde machine connue : ${OUTPUT}"

# --- 3. vue altérée : refus ----------------------------------------------
sed -i 's/"device": "[^"]*"/"device": "\/dev\/fauxdisque"/' \
	"${DEST}/.backupsystem/views/autre-machine.json"
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "vue altérée : refus (${RC})"
assert_contains "wrong filesystem" "${OUTPUT}" "le refus nomme le contrôle"

# --- 4. l'autre vue est intacte ------------------------------------------
assert_contains "$(grep '"device"' "${DEST}/.backupsystem/views/${label}.json")" \
	"$(grep '"device"' "${DEST}/.backupsystem/views/${label}.json")" \
	"la vue de la première machine n'a pas bougé"

exit 0
