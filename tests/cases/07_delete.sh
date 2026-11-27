#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup de référence"
assert_exists "${SYSSNAPS}/latest"

# --- suppression de la partie spécifique ---------------------------------
run_capture bsng delete data --yes
assert_eq "0" "${RC}" "delete data"
id=$(latest_id)
assert_missing "${DATASNAPS}/${id}/data"
assert_exists "${SYSSNAPS}/${id}/system/etc/motd"

# --- suppression des logs -------------------------------------------------
run_capture bsng delete logs --yes
assert_eq "0" "${RC}" "delete logs"
n=$(find "${DEST}/.backupsystem/logs" -mindepth 1 | wc -l)
assert_eq "0" "${n}" "logs vidés"

# --- ceinture : sans référence, rien ne part ------------------------------
# `delete backups` sans référence vidait le dépôt entier. Deux noms explicites
# valent mieux qu'un défaut qui emporte tout.
run_capture bsng delete backups --yes
assert_eq "2" "${RC}" "delete backups sans référence => erreur d'usage"
assert_exists "${REPO}"
assert_contains "delete all" "${OUTPUT}" "le remède est nommé"

# --- bretelles : le mot du dépôt doit être recopié, --yes ne suffit pas ---
run_tty_capture "oui" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups all --yes
assert_eq "9" "${RC}" "mot faux => annulé (9)"
assert_exists "${REPO}"

# --- tous les snapshots, mot recopié (configuration conservée) -----------
repo_name=${REPO##*/}
run_tty_capture "${repo_name}" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups all --yes
assert_eq "0" "${RC}" "delete backups all avec le mot du dépôt"
assert_missing "${REPO}"
assert_exists "${CONF}"

# --- la configuration n'est pas touchée par delete backups ---------------
assert_exists "${CONF}"

# --- refus non interactif -------------------------------------------------
run_capture bsng delete config </dev/null
assert_eq "9" "${RC}" "suppression sans --yes => annulé (9)"
assert_exists "${CONF}"

# --- journaux : rien à supprimer au niveau du dépôt ----------------------
# Les journaux vivent dans l'arbre de leur partie ; ce dossier ne se remplit que
# par exception (run échoué, restaurations). Annoncer une suppression puis
# demander confirmation pour zéro fichier faisait confirmer du vent.
run_capture bsng delete logs --yes
assert_eq "0" "${RC}" "delete logs sur un dépôt sans journal"
assert_contains "no log at the repository level" "${OUTPUT}" "l'absence est dite, sans confirmation"
if [[ ${OUTPUT} == *"Delete all logs?"* ]]; then
	fail "une confirmation est demandée pour zéro journal"
fi

# --- suppression de la configuration -------------------------------------
# SEULEMENT son fichier : le répertoire est partagé par toutes les
# configurations qui y vivent (exclude-system.txt, exclude-data.txt, mail.conf).
# Les emporter cassait les autres — constaté avec `delete all -c …/nfs.conf`,
# qui a vidé les quatre fichiers de /etc/backupsystemNG.
echo "# autre configuration" >"${CFG_DIR}/autre.conf"
echo "# partagé" >"${CFG_DIR}/exclude-system.txt"
echo "# partagé" >"${CFG_DIR}/exclude-data.txt"
run_capture bsng delete config --yes
assert_eq "0" "${RC}" "delete config"
assert_missing "${CONF}"
assert_exists "${CFG_DIR}/autre.conf"
assert_exists "${CFG_DIR}/exclude-system.txt"
assert_exists "${CFG_DIR}/exclude-data.txt"
if printf '%s\n' "${OUTPUT}" | grep -q "kept (shared by every configuration"; then
	ok "les fichiers partagés sont annoncés comme conservés"
else
	fail "les fichiers partagés ne sont pas annoncés : ${OUTPUT}"
fi

printf 'delete : ok\n'
