#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# `delete store` : le dépôt et lui seul.
#
# `delete all` emportait snapshots, journaux ET la configuration ; il n'existait
# rien pour « je veux repartir de zéro sur ce dépôt, mais je garde mon fichier
# de configuration ». C'est ce que fait `store` : l'arbre de cet hôte et les
# métadonnées du dépôt (identité, verrou, journaux), la configuration restant.
sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde de référence"
repo=$(basename -- "${REPO}")
assert_is_dir "${REPO}"
assert_exists "${DEST}/.backupsystem/identity.json"

# --- 1. le mot du dépôt est exigé ------------------------------------------
run_tty_capture "oui" "${BSNG_BIN}" --no-color --config "${CONF}" delete store
assert_eq "9" "${RC}" "mot faux => annulé (9)"
assert_is_dir "${REPO}" "rien n'a été supprimé"

# --- 2. mot recopié : le dépôt part, la configuration reste ----------------
run_tty_capture "${repo}" "${BSNG_BIN}" --no-color --config "${CONF}" delete store
assert_eq "0" "${RC}" "delete store avec le mot du dépôt"
assert_missing "${REPO}"
assert_missing "${DEST}/.backupsystem"
assert_exists "${CONF}"
# La racine reste (vide) : la configuration la désigne, et une destination
# absente serait réinterprétée au run suivant.
assert_is_dir "${DEST}"
ok "le dépôt est effacé, la configuration conservée"

# --- 3. dépôt effacé : la sauvegarde refuse tant qu'on n'initialise pas ----
# C'est le contrat : le store EST la destination. Le fichier de configuration
# survit, mais il ne désigne plus rien tant que `init` n'a pas reposé l'identité.
run_capture bsng backup --only system
assert_eq "4" "${RC}" "sans dépôt, la sauvegarde refuse"
assert_contains "not initialized" "${OUTPUT}" "le message dit quoi faire"

printf 'delete store : ok\n'
