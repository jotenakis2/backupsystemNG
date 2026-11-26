#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# archive sans --part : les DEUX arbres.
#
# Refuser la lecture parce que l'identifiant existe dans system ET dans data
# obligeait à lancer la commande deux fois pour un seul travail, alors que
# `verify` et « delete backups » parcourent déjà les deux. `--part` garde son
# rôle : il restreint à un arbre.

sandbox_init
mkdir -p "${HOME_SRC}/alice"
echo "a" >"${HOME_SRC}/alice/a.txt"
bsng config set DATA_PATHS "alice" >/dev/null 2>&1

run_capture bsng backup
assert_eq "0" "${RC}" "sauvegarde des deux arbres"
id=$(latest_id)
mkdir -p -- "${TS}/out"

# --- sans --part : deux archives, une par arbre ----------------------------
run_capture bsng archive --snapshot "${id}" --output "${TS}/out"
assert_eq "0" "${RC}" "archive sans --part réussit"
assert_exists "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"
assert_exists "${TS}/out/${HOST_SAFE}-data-${id}.tar.zst"

# --- --part restreint à un arbre ------------------------------------------
rm -f -- "${TS}/out"/*.tar.zst "${TS}/out"/*.sha256
run_capture bsng archive --snapshot "${id}" --part data --output "${TS}/out"
assert_eq "0" "${RC}" "archive --part data réussit"
assert_exists "${TS}/out/${HOST_SAFE}-data-${id}.tar.zst"
assert_missing "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"

# --- snapshot présent dans un seul arbre : pas d'erreur --------------------
# Même dépôt, arbre data retiré : `latest` ne désigne plus rien dans data, et
# l'archivage ne doit pas s'en plaindre.
rm -f -- "${TS}/out"/*.tar.zst "${TS}/out"/*.sha256
run_capture bsng delete backups "${id}" --part data --yes
assert_eq "0" "${RC}" "arbre data retiré"
run_capture bsng archive --snapshot "${id}" --output "${TS}/out"
assert_eq "0" "${RC}" "un snapshot d'un seul arbre s'archive sans --part"
assert_exists "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"
assert_missing "${TS}/out/${HOST_SAFE}-data-${id}.tar.zst"

printf 'archive des deux arbres : ok\n'
