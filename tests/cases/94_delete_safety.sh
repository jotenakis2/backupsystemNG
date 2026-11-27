#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Les commandes destructives ne mentent plus.
#
# Mesuré avant correction :
#   - un flock tenu sur DEST/.backupsystem/lock n'empêchait pas `delete backups`
#     de supprimer un snapshot : la commande pouvait tomber au milieu d'une
#     sauvegarde et emporter le --link-dest du run en cours ;
#   - un dossier non supprimable donnait « incomplete deletion » en WARN, puis
#     « logs deleted » / « restore directories emptied » avec un code 0.
sandbox_init

mkdir -p "${HOME_SRC}/alice"
echo a >"${HOME_SRC}/alice/a.txt"
bsng config set BACKUP_SYSTEM false >/dev/null
bsng backup --only data >/dev/null
sleep 1
bsng backup --only data >/dev/null

ids() { bsng list --part data --json 2>/dev/null | sed 's/},{/}\n{/g' | sed -n 's/.*"id":"\([^"]*\)".*/\1/p'; }
vieux=$(ids | tail -1)

# --- 1. le verrou protège aussi les suppressions ---------------------------
exec 9>"${DEST}/.backupsystem/lock"
flock -n 9 || fail "impossible de poser le verrou de test"
run_capture bsng delete system "${vieux}"
assert_eq 8 "${RC}" "delete refuse de supprimer sous verrou (EX_LOCK)"
assert_contains "already running" "${OUTPUT}" "le refus dit qu'un run est en cours"
assert_is_dir "${REPO}/snapshots/data/${vieux}"
exec 9>&-

# --- 2. un journal non supprimable fait échouer la commande ----------------
mkdir -p "${DEST}/.backupsystem/logs"
echo trace >"${DEST}/.backupsystem/logs/un.log"
coince="${DEST}/.backupsystem/logs/bloque"
mkdir -p "${coince}"
echo x >"${coince}/f"
chmod 500 "${coince}" # le propriétaire ne peut plus vider ce dossier
run_capture bsng delete logs --yes
assert_eq 5 "${RC}" "delete logs rend EX_BACKUP quand un journal reste"
assert_contains "could not all be deleted" "${OUTPUT}" "il le dit au lieu d'annoncer « logs deleted »"
chmod 700 "${coince}"

# --- 3. même règle pour les dossiers de restauration ----------------------
# delete restore vide RESTORE_DIR_SYSTEM / RESTORE_DIR_DATA : on pointe le bac à
# sable dessus, puis on coince un sous-dossier.
rd="${TS}/restore-data"
bsng config set RESTORE_DIR_DATA "${rd}" >/dev/null
mkdir -p "${rd}/bloque"
echo x >"${rd}/bloque/f"
chmod 500 "${rd}/bloque"
run_capture bsng delete restore --yes
assert_eq 5 "${RC}" "delete restore rend EX_BACKUP sur un vidage partiel"
assert_contains "not emptied" "${OUTPUT}" "il nomme le dossier fautif"
chmod 700 "${rd}/bloque"

# `delete store` a son propre cas (84) : il demande le nom du dépôt à taper, ce
# qui n'a rien à faire ici.
# --- 4. et le cas normal reste normal ------------------------------------
run_capture bsng delete logs --yes
assert_eq 0 "${RC}" "un journal sans obstacle part normalement : ${OUTPUT}"

ok "delete : verrou respecté, et une suppression partielle fait échouer la commande"
