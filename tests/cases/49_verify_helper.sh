#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : l'assistant d'empreintes du serveur (share/nas/bsng-verify.sh).
#
# Il tourne en root sur le serveur et c'est lui qui rend CHECKSUMS utilisable en
# transport ssh : la lecture se fait sur le disque du NAS, rien ne traverse le
# réseau. Ce cas l'exécute POUR DE VRAI — un assistant réécrit dans le faux ssh
# d'un autre cas ne prouverait rien.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

HELPER="${BSNG_ROOT}/share/nas/bsng-verify.sh"
[[ -x ${HELPER} ]] || fail "assistant absent ou non exécutable : ${HELPER}"

ROOT="${TS}/serveur"
CIBLE="${ROOT}/hote/snapshots/2026-01-01T00-00-00+0000"
mkdir -p -- "${CIBLE}/system/etc" "${CIBLE}/meta"
printf 'a\n' >"${CIBLE}/system/etc/motd"
printf 'b\n' >"${CIBLE}/system/etc/hostname"
printf 'c\n' >"${CIBLE}/meta/run-info.txt"

helper() { BSNG_VERIFY_ROOT="${ROOT}" bash "${HELPER}" "$@" 2>&1; }

# --- record : tout le dossier ---------------------------------------------
run_capture helper record "${CIBLE}"
assert_eq "0" "${RC}" "record : ${OUTPUT}"
assert_contains "CHECKED=3" "${OUTPUT}" "trois fichiers empreints"
assert_exists "${CIBLE}/checksums.sha256"

# le fichier d'empreintes ne s'empreint pas lui-même
run_capture helper record "${CIBLE}"
assert_contains "CHECKED=3" "${OUTPUT}" "le fichier d'empreintes ne se compte pas"

# --- check : intact ------------------------------------------------------
run_capture helper check "${CIBLE}"
assert_eq "0" "${RC}" "check intact : ${OUTPUT}"
assert_contains "CHECKED=3" "${OUTPUT}" "contrôle complet annoncé"

# --- check : un octet de trop -------------------------------------------
printf 'x' >>"${CIBLE}/system/etc/motd"
run_capture helper check "${CIBLE}"
assert_eq "1" "${RC}" "fichier altéré => 1 : ${OUTPUT}"
assert_contains "FAILED" "${OUTPUT}" "l'échec est nommé"
assert_contains "motd" "${OUTPUT}" "le fichier fautif est cité"

# --- la locale de l'appelant ne décide pas du diagnostic -----------------
# sha256sum traduit ses lignes d'échec (« motd : ÉCHEC » en français) : sans
# LC_ALL=C, l'assistant perd le nom du fichier et ne rend que son code. Le
# serveur peut tourner dans n'importe quelle locale, donc on l'éprouve sous une
# locale française quand la machine en a une — sinon le banc resterait aveugle.
if locale -a 2>/dev/null | grep -qix 'fr_FR.utf8'; then
	run_capture env LANG=fr_FR.UTF-8 LC_ALL=fr_FR.UTF-8 BSNG_VERIFY_ROOT="${ROOT}" \
		bash "${HELPER}" check "${CIBLE}"
	assert_contains "FAILED" "${OUTPUT}" "échec nommé sous locale française"
	assert_contains "motd" "${OUTPUT}" "fichier fautif cité sous locale française"
fi

# --- check : fichier disparu --------------------------------------------
rm -f -- "${CIBLE}/meta/run-info.txt"
run_capture helper check "${CIBLE}"
assert_eq "1" "${RC}" "fichier absent => 1 : ${OUTPUT}"

# --- --sample : échantillon borné ---------------------------------------
SEQ="${ROOT}/hote/snapshots/2026-01-02T00-00-00+0000"
mkdir -p -- "${SEQ}/system"
for i in $(seq 1 40); do printf '%s\n' "${i}" >"${SEQ}/system/f${i}.txt"; done
run_capture helper record "${SEQ}" --sample 7
assert_eq "0" "${RC}" "record --sample : ${OUTPUT}"
assert_contains "CHECKED=7" "${OUTPUT}" "sept fichiers seulement"

# --- --budget : le coût est borné par les OCTETS, pas par le nombre ---------
GROS="${ROOT}/hote/snapshots/2026-01-04T00-00-00+0000"
mkdir -p -- "${GROS}/system"
for i in $(seq 1 12); do dd if=/dev/zero of="${GROS}/system/g${i}" bs=1M count=1 status=none; done
run_capture helper record "${GROS}" --budget 5000000
assert_eq "0" "${RC}" "record --budget : ${OUTPUT}"
assert_contains "CHECKED=4" "${OUTPUT}" "budget 5 Mo = quatre fichiers de 1 Mo"

# --- refus ---------------------------------------------------------------
run_capture helper check "${TS}"
assert_eq "4" "${RC}" "hors de la racine => 4 : ${OUTPUT}"
run_capture helper check "${ROOT}/hote/absent"
assert_eq "4" "${RC}" "dossier absent => 4 : ${OUTPUT}"
run_capture helper branche "${CIBLE}"
assert_eq "2" "${RC}" "sous-commande inconnue => 2 : ${OUTPUT}"
run_capture helper record
assert_eq "2" "${RC}" "sans argument => 2 : ${OUTPUT}"

# --- dossier sans empreintes --------------------------------------------
SANS="${ROOT}/hote/snapshots/2026-01-03T00-00-00+0000"
mkdir -p -- "${SANS}/system"
run_capture helper check "${SANS}"
assert_eq "4" "${RC}" "sans empreintes => 4 : ${OUTPUT}"
assert_contains "no checksums" "${OUTPUT}" "la cause est nommée"

printf 'bsng-verify : ok\n'
