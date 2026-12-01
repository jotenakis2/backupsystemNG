#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : le renommage (étape 3 de la v3) — clés de configuration.
#
# Deux exigences opposées, tenues ensemble :
#   - chaque clé NOUVELLE est atteignable (config get la connaît, avec sa
#     valeur par défaut) ;
#   - chaque clé ANCIENNE est REFUSÉE, et le refus nomme la remplaçante. Un
#     alias silencieux laisserait croire que la clé agit encore : une partie
#     devenue une famille ne se lit pas « au hasard ».
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. toutes les clés renommées sont atteignables ----------------------
declare -A expected=(
	[DATA_ROOT]="${HOME_SRC}"
	[DATA_PATHS]="."
	[EXCLUDE_SYSTEM]="${CFG_DIR}/exclude-system.txt"
	[EXCLUDE_DATA]="${CFG_DIR}/exclude-data.txt"
	[RSYNC_ARGS_SYSTEM]="-HXS"
	[RSYNC_ARGS_DATA]="-H"
	[BACKUP_SYSTEM]="true"
	[BACKUP_DATA]="true"
	[RESTORE_DIR_SYSTEM]="/mnt/restore-system"
	[RESTORE_DIR_DATA]="/mnt/restore-data"
	[KEEP_SYSTEM_LAST]="2"
	[KEEP_SYSTEM_DAILY]="0"
	[KEEP_SYSTEM_WEEKLY]="4"
	[KEEP_SYSTEM_MONTHLY]="6"
	[KEEP_DATA_LAST]="3"
	[KEEP_DATA_DAILY]="7"
	[KEEP_DATA_WEEKLY]="4"
	[KEEP_DATA_MONTHLY]="6"
	[SCHEDULE_SYSTEM_CALENDAR]="Sun *-*-* 03:00:00"
	[SCHEDULE_DATA_CALENDAR]="*-*-* 02:00:00"
	[PRUNE_SYSTEM_CALENDAR]="Mon *-*-* 04:00:00"
	[PRUNE_DATA_CALENDAR]="*-*-* 04:30:00"
)
for key in "${!expected[@]}"; do
	run_capture bsng config get "${key}"
	assert_eq "0" "${RC}" "config get ${key} : ${OUTPUT}"
	assert_eq "${expected[${key}]}" "${OUTPUT}" "valeur par défaut de ${key}"
done

# --- 2. un ancien nom est refusé en nommant le nouveau -------------------
# Chaque couple ancien→nouveau, écrit dans la configuration : la lecture doit
# échouer (3 = configuration), une ligne, avec les deux noms.
check_alias() {
	local old=$1 new=$2
	cp -- "${CONF}" "${TS}/conf.orig"
	printf '%s="/tmp"\n' "${old}" >>"${CONF}"
	run_capture bsng config check
	cp -- "${TS}/conf.orig" "${CONF}"
	assert_eq "3" "${RC}" "${old} dans le fichier => refus (3) : ${OUTPUT}"
	assert_contains "${old} was renamed ${new}" "${OUTPUT}" "le refus nomme ${old} ET ${new}"
}

check_alias SOURCES DATA_PATHS
check_alias EXCLUDE_FULL EXCLUDE_SYSTEM
check_alias EXCLUDE_SPECIFIC EXCLUDE_DATA
check_alias EXCLUDE_HOME EXCLUDE_DATA
check_alias RSYNC_ARGS_FULL RSYNC_ARGS_SYSTEM
check_alias RSYNC_ARGS_SPECIFIC RSYNC_ARGS_DATA
check_alias BACKUP_FULL BACKUP_SYSTEM
check_alias RESTORE_DIR_ROOT RESTORE_DIR_SYSTEM
check_alias RESTORE_DIR_SPECIFIC RESTORE_DIR_DATA

# --- 3. les clés supprimées sont refusées avec leur raison ---------------
check_removed() {
	local key=$1 why=$2
	cp -- "${CONF}" "${TS}/conf.orig"
	printf '%s="/tmp/orphelin"\n' "${key}" >>"${CONF}"
	run_capture bsng config check
	cp -- "${TS}/conf.orig" "${CONF}"
	assert_eq "3" "${RC}" "${key} dans le fichier => refus (3) : ${OUTPUT}"
	assert_contains "${key} was removed" "${OUTPUT}" "le refus nomme ${key}"
	assert_contains "${why}" "${OUTPUT}" "le refus explique le remplacement"
}

check_removed FULL_SOURCE "always /"
check_removed BACKUP_METADATA "always collected"

# --- 3b. les quatre compteurs de rétention sont refusés, la PAIRE est nommée -
# Une seule valeur ne dit pas quelle famille elle règle : la refuser vaut mieux
# que l'appliquer aux deux. Le refus doit nommer les DEUX remplacements.
check_retention_split() {
	local old=$1 cls=$2
	cp -- "${CONF}" "${TS}/conf.orig"
	printf '%s="1"\n' "${old}" >>"${CONF}"
	run_capture bsng config check
	cp -- "${TS}/conf.orig" "${CONF}"
	assert_eq "3" "${RC}" "${old} dans le fichier => refus (3) : ${OUTPUT}"
	[[ $(printf '%s\n' "${OUTPUT}" | grep -c "${old} was removed") -eq 1 ]] ||
		fail "le refus de ${old} doit tenir sur une ligne : ${OUTPUT}"
	assert_contains "KEEP_SYSTEM_${cls}" "${OUTPUT}" "le refus nomme la clé system"
	assert_contains "KEEP_DATA_${cls}" "${OUTPUT}" "le refus nomme la clé data"
}

check_retention_split KEEP_LAST LAST
check_retention_split KEEP_DAILY DAILY
check_retention_split KEEP_WEEKLY WEEKLY
check_retention_split KEEP_MONTHLY MONTHLY

# --- 4. `config set` d'un ancien nom : refus d'usage, avec le nouveau ----
run_capture bsng config set SOURCES "/home"
assert_eq "2" "${RC}" "config set SOURCES => usage : ${OUTPUT}"
assert_contains "SOURCES was renamed DATA_PATHS" "${OUTPUT}" "le refus nomme le remplacement"
run_capture bsng config set FULL_SOURCE "/"
assert_eq "2" "${RC}" "config set FULL_SOURCE => usage : ${OUTPUT}"
assert_contains "was removed" "${OUTPUT}" "le refus dit que la clé est supprimée"
run_capture bsng config set KEEP_LAST 2
assert_eq "2" "${RC}" "config set KEEP_LAST => usage : ${OUTPUT}"
assert_contains "KEEP_SYSTEM_LAST and KEEP_DATA_LAST" "${OUTPUT}" "le refus nomme la paire"

# --- 5. la configuration du bac à sable reste valide ---------------------
run_capture bsng config check
assert_eq "0" "${RC}" "configuration du bac à sable acceptée : ${OUTPUT}"

printf 'renommage des clés : ok\n'
