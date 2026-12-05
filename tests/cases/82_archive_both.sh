#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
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

# --- les sockets : copiés dans le snapshot, absents de l'archive, comptés ----
# rsync -a inclut --specials : le nœud socket est recréé dans le snapshot (un
# fichier inerte). tar, lui, ne sait pas le stocker — il le saute et le dit une
# fois par socket. Le relevé d'une ligne remplace cette boue à l'écran.
if command -v python3 >/dev/null 2>&1; then
	python3 -c '
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(sys.argv[1] + "/svc.sock")
s.listen(1)
' "${HOME_SRC}/alice"
	run_capture bsng backup --only data
	assert_eq 0 "${RC}" "sauvegarde avec un socket : ${OUTPUT}"
	id=$(latest_id data)
	snap_sock=$(find "${REPO}/snapshots/data/${id}" -name svc.sock -type s 2>/dev/null | head -1)
	[[ -n ${snap_sock} ]] || fail "le socket n'est pas dans le snapshot (rsync -a copie les specials)"
	mkdir -p -- "${TS}/out2"
	run_capture bsng archive --snapshot "${id}" --part data --output "${TS}/out2"
	assert_eq 0 "${RC}" "archive avec un socket : ${OUTPUT}"
	assert_contains "sockets skipped (data)" "${OUTPUT}" "l'archive dit qu'elle saute des sockets"
	assert_contains "1 socket" "${OUTPUT}" "le compte est donné"
	arch=${TS}/out2/${HOST_SAFE}-data-${id}.tar.zst
	assert_exists "${arch}"
	zstd -dc -- "${arch}" | tar -tf - >"${TS}/liste.txt" 2>/dev/null || true
	nsock=$(grep -c 'svc\.sock' "${TS}/liste.txt" || true)
	assert_eq 0 "${nsock}" "l'archive ne contient pas le socket"
fi

# --- un répertoire de sortie non inscriptible est refusé AVANT tout --------
# Mesuré : /mnt/archives (root:root) laissait partir le run, qui n'arrivait pas
# à ouvrir son journal puis annonçait « cannot fetch snapshot » — un message qui
# accusait le rapatriement alors que le dossier refusait l'écriture.
mkdir -p -- "${TS}/verrouille"
chmod 500 -- "${TS}/verrouille"
run_capture bsng archive --part system --output "${TS}/verrouille"
chmod 700 -- "${TS}/verrouille"
assert_eq 4 "${RC}" "répertoire non inscriptible : refus de préflight (${RC})"
assert_contains "output directory not writable" "${OUTPUT}" "le refus nomme le problème"
assert_contains "${TS}/verrouille" "${OUTPUT}" "…et le répertoire"
case ${OUTPUT} in
*"cannot fetch snapshot"*) fail "l'échec est encore attribué au rapatriement : ${OUTPUT}" ;;
*) ok "l'échec n'est plus attribué au rapatriement" ;;
esac

printf 'archive des deux arbres : ok\n'
