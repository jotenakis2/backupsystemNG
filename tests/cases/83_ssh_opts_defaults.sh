#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# SSH_OPTS="-i clé" doit suffire.
#
# La ligne qui marche réellement fait quatre options :
#   SSH_OPTS="-i /home/x/.ssh/id_ed25519_backup -o IdentitiesOnly=yes
#             -o UserKnownHostsFile=/home/x/.ssh/known_hosts
#             -o StrictHostKeyChecking=yes"
# Trois d'entre elles ne dépendent pas du serveur : le code les ajoute, et
# n'écrase jamais celles que l'utilisateur a écrites.

ok() { printf 'ok: %s\n' "$*"; }

# La sonde charge la bibliothèque dans un shell neuf : `dest_ssh_cmd` lit la
# configuration telle qu'elle est chargée, sans passer par un run complet.
probe() { # $1=SSH_OPTS
	BSNG_ROOT="${BSNG_ROOT}" BSNG_TESTING=1 bash -c '
		source "${BSNG_ROOT}/lib/util.sh"
		source "${BSNG_ROOT}/lib/ui.sh"
		source "${BSNG_ROOT}/lib/core.sh"
		source "${BSNG_ROOT}/lib/dest.sh"
		declare -A CFG=([DEST_TRANSPORT]=ssh [SSH_HOST]=hote.test)
		CFG[SSH_OPTS]=$1
		dest_ssh_cmd
	' _ "$1"
}

# --- 1. le cas courant : la clé seule --------------------------------------
out=$(probe "-i /home/mbanjieu/.ssh/id_ed25519_backup")
assert_contains "IdentitiesOnly=yes" "${out}" "IdentitiesOnly ajouté"
assert_contains "StrictHostKeyChecking=yes" "${out}" "StrictHostKeyChecking ajouté"
assert_contains "UserKnownHostsFile=/home/mbanjieu/.ssh/known_hosts" "${out}" \
	"known_hosts déduit du dossier de la clé"
assert_contains "-i /home/mbanjieu/.ssh/id_ed25519_backup" "${out}" "la clé demandée est transmise"

# --- 2. ce que l'utilisateur écrit n'est jamais écrasé ---------------------
out=$(probe "-i /cle -o UserKnownHostsFile=/autre/kh -o IdentitiesOnly=no")
assert_contains "UserKnownHostsFile=/autre/kh" "${out}" "known_hosts explicite conservé"
assert_contains "IdentitiesOnly=no" "${out}" "IdentitiesOnly explicite conservé"
assert_eq "1" "$(printf '%s\n' "${out}" | grep -o 'UserKnownHostsFile=' | wc -l)" \
	"un seul UserKnownHostsFile (pas de doublon)"
assert_eq "1" "$(printf '%s\n' "${out}" | grep -o 'IdentitiesOnly=' | wc -l)" \
	"un seul IdentitiesOnly (pas de doublon)"

# --- 3. sans identité nommée, pas de known_hosts inventé -------------------
out=$(probe "")
assert_contains "IdentitiesOnly=yes" "${out}" "les garde-fous restent posés"
if [[ ${out} == *UserKnownHostsFile* ]]; then
	fail "un known_hosts a été inventé sans clé nommée : ${out}"
fi
ok "aucun known_hosts sans « -i »"

printf 'SSH_OPTS par défaut : ok\n'
