#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 117 — un dépôt qui ne répond pas ne doit jamais ressembler à un dépôt vide.
#
# Trois commandes de suppression listaient le dépôt dans une substitution de
# PROCESSUS : `mapfile -t ids < <(snap_list)`. Un échec du listing mourait dans
# le sous-shell, la liste restait vide, et la commande répondait « no snapshot »
# ou « nothing to rotate » avec un code 0 — un succès annoncé pour un travail
# qui n'avait même pas été examiné. Sur `delete older-than`, c'est un script
# appelant qui enchaîne en croyant la place libérée.
#
# Les sites sont éprouvés par leur FONCTION : faire échouer un listing réel
# demanderait un transport ssh cassé, et le défaut ne dépend pas de la cause de
# l'échec — seulement du fait qu'il est ignoré. On remplace donc `snap_list` et
# `repo_list` par des doublures qui rendent 1, et on exige un refus explicite.

LIB="${BSNG_ROOT}/lib"

# --- delete part : snap_list échoue --------------------------------------
rc=0
OUTPUT=$(bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_delete.sh"
	snap_list() { return 1; }
	delete_part system
' _ "${LIB}" 2>&1) || rc=$?
assert_eq "4" "${rc}" "delete part : dépôt injoignable => refus (4), pas un succès"
assert_contains "nothing was deleted" "${OUTPUT}" "le refus dit que rien n'a été supprimé"
case ${OUTPUT} in
*"no snapshot"*) fail "delete part : le dépôt muet est encore lu comme « aucun snapshot »" ;;
*) ;;
esac

# --- delete older-than : snap_list échoue --------------------------------
rc=0
OUTPUT=$(bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_delete.sh"
	snap_list() { return 1; }
	SNAP_FAMILIES=(system)
	DEST_REPO=depot OPT_OLDER_THAN=3d
	delete_backups_older_than
' _ "${LIB}" 2>&1) || rc=$?
assert_eq "4" "${rc}" "delete older-than : dépôt injoignable => refus (4)"
assert_contains "nothing was deleted" "${OUTPUT}" "le refus dit que rien n'a été supprimé"

# --- delete logs : repo_list échoue --------------------------------------
rc=0
OUTPUT=$(bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_delete.sh"
	LOG_DIR=/depot/logs
	repo_rel() { printf "%s" "logs"; }
	repo_dir_exists() { return 0; }
	repo_list() { return 1; }
	delete_logs
' _ "${LIB}" 2>&1) || rc=$?
assert_eq "4" "${rc}" "delete logs : dépôt injoignable => refus (4)"
assert_contains "nothing was deleted" "${OUTPUT}" "le refus dit que rien n'a été supprimé"
case ${OUTPUT} in
*"no log at the repository level"*) fail "delete logs : le dépôt muet est encore lu comme « aucun journal »" ;;
*) ;;
esac

# --- journaux d'un dépôt distant : repo_list échoue ----------------------
rc=0
OUTPUT=$(bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_delete.sh"
	dest_is_remote() { return 0; }
	repo_rel() { printf "%s" "logs"; }
	repo_list() { return 1; }
	_delete_entries /depot/logs
' _ "${LIB}" 2>&1) || rc=$?
assert_eq "4" "${rc}" "logs distants : dépôt injoignable => refus (4)"
assert_contains "nothing was deleted" "${OUTPUT}" "le refus dit que rien n'a été supprimé"

printf 'suppression sans dépôt : ok\n'
