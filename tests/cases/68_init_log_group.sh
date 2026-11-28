#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
#
# Cas 68 — `init` crée le groupe nommé par LOG_GROUP quand il manque.
#
# En transport local et mountpoint, il n'existait aucun chemin pour le faire :
# `server-setup` refuse tout ce qui n'est pas ssh, et `init` s'arrêtait sur
# « LOG_GROUP names an unknown group » (3) en renvoyant l'utilisateur à un
# `groupadd` manuel qu'aucune sortie ne lui donnait — le gabarit le disait en
# commentaire, et c'était tout. `init` tourne déjà en root : il crée le groupe.
#
# Ce que ce cas prouve : la COMMANDE, pas le message. Faux `groupadd` qui
# journalise son argv et alimente le faux `getent` (sinon la validation
# suivante ne verrait pas le groupe créé). Il couvre aussi les deux autres
# branches : simulation (on annonce, on ne crée pas) et échec de `groupadd`
# (message de repli avec la commande exacte).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

fake=${TS}/fakebin
mkdir -p -- "${fake}"
export GROUPS_FILE=${TS}/groups.txt
export GROUPADD_LOG=${TS}/groupadd.log
: >"${GROUPS_FILE}"
: >"${GROUPADD_LOG}"

cat >"${fake}/getent" <<'FAKE'
#!/bin/sh
if [ "${1:-}" = group ] && [ -n "${2:-}" ]; then
	if grep -qxF -- "$2" "${GROUPS_FILE:-/dev/null}" 2>/dev/null; then
		printf '%s:x:4243:\n' "$2"
		exit 0
	fi
	exit 2
fi
exec /usr/bin/getent "$@"
FAKE

cat >"${fake}/groupadd" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"${GROUPADD_LOG:?}"
if [ "${GROUPADD_FAIL:-0}" = 1 ]; then
	exit 1
fi
printf '%s\n' "${1:-}" >>"${GROUPS_FILE:?}"
exit 0
FAKE

chmod +x -- "${fake}/getent" "${fake}/groupadd"
export PATH="${fake}:${PATH}"

mkdir -p -- "${TS}/dest" "${TS}/src"

write_conf() { # $1 = fichier, $2 = LOG_GROUP
	cat >"$1" <<EOF
DESTINATION="${TS}/dest"
DEST_TRANSPORT="local"
BACKUP_SYSTEM="false"
BACKUP_DATA="true"
DATA_ROOT="${TS}/src"
DATA_PATHS="."
LOG_GROUP="$2"
MIN_FREE="1GiB"
EOF
}

# Les groupes de test n'existent pas sur la machine : le cas ne prouverait rien
# avec un groupe déjà présent.
for g in bsnginitgrp bsngfailgrp bsngdrygrp; do
	if getent group "${g}" >/dev/null 2>&1; then
		fail "le groupe ${g} existe déjà sur cette machine : le cas ne prouverait rien"
	fi
done

# --- 1. le groupe manquant est créé -----------------------------------------
write_conf "${TS}/c1.conf" bsnginitgrp
run_capture "${BSNG_BIN}" --no-color --config "${TS}/c1.conf" init --yes
assert_eq 0 "${RC}" "init avec un LOG_GROUP absent : ${OUTPUT}"
# Une seule invocation, et son argv exact : c'est la commande qui compte, un
# message « groupe créé » passerait vert sans rien exécuter.
assert_eq "bsnginitgrp" "$(cat -- "${GROUPADD_LOG}")" "init crée le groupe par groupadd"
run_capture "${BSNG_BIN}" --no-color --config "${TS}/c1.conf" config check
assert_eq 0 "${RC}" "la configuration est valide une fois le groupe créé : ${OUTPUT}"

# --- 2. l'autre sens : sans LOG_GROUP, rien n'est touché --------------------
write_conf "${TS}/c2.conf" ""
: >"${GROUPADD_LOG}"
run_capture "${BSNG_BIN}" --no-color --config "${TS}/c2.conf" init --yes
assert_eq 0 "${RC}" "init sans LOG_GROUP : ${OUTPUT}"
assert_eq "" "$(cat -- "${GROUPADD_LOG}")" "aucun groupe créé quand LOG_GROUP est vide"

# --- 3. --dry-run annonce, sans rien exécuter -------------------------------
write_conf "${TS}/c3.conf" bsngdrygrp
: >"${GROUPADD_LOG}"
run_capture "${BSNG_BIN}" --no-color --config "${TS}/c3.conf" init --dry-run
assert_eq 0 "${RC}" "init --dry-run avec un groupe absent : ${OUTPUT}"
assert_contains "creating group bsngdrygrp" "${OUTPUT}" "la simulation annonce la création"
assert_eq "" "$(cat -- "${GROUPADD_LOG}")" "la simulation n'exécute aucun groupadd"

# --- 4. un groupadd qui échoue donne la commande exacte ---------------------
write_conf "${TS}/c4.conf" bsngfailgrp
: >"${GROUPADD_LOG}"
export GROUPADD_FAIL=1
run_capture "${BSNG_BIN}" --no-color --config "${TS}/c4.conf" init --yes
unset GROUPADD_FAIL
# En root, un groupadd refusé reste fatal et donne la commande à lancer. Hors
# root il n'y a pas de remède : on l'annonce et on continue (c'est la règle qui
# rend `init` utilisable — et la CI verte — sur une machine sans le groupe).
if ((EUID == 0)); then
	assert_eq 3 "${RC}" "un groupadd refusé sort en configuration (3) : ${OUTPUT}"
	assert_contains "sudo groupadd bsngfailgrp" "${OUTPUT}" "le repli donne la commande à lancer"
else
	assert_eq 0 "${RC}" "hors root, un groupadd refusé n'est pas fatal : ${OUTPUT}"
	assert_contains "log group not created" "${OUTPUT}" "hors root, l'échec est annoncé"
fi

# --- 5. le défaut livré : logbkp quand la clé manque ------------------------
# Lu sur une configuration qui n'a pas la ligne du tout : c'est le défaut du
# code, pas celui du gabarit (celui-ci est couvert par init, plus haut).
grep -v '^LOG_GROUP=' "${TS}/c2.conf" >"${TS}/c5.conf"
run_capture "${BSNG_BIN}" --no-color --config "${TS}/c5.conf" config get LOG_GROUP
assert_eq 0 "${RC}" "config get LOG_GROUP sans clé : ${OUTPUT}"
assert_contains "logbkp" "${OUTPUT}" "le défaut est logbkp"

printf 'init : groupe des journaux créé quand il manque\n'