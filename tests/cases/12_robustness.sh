#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Écrit une clé directement dans le fichier : depuis que `config set` valide la
# valeur avant de l'écrire, il refuse ce que ces cas veulent tester (le refus au
# moment du run, sur un fichier déjà cassé).
conf_put() {
	local key=$1 value=$2
	KEY="${key}" VAL="${value}" awk '
		BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"]; done = 0 }
		$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; done = 1; next }
		{ print }
		END { if (!done) printf "%s=\"%s\"\n", k, v }
	' "${CONF}" >"${CONF}.tmp" && mv -f -- "${CONF}.tmp" "${CONF}"
}

# --- destination contenant des espaces -----------------------------------
SPACED="${TS}/dest avec espaces"
mkdir -p -- "${SPACED}"
bsng config set DESTINATION "${SPACED}" >/dev/null
run_capture bsng init
assert_eq "0" "${RC}" "init sur une destination avec espaces"
assert_exists "${SPACED}/.backupsystem/identity.json"

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup vers une destination avec espaces"
SPACED_REPO="${SPACED}/${HOST_SAFE}"
assert_exists "$(readlink -f -- "${SPACED_REPO}/snapshots/system/latest")/system/etc/motd"

run_capture bsng list snapshots
assert_eq "0" "${RC}" "list sur destination avec espaces"
assert_contains "success" "${OUTPUT}" "snapshot listé"

mkdir -p -- "${TS}/restore space"
run_capture bsng restore --part system --to "${TS}/restore space"
assert_eq "0" "${RC}" "restauration vers un dossier avec espaces"
assert_eq "bienvenue" "$(cat "${TS}/restore space/etc/motd")" "contenu restauré"

# --- snapshot interrompu : ignoré puis nettoyé ---------------------------
SNAPS="${SPACED_REPO}/snapshots"
SYSSNAPS="${SNAPS}/system"
DATASNAPS="${SNAPS}/data"
mkdir -p -- "${SYSSNAPS}/2020-01-01T00-00-00Z/system"
printf 'dechet\n' >"${SYSSNAPS}/2020-01-01T00-00-00Z/system/reste"

run_capture bsng list snapshots
assert_eq "0" "${RC}" "list"
if [[ ${OUTPUT} == *2020-01-01* ]]; then
	fail "un snapshot sans manifeste ne doit pas être listé"
fi

run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup après interruption"
assert_missing "${SYSSNAPS}/2020-01-01T00-00-00Z"

# --- échantillonnage ------------------------------------------------------
run_capture bsng verify --health --sample abc
assert_eq "2" "${RC}" "sample non numérique => usage"
run_capture bsng verify --part system --health --sample 0
assert_eq "0" "${RC}" "sample 0 = tout"

# --- doctor sur une destination absente : code 4 -------------------------
bsng config set DESTINATION "${TS}/disparu" >/dev/null
run_capture bsng doctor
assert_eq "4" "${RC}" "doctor en échec => code 4"
bsng config set DESTINATION "${DEST}" >/dev/null

# --- delete restore refuse un chemin système -----------------------------
bsng config set RESTORE_DIR_SYSTEM "/etc" >/dev/null
run_capture bsng delete restore --yes
assert_eq "4" "${RC}" "delete restore vers /etc => refus"
bsng config set RESTORE_DIR_SYSTEM "/mnt/restore-system" >/dev/null

# --- débordement de taille -----------------------------------------------
conf_put MIN_FREE "999999E"
run_capture bsng config check
assert_eq "3" "${RC}" "MIN_FREE en débordement => config invalide"
bsng config set MIN_FREE "1M" >/dev/null

printf 'robustesse : ok\n'
