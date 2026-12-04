#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 136 — le verrou du dépôt a deux formes, et elles ne doivent pas se bloquer.
#
# Un client qui atteint le dépôt par un MONTAGE (NFS, autofs) tient un fichier
# par flock() ; l'assistant `bsng-lock` d'un accès SSH pose un RÉPERTOIRE, parce
# que mkdir est atomique entre clients d'un même export. Les deux s'appellent
# `.backupsystem/lock` : un fichier laissé par un run terminé faisait répondre
# « cannot create the lock » au run ssh suivant, indéfiniment.
set -uo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
sandbox_init

LOCK="${DEST}/.backupsystem/lock"
HELPER="${BSNG_ROOT}/share/nas/bsng-lock.sh"

# --- 1. un fichier-flock laissé par un run terminé ne bloque plus l'assistant -
bsng --no-color backup --only data >/dev/null 2>&1
assert_exists "${LOCK}" "le run local laisse le fichier de verrou (trace du détenteur)"
out=$(BSNG_LOCK_ROOT="${DEST}" sh "${HELPER}" acquire "${DEST}" 2>&1) && rc=0 || rc=$?
assert_eq "0" "${rc}" "assistant ssh sur un fichier libre : ${out}"
assert_is_dir "${LOCK}" "l'assistant a posé sa forme répertoire"
rmdir "${LOCK}" 2>/dev/null || true

# --- 2. fichier-flock TENU : l'assistant refuse ------------------------------
(
	exec 9>>"${LOCK}"
	flock 9
	sleep 3
) &
holder=$!
sleep 0.4
out=$(BSNG_LOCK_ROOT="${DEST}" sh "${HELPER}" acquire "${DEST}" 2>&1) && rc=0 || rc=$?
assert_eq "3" "${rc}" "assistant ssh sur un verrou tenu : refus (${rc})"
kill "${holder}" 2>/dev/null || true
wait "${holder}" 2>/dev/null || true

# --- 3. répertoire posé (forme ssh) : le run local refuse --------------------
rm -f -- "${LOCK}"
mkdir -- "${LOCK}"
run_capture bsng --no-color backup --only data
assert_eq "8" "${RC}" "run local devant un verrou ssh : refus (${RC})"
assert_contains "through ssh" "${OUTPUT}" "le refus nomme la forme ssh"

# --- 4. --break-lock la retire -------------------------------------------------
run_capture bsng --no-color backup --only data --break-lock
assert_eq "0" "${RC}" "break-lock passe : ${OUTPUT}"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est écrit"

exit 0
