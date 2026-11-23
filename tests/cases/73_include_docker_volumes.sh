#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : les volumes Docker sont sauvegardés, par une règle « + » de la liste.
#
# La liste livrée cache /var/lib/docker/* : les couches d'images se
# reconstruisent avec un `docker pull`. Les VOLUMES contiennent des données —
# une base, des fichiers déposés par un conteneur — et rien ne les reconstruit.
# Ils sont donc inclus par une règle `+ /var/lib/docker/volumes/***` placée
# AVANT l'exclusion : rsync applique les règles dans l'ordre et retient la
# première qui décide. Aucune clé de configuration pour ça — la liste est
# l'endroit où ces décisions se lisent.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

sandbox_init
# La liste livrée, pour de vrai : c'est elle qui porte la règle.
cp -- "${BSNG_ROOT}/share/templates/exclude-system.txt" "${CFG_DIR}/exclude-system.txt"

mkdir -p -- "${ROOT_SRC}/var/lib/docker/volumes/vol1" "${ROOT_SRC}/var/lib/docker/overlay2/abc"
printf 'données du volume\n' >"${ROOT_SRC}/var/lib/docker/volumes/vol1/data.txt"
printf 'couche d image\n' >"${ROOT_SRC}/var/lib/docker/overlay2/abc/layer.txt"

# --- 1. la règle est dans la liste, avant l'exclusion ---------------------
liste="${CFG_DIR}/exclude-system.txt"
n_inc=$(grep -c '^+ /var/lib/docker/volumes/\*\*\*$' "${liste}" || true)
assert_eq 1 "${n_inc}" "la liste porte la règle d'inclusion des volumes"
at_inc=$(grep -n '^+ /var/lib/docker/volumes/' "${liste}" | head -1 | cut -d: -f1)
at_exc=$(grep -n '^/var/lib/docker/\*' "${liste}" | head -1 | cut -d: -f1)
if [[ -z ${at_inc} || -z ${at_exc} ]] || ((at_inc >= at_exc)); then
	fail "l'inclusion doit précéder l'exclusion (ligne ${at_inc:-absente} vs ${at_exc:-absente})"
fi
ok "la règle « + » précède l'exclusion de /var/lib/docker/*"

# --- 2. le volume est copié, la couche non -------------------------------
run_capture bsng backup --only system
assert_eq 0 "${RC}" "backup system : ${OUTPUT}"
snap="${SYSSNAPS}/$(latest_id system)"
assert_exists "${snap}/system/var/lib/docker/volumes/vol1/data.txt"
assert_missing "${snap}/system/var/lib/docker/overlay2/abc/layer.txt"

# --- 3. sans la règle, le volume disparaît (l'aller ET le retour) --------
# C'est l'état d'une liste personnelle qui n'aurait pas la ligne : rien n'est
# inclus en douce par le code, la décision est bien dans le fichier.
grep -v '^+ /var/lib/docker/volumes/' "${liste}" >"${TS}/sans-inclusion.txt"
run_capture bsng config set EXCLUDE_SYSTEM "${TS}/sans-inclusion.txt"
assert_eq 0 "${RC}" "config set EXCLUDE_SYSTEM : ${OUTPUT}"
sleep 1
run_capture bsng backup --only system
assert_eq 0 "${RC}" "backup sans règle d'inclusion : ${OUTPUT}"
snap2="${SYSSNAPS}/$(latest_id system)"
assert_missing "${snap2}/system/var/lib/docker/volumes/vol1/data.txt"
ok "sans la règle, le volume n'est pas copié"

printf 'volumes docker inclus par la liste : ok\n'
