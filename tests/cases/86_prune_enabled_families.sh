#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# `prune` sans --only n'élague que les familles ACTIVES.
#
# Une famille éteinte (BACKUP_SYSTEM=false) n'est plus sauvegardée : décider de
# supprimer son historique parce qu'un drapeau est passé à false serait une
# suppression que personne n'a demandée. Et le bloc « nothing to prune in the
# system tree (no snapshot) » parlait d'un arbre que cette configuration ne
# touche plus — c'est ce que ce cas refuse. Le constat est maintenant une ligne
# en deux colonnes, nommée par la famille.
sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

mkdir -p "${HOME_SRC}/alice"
printf 'a\n' >"${HOME_SRC}/alice/a.txt"
run_capture bsng backup --only data
assert_eq "0" "${RC}" "sauvegarde de référence (data)"

# --- 1. système éteint : la famille n'apparaît pas du tout ------------------
run_capture bsng config set BACKUP_SYSTEM false
assert_eq "0" "${RC}" "BACKUP_SYSTEM=false accepté"
run_capture bsng prune --dry-run --yes
assert_eq "0" "${RC}" "prune sans --only"
assert_eq "" "$(printf '%s\n' "${OUTPUT}" | grep -E 'system tree|policy \(system\)' || true)" \
	"aucune ligne sur l'arbre système (ni « no snapshot »)"
assert_contains "nothing to prune (data)" "${OUTPUT}" "l'arbre actif est bien élagué"

# --- 2. --only system reste le moyen explicite de faire le ménage ----------
run_capture bsng prune --dry-run --yes --only system
assert_eq "0" "${RC}" "--only system sur une famille éteinte"
assert_contains "nothing to prune (system)" "${OUTPUT}" \
	"la demande explicite dit ce qu'elle trouve"

# --- 3. les deux familles éteintes : refus nommé, pas un run à vide --------
run_capture bsng config set BACKUP_DATA false
assert_eq "0" "${RC}" "BACKUP_DATA=false accepté"
run_capture bsng prune --dry-run --yes
assert_eq "2" "${RC}" "aucune famille active : refus d'usage"
assert_contains "BACKUP_SYSTEM and BACKUP_DATA are both false" "${OUTPUT}" \
	"le refus nomme les deux clés"

# --- 4. la vraie suppression suit la même règle ----------------------------
run_capture bsng config set BACKUP_SYSTEM true
run_capture bsng config set BACKUP_DATA true
run_capture bsng prune --yes
assert_eq "0" "${RC}" "prune réel sur les deux familles actives"
assert_exists "${SNAPS}/data/latest"

# --- 5. le plan JSON dit combien, et seulement pour un plan ----------------
# La TUI s'en sert pour ne pas demander « appliquer ? » quand il n'y a rien à
# jeter : elle lit un chiffre, pas une phrase.
run_capture bsng prune --dry-run --json
assert_eq "0" "${RC}" "plan JSON"
assert_contains '"family":"data"' "${OUTPUT}" "une ligne par arbre actif"
assert_contains '"to_delete":0' "${OUTPUT}" "rien à jeter : zéro"
run_capture bsng prune --json
assert_eq "2" "${RC}" "--json sans --dry-run est refusé"
assert_contains "--json describes a plan" "${OUTPUT}" "le refus dit quoi ajouter"

ok "prune sans --only ne touche que les familles actives"
