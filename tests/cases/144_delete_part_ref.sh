#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : `delete data REF` vise CE snapshot, pas tout l'arbre.
#
# Mesuré : `bsng --user delete data 2026-12-05T17-58-14+0100-USERDATA` répondait
# « deleting part (data tree) data · from 2 snapshots » — la référence était
# IGNORÉE, et la cible data signifiait « retirer cette partie de TOUS les
# snapshots ». Sur une commande destructive, un argument ignoré en silence n'a
# aucun recours : il doit être lu, ou refusé.
#
# La forme de masse garde son sens (sans référence), et elle ne prétend plus
# avoir supprimé en --dry-run.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
bsng config set BACKUP_SYSTEM false >/dev/null
mkdir -p -- "${HOME_SRC}/alice"
printf 'a\n' >"${HOME_SRC}/alice/a.txt"
bsng backup --only data >/dev/null
sleep 1
printf 'b\n' >"${HOME_SRC}/alice/b.txt"
bsng backup --only data >/dev/null

ids() { bsng list --part data --json 2>/dev/null | sed 's/},{/}\n{/g' | sed -n 's/.*"id":"\([^"]*\)".*/\1/p'; }
mapfile -t all < <(ids)
((${#all[@]} == 2)) || fail "deux snapshots attendus, ${#all[@]} trouvés : ${all[*]}"
vieux=${all[-1]}
recent=${all[0]}

# --- 1. la référence est LUE : un seul snapshot perd sa partie data --------
run_capture bsng delete data "${vieux}" --yes
assert_eq 0 "${RC}" "delete data REF : ${OUTPUT}"
assert_contains "deleting snapshot (data tree)" "${OUTPUT}" "la ligne dit quel snapshot"
case ${OUTPUT} in
*"from 2 snapshots"*|*"from all data snapshots"*) fail "la cible de masse a encore répondu : ${OUTPUT}" ;;
*) ok "la cible est ce snapshot, pas l'arbre entier" ;;
esac
assert_missing "${REPO}/snapshots/data/${vieux}"
assert_is_dir "${REPO}/snapshots/data/${recent}"

# --- 2. une référence sur une cible qui n'en prend pas est REFUSÉE ---------
for cible in logs restore config store; do
	run_capture bsng delete "${cible}" "${recent}" --yes
	assert_eq 2 "${RC}" "delete ${cible} REF : erreur d'usage (${RC})"
	assert_contains "takes no reference" "${OUTPUT}" "le refus dit que l'argument serait ignoré (${cible})"
done

# --- 3. la forme de masse existe toujours, sans référence ------------------
run_capture bsng delete data --dry-run --yes
assert_eq 0 "${RC}" "delete data (masse) en dry-run : ${OUTPUT}"
assert_contains "from 1 snapshot" "${OUTPUT}" "la masse annonce son étendue"
assert_contains "nothing deleted" "${OUTPUT}" "un dry-run ne prétend pas avoir supprimé"
assert_is_dir "${REPO}/snapshots/data/${recent}/data"

# --- 4. même mensonge corrigé pour les dossiers de restauration ------------
rd=${TS}/restore-data
mkdir -p -- "${rd}/reste"
bsng config set RESTORE_DIR_DATA "${rd}" >/dev/null
bsng config set RESTORE_DIR_SYSTEM "${TS}/restore-system" >/dev/null
run_capture bsng delete restore --dry-run --yes
assert_eq 0 "${RC}" "delete restore en dry-run : ${OUTPUT}"
assert_contains "nothing emptied" "${OUTPUT}" "le dry-run de restore ne prétend pas avoir vidé"
assert_is_dir "${rd}/reste"

ok "delete data REF vise ce snapshot ; une référence ignorée est refusée"
