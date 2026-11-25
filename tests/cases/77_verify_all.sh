#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
#
# Cas 77 — `verify --snapshot all` : parcourir le dépôt entier.
#
# La commande ne répondait que sur un snapshot nommé. Un doute sur le disque ou
# une restauration demandent l'inverse : « l'ensemble tient-il debout ? ».
# Trois règles à prouver :
#   • le parcours couvre les deux arbres et s'arrête sur un bilan chiffré ;
#   • un vrai échec (empreinte fausse) fait sortir en 10, sans arrêter le
#     parcours — les snapshots suivants sont quand même contrôlés ;
#   • un snapshot sans empreintes est nommé et sauté (code 0), parce qu'un dépôt
#     qui a de l'histoire en contient forcément, et qu'un refus net au premier
#     rendrait la commande inutilisable.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

bsng config set CHECKSUMS full >/dev/null 2>&1
bsng backup --only system >/dev/null 2>&1
sleep 1
bsng backup --only data >/dev/null 2>&1

sys_snap=$(readlink -f "${DEST}"/*/snapshots/system/latest)
data_snap=$(readlink -f "${DEST}"/*/snapshots/data/latest)

# --- 1. parcours sain : deux arbres, bilan ---------------------------------
run_capture bsng verify --snapshot all
assert_eq "0" "${RC}" "verify all sur un dépôt sain : ${OUTPUT}"
assert_contains "verify all" "${OUTPUT}" "le parcours se ferme sur un bilan"
assert_contains "2 snapshots · 2 verified" "${OUTPUT}" "les deux arbres sont comptés"
n_fam=$(printf '%s\n' "${OUTPUT}" | grep -c 'family: ')
assert_eq "2" "${n_fam}" "un en-tête par arbre parcouru"
ok "parcours sain : deux arbres, bilan chiffré"

# --- 2. un échec réel : code 10, parcours poursuivi ------------------------
# On casse un fichier RÉELLEMENT empreint (le premier de la liste), pas un
# fichier quelconque : sinon le contrôle passe et le cas ne prouve rien.
target=$(awk '{print $2; exit}' "${sys_snap}/checksums.sha256")
printf 'corrompu\n' >>"${sys_snap}/${target#./}"
run_capture bsng verify --snapshot all
assert_eq "10" "${RC}" "un échec d'empreinte sort en 10 : ${OUTPUT}"
assert_contains "1 verified, 1 failed" "${OUTPUT}" "le bilan sépare vérifié et échoué"
n_ok_lines=$(printf '%s\n' "${OUTPUT}" | grep -c 'verified$')
assert_eq "1" "${n_ok_lines}" "le second snapshot a quand même été contrôlé"
ok "échec d'empreinte : code 10, parcours poursuivi"

# --- 3. snapshot sans empreintes : nommé, sauté, code 0 --------------------
rm -f -- "${sys_snap}/checksums.sha256"
run_capture bsng verify --snapshot all
assert_eq "0" "${RC}" "un snapshot sans empreintes ne fait pas échouer le parcours : ${OUTPUT}"
assert_contains "no checksums, skipped" "${OUTPUT}" "le snapshot sauté est nommé"
assert_contains "1 verified, 1 skipped" "${OUTPUT}" "le bilan compte les sautés"
ok "snapshot sans empreintes : nommé, sauté, code 0"

# --- 4. restrictions ------------------------------------------------------
run_capture bsng verify --snapshot all --part data
assert_eq "0" "${RC}" "restreint à un arbre : ${OUTPUT}"
assert_contains "1 snapshot · 1 verified" "${OUTPUT}" "seul l'arbre demandé est parcouru"
run_capture bsng verify --snapshot all --health
assert_eq "0" "${RC}" "parcours en mode --health : ${OUTPUT}"
assert_contains "2 snapshots · 2 verified" "${OUTPUT}" "les deux arbres relus"
ok "restrictions --part et --health"

# --- 5. JSON : un seul document, une entrée par snapshot -------------------
run_capture bsng verify --snapshot all --json
assert_eq "0" "${RC}" "JSON : ${OUTPUT}"
count=$(printf '%s' "${OUTPUT}" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["count"], len(d["snapshots"]))' 2>/dev/null) || count=""
assert_eq "2 2" "${count}" "le document porte count et une entrée par snapshot"
ok "JSON : un seul document, count et entrées"
