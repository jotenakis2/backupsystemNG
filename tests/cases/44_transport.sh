#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : le transport déclaré décide de ce qu'on exige, et une valeur héritée est
# convertie une seule fois.
#
# Le piège que ce cas verrouille : un `local` qui acceptait indifféremment un
# disque branché et un montage réseau. Sur un NAS absent, la destination reste
# un répertoire vide du disque racine — le dépôt paraîtrait sain, il serait sur
# le mauvais disque. Le mode `mountpoint` existe pour refuser ce cas AVANT
# toute écriture.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. transport local : un dossier non monté est acceptable ----------------
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "transport local : sauvegarde acceptée sur un dossier simple"
avant=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)

# --- 2. le même dépôt déclaré « mountpoint » est refusé ---------------------
bsng config set DEST_TRANSPORT mountpoint >/dev/null
run_capture bsng backup --only specific
assert_eq "4" "${RC}" "transport mountpoint sans montage => code 4"
assert_contains "n'est pas un point de montage" "${OUTPUT}" "message qui nomme la cause"
apres=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
assert_eq "${avant}" "${apres}" "aucun snapshot créé par le run refusé"
bsng config set DEST_TRANSPORT local >/dev/null

# Le refus vaut pour toutes les commandes qui lisent le dépôt, pas seulement
# pour la sauvegarde : `list` passe par la même vérification d'identité.
bsng config set DEST_TRANSPORT mountpoint >/dev/null
run_capture bsng list
assert_eq "4" "${RC}" "transport mountpoint : list refusé aussi"
bsng config set DEST_TRANSPORT local >/dev/null

# --- 3. migration : « local » sur un point de montage devient « mountpoint » -
# On ne peut pas monter dans le bac à sable : la sonde « mountpoint » est
# remplacée par une fonction exportée. On éprouve la décision, pas la topologie.
mig=${TS}/migration.conf
printf 'DESTINATION="%s"\nDEST_TRANSPORT="local"\nMIN_FREE="1M"\nEMAIL=""\n' "${DEST}" >"${mig}"

mountpoint() { return 0; }
export -f mountpoint
# « config show » ne migre plus (c'est une lecture) : on passe par une commande
# qui écrit, comme le ferait un run.
run_capture "${BSNG_BIN}" --no-color --config "${mig}" config set EMAIL ""
unset -f mountpoint
assert_eq "0" "${RC}" "config set avec la sonde simulée : ${OUTPUT}"
assert_contains "converti en mountpoint" "${OUTPUT}" "la migration se signale"
assert_contains "$(printf 'DEST_TRANSPORT="mountpoint"')" "$(cat -- "${mig}")" \
	"valeur réécrite dans le fichier"
run_capture "${BSNG_BIN}" --no-color --config "${mig}" config get DEST_TRANSPORT
assert_eq "mountpoint" "${OUTPUT}" "la valeur effective est mountpoint"

exit 0
