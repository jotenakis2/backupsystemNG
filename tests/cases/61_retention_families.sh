#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : rétention PAR FAMILLE (étape 5 de la v3).
#
# Trois exigences, prouvées sur le disque et pas sur un message :
#   - chaque arbre est élagué avec SA politique (system 1/0/0/0, data 2/0/0/0) ;
#   - une passe dans un arbre ne voit ni ne compte les snapshots de l'autre :
#     un prune data ne supprime rien dans system, et inversement ;
#   - chaque arbre répare SON lien latest, sans toucher à celui de l'autre.
#
# Le piège de l'ordre est verrouillé à part : deux snapshots dont l'identifiant
# se classe à l'envers de STARTED_UTC (changement d'heure) — garder le « plus
# grand » identifiant supprimerait le vrai dernier.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

mk_snap() {
	local fam=$1 id=$2 start=$3
	local dir="${SYSSNAPS}"
	[[ ${fam} == data ]] && dir="${DATASNAPS}"
	mkdir -p -- "${dir}/${id}/meta"
	if [[ ${fam} == data ]]; then
		mkdir -p -- "${dir}/${id}/data"
	else
		mkdir -p -- "${dir}/${id}/system"
	fi
	printf 'SCHEMA=3\nSNAPSHOT_ID=%s\nSTATUS=success\nPARTS=%s\nSTARTED_UTC=%s\n' \
		"${id}" "${fam}" "${start}" >"${dir}/${id}/manifest.env"
}

set_policy() {
	local fam=$1 last=$2
	bsng config set "KEEP_${fam^^}_LAST" "${last}" >/dev/null
	bsng config set "KEEP_${fam^^}_DAILY" 0 >/dev/null
	bsng config set "KEEP_${fam^^}_WEEKLY" 0 >/dev/null
	bsng config set "KEEP_${fam^^}_MONTHLY" 0 >/dev/null
}

reset_trees() {
	rm -rf -- "${SNAPS}"
	mkdir -p -- "${SYSSNAPS}" "${DATASNAPS}"
}

# --- 1. deux arbres, deux politiques, un dry-run montre LES DEUX plans -----
reset_trees
mk_snap system 2026-03-01T02-00-00Z 2026-03-01T02:00:00Z
mk_snap system 2026-03-08T02-00-00Z 2026-03-08T02:00:00Z
mk_snap data 2026-03-02T02-00-00Z 2026-03-02T02:00:00Z
mk_snap data 2026-03-03T02-00-00Z 2026-03-03T02:00:00Z
mk_snap data 2026-03-04T02-00-00Z 2026-03-04T02:00:00Z
mk_snap data 2026-03-05T02-00-00Z 2026-03-05T02:00:00Z
mk_snap data 2026-03-06T02-00-00Z 2026-03-06T02:00:00Z
ln -sfn -- 2026-03-08T02-00-00Z "${SYSSNAPS}/latest"
ln -sfn -- 2026-03-02T02-00-00Z "${DATASNAPS}/latest"
set_policy system 1
set_policy data 2

run_capture bsng prune --dry-run --yes
assert_eq "0" "${RC}" "prune --dry-run sur les deux arbres : ${OUTPUT}"
assert_contains "policy (system)" "${OUTPUT}" \
assert_contains "last 1, daily 0, weekly 0, monthly 0" "${OUTPUT}" \
	"le plan system utilise SA politique"
assert_contains "policy (data)" "${OUTPUT}" \
assert_contains "last 2, daily 0, weekly 0, monthly 0" "${OUTPUT}" \
	"le plan data utilise SA politique"
assert_contains "to delete" "${OUTPUT}" "system : la victime est listée"
assert_contains "2026-03-01T02-00-00Z" "${OUTPUT}" "system : l'identifiant est en colonne 2"
assert_contains "to delete" "${OUTPUT}" "data : la victime est listée"
assert_contains "2026-03-02T02-00-00Z" "${OUTPUT}" "data : l'identifiant est en colonne 2"
assert_exists "${SYSSNAPS}/2026-03-01T02-00-00Z"
assert_exists "${DATASNAPS}/2026-03-02T02-00-00Z"
assert_eq "2026-03-02T02-00-00Z" "$(latest_id data)" "une simulation ne répare pas le lien data"

# --- 2. un prune data ne touche pas l'arbre system ------------------------
run_capture bsng prune --only data --yes
assert_eq "0" "${RC}" "prune --only data : ${OUTPUT}"
assert_contains "policy (data)" "${OUTPUT}" "la passe data a bien eu lieu"
if [[ ${OUTPUT} == *"system tree"* ]]; then
	fail "un prune --only data ne doit pas ouvrir l'arbre system : ${OUTPUT}"
fi
assert_exists "${DATASNAPS}/2026-03-05T02-00-00Z"
assert_exists "${DATASNAPS}/2026-03-06T02-00-00Z"
assert_missing "${DATASNAPS}/2026-03-02T02-00-00Z"
assert_missing "${DATASNAPS}/2026-03-03T02-00-00Z"
assert_missing "${DATASNAPS}/2026-03-04T02-00-00Z"
# les deux snapshots system existent toujours : ils n'ont été ni vus ni comptés
assert_exists "${SYSSNAPS}/2026-03-01T02-00-00Z"
assert_exists "${SYSSNAPS}/2026-03-08T02-00-00Z"
assert_eq "2026-03-08T02-00-00Z" "$(latest_id system)" "latest system intact"
assert_eq "2026-03-06T02-00-00Z" "$(latest_id data)" "latest data réparé DANS data"

# --- 3. un prune system ne touche pas l'arbre data ------------------------
run_capture bsng prune --only system --yes
assert_eq "0" "${RC}" "prune --only system : ${OUTPUT}"
assert_contains "policy (system)" "${OUTPUT}" "la passe system a bien eu lieu"
if [[ ${OUTPUT} == *"data tree"* ]]; then
	fail "un prune --only system ne doit pas ouvrir l'arbre data : ${OUTPUT}"
fi
assert_exists "${SYSSNAPS}/2026-03-08T02-00-00Z"
assert_missing "${SYSSNAPS}/2026-03-01T02-00-00Z"
assert_exists "${DATASNAPS}/2026-03-05T02-00-00Z"
assert_exists "${DATASNAPS}/2026-03-06T02-00-00Z"
assert_eq "2026-03-06T02-00-00Z" "$(latest_id data)" "latest data toujours intact"

# --- 4. l'ordre est STARTED_UTC, pas le texte de l'identifiant -----------
reset_trees
# Même heure locale, deux offsets : l'identifiant « +0200 » se classe APRÈS
# « +0100 », mais l'instant UTC de +0200 est ANTÉRIEUR.
mk_snap system 2026-10-31T02-30-00+0200 2026-10-31T00:30:00Z
mk_snap system 2026-10-31T02-30-00+0100 2026-10-31T01:30:00Z
ln -sfn -- 2026-10-31T02-30-00+0200 "${SYSSNAPS}/latest"
set_policy system 1

run_capture bsng prune --only system --yes
assert_eq "0" "${RC}" "prune avec identifiants hors ordre UTC : ${OUTPUT}"
assert_exists "${SYSSNAPS}/2026-10-31T02-30-00+0100"
assert_missing "${SYSSNAPS}/2026-10-31T02-30-00+0200"
assert_eq "2026-10-31T02-30-00+0100" "$(latest_id system)" \
	"latest suit l'instant UTC, pas l'ordre lexicographique"

# --- 5. arbre vide : une passe, aucun échec ------------------------------
rm -rf -- "${DATASNAPS}"
run_capture bsng prune --only data --yes
assert_eq "0" "${RC}" "prune d'un arbre vide : ${OUTPUT}"
assert_contains "nothing to prune in the data tree (no snapshot)" "${OUTPUT}" \
	"l'arbre vide est dit tel quel"

# --- 6. sans --only : deux passes, deux politiques, deux latest ----------
reset_trees
mk_snap system 2026-04-01T02-00-00Z 2026-04-01T02:00:00Z
mk_snap system 2026-04-08T02-00-00Z 2026-04-08T02:00:00Z
mk_snap system 2026-04-15T02-00-00Z 2026-04-15T02:00:00Z
mk_snap data 2026-04-01T02-00-00Z 2026-04-01T02:05:00Z
mk_snap data 2026-04-02T02-00-00Z 2026-04-02T02:05:00Z
mk_snap data 2026-04-03T02-00-00Z 2026-04-03T02:05:00Z
mk_snap data 2026-04-04T02-00-00Z 2026-04-04T02:05:00Z
ln -sfn -- 2026-04-01T02-00-00Z "${SYSSNAPS}/latest"
ln -sfn -- 2026-04-01T02-00-00Z "${DATASNAPS}/latest"
set_policy system 2
set_policy data 3

run_capture bsng prune --yes
assert_eq "0" "${RC}" "prune des deux arbres : ${OUTPUT}"
assert_contains "policy (system)" "${OUTPUT}" "politique system appliquée"
assert_contains "last 2, daily 0, weekly 0, monthly 0" "${OUTPUT}" "politique system appliquée (valeurs)"
assert_contains "policy (data)" "${OUTPUT}" "politique data appliquée"
assert_contains "last 3, daily 0, weekly 0, monthly 0" "${OUTPUT}" "politique data appliquée (valeurs)"
assert_missing "${SYSSNAPS}/2026-04-01T02-00-00Z"
assert_exists "${SYSSNAPS}/2026-04-08T02-00-00Z"
assert_exists "${SYSSNAPS}/2026-04-15T02-00-00Z"
assert_missing "${DATASNAPS}/2026-04-01T02-00-00Z"
assert_exists "${DATASNAPS}/2026-04-02T02-00-00Z"
assert_exists "${DATASNAPS}/2026-04-03T02-00-00Z"
assert_exists "${DATASNAPS}/2026-04-04T02-00-00Z"
assert_eq "2026-04-15T02-00-00Z" "$(latest_id system)" "latest system réparé dans son arbre"
assert_eq "2026-04-04T02-00-00Z" "$(latest_id data)" "latest data réparé dans son arbre"

# --- 7. l'option par famille écrase la configuration ---------------------
run_capture bsng prune --only data --keep-data-last 1 --keep-data-daily 0 \
	--keep-data-weekly 0 --keep-data-monthly 0 --dry-run --yes
assert_eq "0" "${RC}" "prune --keep-data-* : ${OUTPUT}"
assert_contains "policy (data)" "${OUTPUT}" \
	"l'option --keep-data-last écrase KEEP_DATA_LAST"

# --- 8. les anciens compteurs et --only all sont refusés -----------------
run_capture bsng prune --keep-last 1 --yes
assert_eq "2" "${RC}" "prune --keep-last => usage : ${OUTPUT}"
assert_contains "--keep-system-last and --keep-data-last" "${OUTPUT}" "le refus nomme la paire"

run_capture bsng prune --only all --yes
assert_eq "2" "${RC}" "prune --only all => usage : ${OUTPUT}"
assert_contains "omit --only" "${OUTPUT}" "le refus dit la sortie"

printf 'rétention par famille : ok\n'
