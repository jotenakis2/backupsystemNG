#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : génération de snapshot (SCHEMA).
#
# Le manifeste porte SCHEMA depuis toujours, mais rien ne le lisait : un snapshot
# d'une autre forme était interprété au hasard — un dossier de partie absent
# passait pour « pas demandé ». Le contrôle est fait là où l'on OUVRE un
# snapshot, jamais au listage ni à la suppression : on doit pouvoir inventorier
# et supprimer ce qu'on ne sait plus lire.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde courante"
id=$(latest_id)
assert_contains "SCHEMA=3" "$(cat "${SYSSNAPS}/${id}/manifest.env")" "le manifeste déclare la génération courante"

# --- un snapshot d'une autre génération -----------------------------------
vieux="2020-01-01T00-00-00+0100"
mkdir -p -- "${SYSSNAPS}/${vieux}/system"
printf 'SCHEMA=2\nSNAPSHOT_ID=%s\nSTARTED_UTC=2020-01-01T00:00:00Z\nPARTS=system\nSTATUS=success\n' \
	"${vieux}" >"${SYSSNAPS}/${vieux}/manifest.env"

# Ouverture refusée, avec les deux numéros et le remède.
run_capture bsng restore --snapshot "${vieux}" --to "${TS}/vieux" --mkdir --part system
assert_eq "4" "${RC}" "restore d'un snapshot d'une autre génération => 4"
assert_contains "schema 2" "${OUTPUT}" "le message nomme le schéma lu"
assert_contains "reads 3" "${OUTPUT}" "le message nomme le schéma attendu"
assert_contains "delete backups --snapshot" "${OUTPUT}" "le remède est nommé"

run_capture bsng verify --snapshot "${vieux}" --health
assert_eq "4" "${RC}" "verify d'un snapshot d'une autre génération => 4"

# Le listage reste possible : on doit pouvoir constater qu'il existe.
run_capture bsng list snapshots
assert_eq "0" "${RC}" "list fonctionne toujours"
assert_contains "${vieux}" "${OUTPUT}" "le snapshot étranger est listé"

# Et la suppression reste possible, sinon on ne pourrait jamais s'en débarrasser.
run_capture bsng delete backups --snapshot "${vieux}" --yes
assert_eq "0" "${RC}" "delete fonctionne sur un snapshot d'une autre génération"
assert_missing "${SYSSNAPS}/${vieux}"
# La suppression est CIBLÉE : si elle effaçait l'arbre entier, le snapshot courant
# disparaîtrait aussi et l'assertion précédente passerait pour la mauvaise raison.
assert_exists "${SYSSNAPS}/${id}/manifest.env" "le snapshot courant survit à la suppression de l'ancien"

# --- manifeste sans SCHEMA ------------------------------------------------
sans="2020-01-02T00-00-00+0100"
mkdir -p -- "${SYSSNAPS}/${sans}/system"
printf 'SNAPSHOT_ID=%s\nSTATUS=success\nPARTS=system\n' "${sans}" >"${SYSSNAPS}/${sans}/manifest.env"
run_capture bsng restore --snapshot "${sans}" --to "${TS}/sans" --mkdir --part system
assert_eq "4" "${RC}" "manifeste sans SCHEMA => 4"
assert_contains "schema missing" "${OUTPUT}" "l'absence est dite, pas interprétée"

printf 'schema : ok\n'
