#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : la livraison des journaux ne laisse pas passer la bannière ssh.
#
# Constaté : en transport ssh, le motd du serveur (PAM) est écrit sur la sortie
# d'erreur de chaque connexion. Les transferts le déversaient dans le journal
# rsync, et la livraison des journaux — six rsync à la fin du run — le faisait
# apparaître six fois sur la console, après le récapitulatif.
#
# Ici, un faux ssh écrit une bannière sur stderr puis exécute la commande
# localement (le rsync « distant » est donc le vrai rsync) ; _deliver_file doit
# livrer sans rien afficher.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

mkdir -p -- "${TS}/bin" "${TS}/src"
printf 'hello\n' >"${TS}/src/f"

# POSIX strict, pas bash : sur Debian/Ubuntu /bin/sh est dash, où « (($#)) »
# et « [[ ]] » échouent SANS arrêter le script. Le faux ssh ne consommait alors
# aucun argument, transmettait ses propres options à rsync, et rsync répondait
# « protocol version mismatch -- is your shell clean? ». Invisible sur Arch, où
# /bin/sh est bash : ce genre de bug ne se voit qu'en CI.
cat >"${TS}/bin/ssh" <<'FAKE'
#!/bin/sh
printf '######## MOTD du serveur ########\n' >&2
while [ $# -gt 0 ]; do
	case $1 in
	-o | -i) shift 2 ;;
	-*) shift ;;
	*) shift; break ;;
	esac
done
case ${1:-} in --) shift ;; esac
cmd="$*"
cmd=${cmd#sudo }
exec sh -c "$cmd"
FAKE
chmod +x -- "${TS}/bin/ssh"

set +e
out=$(PATH="${TS}/bin:${PATH}" bash -c '
	source "$1/util.sh"
	source "$1/ui.sh"
	source "$1/core.sh"
	source "$1/dest.sh"
	declare -A CFG=()
	CFG[DEST_TRANSPORT]=ssh
	CFG[SSH_HOST]=fauxhote
	CFG[SSH_PATH]=$2
	CFG[SSH_OPTS]=""
	CFG[LOG_GROUP]=""
	DEST_RAW=$2
	_deliver_file "$2/src/f" "$2/dst"
' _ "${BSNG_ROOT}/lib" "${TS}" 2>&1)
rc=$?
set -e

assert_eq "0" "${rc}" "livraison en ssh : ${out}"
assert_exists "${TS}/dst"
if [[ ${out} == *MOTD* ]]; then
	fail "la bannière ssh est passée sur la console : ${out}"
fi
if [[ -n ${out} ]]; then
	fail "la livraison réussie doit être muette : ${out}"
fi

# --- un échec réel, lui, doit rester lisible (et pas noyé par la bannière) -
rm -f -- "${TS}/dst"
set +e
out=$(PATH="${TS}/bin:${PATH}" bash -c '
	source "$1/util.sh"
	source "$1/ui.sh"
	source "$1/core.sh"
	source "$1/dest.sh"
	declare -A CFG=()
	CFG[DEST_TRANSPORT]=ssh
	CFG[SSH_HOST]=fauxhote
	CFG[SSH_PATH]=$2
	CFG[SSH_OPTS]=""
	CFG[LOG_GROUP]=""
	DEST_RAW=$2
	_deliver_file "$2/src/f" "$2/absent/dst"
' _ "${BSNG_ROOT}/lib" "${TS}" 2>&1)
rc=$?
set -e

[[ ${rc} != 0 ]] || fail "une livraison impossible doit échouer"
assert_contains "No such file or directory" "${out}" "la cause de l'échec est affichée"
if [[ ${out} == *MOTD* ]]; then
	fail "la bannière ssh est passée malgré l'échec : ${out}"
fi

# --- le dépôt du staging meta/ (repo_put_tree) traverse le même canal -------
# Constaté sur une vraie sauvegarde : la bannière du serveur apparaissait en
# plein milieu du run, juste après « meta/system » — c'est-à-dire au dépôt du
# répertoire de métadonnées. Ce rsync-là n'avait aucune retenue de sortie
# d'erreur, contrairement à repo_put.
mkdir -p -- "${TS}/meta/shell" "${TS}/meta/packages"
printf 'x\n' >"${TS}/meta/shell/root.env"
set +e
out=$(PATH="${TS}/bin:${PATH}" bash -c '
	source "$1/util.sh"
	source "$1/ui.sh"
	source "$1/core.sh"
	source "$1/dest.sh"
	source "$1/repo.sh"
	declare -A CFG=()
	CFG[DEST_TRANSPORT]=ssh
	CFG[SSH_HOST]=fauxhote
	CFG[SSH_PATH]=$2
	CFG[SSH_OPTS]=""
	CFG[LOG_GROUP]=""
	DEST_RAW=$2
	DEST_REPO=$2
	DEST_META=$2/.backupsystem
	repo_put_tree "$2/meta" "snapshots/system/demo/meta"
' _ "${BSNG_ROOT}/lib" "${TS}" 2>&1)
rc=$?
set -e

assert_eq "0" "${rc}" "dépôt du staging en ssh : ${out}"
assert_exists "${TS}/snapshots/system/demo/meta/shell/root.env"
if [[ ${out} == *MOTD* ]]; then
	fail "la bannière ssh est passée au dépôt du staging : ${out}"
fi
if [[ -n ${out} ]]; then
	fail "le dépôt du staging doit être muet : ${out}"
fi
printf 'dépôt du staging sans bannière : ok\n'

printf 'livraison sans bannière : ok\n'
