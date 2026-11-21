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
	CFG[SSH_PATH]=""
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
	CFG[SSH_PATH]=""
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

printf 'livraison sans bannière : ok\n'
