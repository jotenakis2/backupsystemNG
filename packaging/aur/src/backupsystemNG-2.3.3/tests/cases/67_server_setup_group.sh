#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 67 — `server-setup` crée le groupe des journaux sur les DEUX machines.
#
# LOG_GROUP nomme un groupe qui n'existe pas encore sur une installation
# neuve. La configuration le refuse alors (3) — « unknown group » — et le rsync
# du serveur, lui, échouerait en silence sur un nom inconnu (« Unknown
# --groupmap name on receiver », code 0) : le groupe serait absent et personne
# ne le saurait. `server-setup` est donc le seul endroit d'où le créer, des deux
# côtés : localement par sudo, sur le serveur par prepare-nas.sh.
#
# Ce que ce cas prouve : les COMMANDES, pas les messages. Faux `sudo` qui
# journalise son argv, faux `ssh` qui journalise la ligne distante, faux
# `groupadd` qui enregistre le groupe pour que le `getent` suivant le voie.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

GNAME=bsnglogtest
if getent group "${GNAME}" >/dev/null 2>&1; then
	fail "le groupe ${GNAME} existe déjà sur cette machine : le cas ne prouverait rien"
fi

fake=${TS}/fakebin
mkdir -p -- "${fake}"

# État simulé, séparé par machine : c'est la seule façon de distinguer « absent
# sur le poste » de « absent sur le serveur » — le faux ssh ne passe pas par le
# même getent que le poste.
export LOCAL_GROUPS=${TS}/local-groups
export REMOTE_GROUPS=${TS}/remote-groups
export GROUPADD_LOG=${TS}/groupadd.log
export SUDO_LOG=${TS}/sudo.log
export SSH_LOG=${TS}/ssh.log
: >"${LOCAL_GROUPS}"
: >"${REMOTE_GROUPS}"
: >"${GROUPADD_LOG}"
: >"${SUDO_LOG}"
: >"${SSH_LOG}"

cat >"${fake}/getent" <<'FAKE'
#!/bin/sh
if [ "${1:-}" = group ] && [ -n "${2:-}" ]; then
	if grep -qxF -- "$2" "${LOCAL_GROUPS:-/dev/null}" 2>/dev/null; then
		printf '%s:x:4242:\n' "$2"
		exit 0
	fi
	exit 2
fi
exec /usr/bin/getent "$@"
FAKE

cat >"${fake}/groupadd" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"${GROUPADD_LOG:?}"
name=''
for a in "$@"; do
	case $a in
	-*) ;;
	*) name=$a ;;
	esac
done
[ -n "$name" ] && printf '%s\n' "$name" >>"${LOCAL_GROUPS:?}"
exit 0
FAKE

cat >"${fake}/sudo" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"${SUDO_LOG:?}"
exec "$@"
FAKE

# Faux serveur : journalise la ligne distante, puis répond aux sondes.
cat >"${fake}/ssh" <<'FAKE'
#!/bin/sh
args=''
seen_host=0
skip=0
for a in "$@"; do
	if [ "$seen_host" = 0 ]; then
		if [ "$skip" = 1 ]; then
			skip=0
			continue
		fi
		case $a in
		-o | -i | -p | -l)
			skip=1
			continue
			;;
		-*) continue ;;
		*)
			seen_host=1
			continue
			;;
		esac
	fi
	[ "$a" = "--" ] && continue
	args="$args $a"
done
cmd=$(printf '%s\n' "$args" | sed -e 's/^ *//')
printf '%s\n' "$cmd" >>"${SSH_LOG:?}"
case $cmd in
'sudo -n -l '*) exit 0 ;;
'getent group '*)
	g=${cmd#getent group }
	if grep -qxF -- "$g" "${REMOTE_GROUPS:-/dev/null}" 2>/dev/null; then
		printf '%s:x:4242:\n' "$g"
		exit 0
	fi
	exit 2
	;;
'cat > '*) cat >/dev/null ; exit 0 ;;
'sudo sh -c '*)
	# prepare-nas.sh, simulé : il crée le groupe que la ligne lui confie.
	# La commande distante arrive protégée par printf %q : les séparateurs sont
	# des « \ » + espace. On extrait donc la VALEUR, pas « valeur + espace ».
	g=$(printf '%s\n' "$cmd" | grep -o 'BSNG_LOG_GROUP=[a-z0-9_-]*' | head -1)
	g=${g#BSNG_LOG_GROUP=}
	[ -n "$g" ] && printf '%s\n' "$g" >>"${REMOTE_GROUPS:?}"
	exit 0
	;;
esac
exit 0
FAKE

chmod +x -- "${fake}/getent" "${fake}/groupadd" "${fake}/sudo" "${fake}/ssh"
export PATH="${fake}:${PATH}"

cfg=${TS}/ssh-group.conf
cat >"${cfg}" <<EOF
DESTINATION=""
DEST_TRANSPORT="ssh"
SSH_HOST="backup@nas.test"
SSH_PATH="/data/backup/ordi"
SSH_OPTS="-o ConnectTimeout=2"
MIN_FREE="1GiB"
LOG_GROUP="${GNAME}"
EOF

# --- le plan dit ce qu'il a à faire ------------------------------------------
run_capture "${BSNG_BIN}" --no-color --config "${cfg}" server-setup --dry-run
assert_eq 0 "${RC}" "server-setup --dry-run : ${OUTPUT}"
case ${OUTPUT} in
*"nothing to do"*) fail "un groupe manquant est annoncé « nothing to do » : ${OUTPUT}" ;;
*) ok "un groupe manquant n'est pas « rien à faire »" ;;
esac
assert_contains "create group ${GNAME} on this machine" "${OUTPUT}" "le plan nomme la création locale"
assert_contains "create group ${GNAME} on backup@nas.test" "${OUTPUT}" "le plan nomme la création côté serveur"
# La racine autorisée des aides vient de SSH_PATH, jamais d'un défaut : c'est la
# ligne que prepare-nas.sh reçoit, et elle seul décide du confinement.
assert_contains "BSNG_RM_ROOT=/data/backup/ordi" "${OUTPUT}" \
	"le plan transmet la racine configurée (SSH_PATH) à prepare-nas.sh"
assert_contains "BSNG_SSH_USER=backup" "${OUTPUT}" \
	"le plan transmet aussi le compte ssh de SSH_HOST"
# Le groupe ne doit pas être créé par une simulation.
assert_eq "" "$(cat -- "${GROUPADD_LOG}")" "la simulation n'exécute aucun groupadd"

# --- --apply : création locale, puis installation sur le serveur -------------
# --apply exige un terminal (mot de passe sudo du serveur) : pseudo-TTY.
set +e
OUTPUT=$(TERM=xterm-256color script -qec \
	"$(printf '%q ' "${BSNG_BIN}" --no-color --config "${cfg}" server-setup --apply --yes)" \
	/dev/null 2>&1)
RC=$?
set -e
assert_eq 0 "${RC}" "--apply : ${OUTPUT}"

# La commande, pas le message : le groupe part par sudo sur le poste…
assert_contains "groupadd ${GNAME}" "$(cat -- "${SUDO_LOG}")" "le groupe est créé sur le poste par sudo"
# … et le nom voyage jusqu'à l'installation serveur, qui seule peut le créer là-bas.
assert_contains "BSNG_LOG_GROUP=${GNAME}" "$(cat -- "${SSH_LOG}")" "le nom du groupe est transmis au serveur"
# Une seule session root : « sudo <cmd1> && <cmd2> » n'aurait donné root qu'à la
# première commande, et prepare-nas.sh refuse de tourner hors de root.
assert_contains "sudo sh -c " "$(cat -- "${SSH_LOG}")" "l'installation serveur tient dans un seul shell root"
if getent group "${GNAME}" >/dev/null 2>&1; then
	ok "groupe ${GNAME} présent sur le poste après --apply"
else
	fail "groupe ${GNAME} toujours absent sur le poste après --apply"
fi

# --- prepare-nas.sh : la moitié serveur, sans faux serveur -------------------
# Lancé en simulation (APPLY=0) avec un faux « id » qui se déclare root : la
# ligne de création est alors affichée sans rien exécuter. C'est ce que le poste
# déclencherait réellement à distance, la même ligne.
: >"${LOCAL_GROUPS}"
: >"${GROUPADD_LOG}"
rm_root=${TS}/server-root
mkdir -p -- "${rm_root}"

cat >"${fake}/id" <<'FAKE'
#!/bin/sh
if [ "${1:-}" = -u ]; then
	printf '0\n'
	exit 0
fi
exec /usr/bin/id "$@"
FAKE
chmod +x -- "${fake}/id"

sim=$(env SUDO_USER="$(id -un)" BSNG_LOG_GROUP="${GNAME}" BSNG_RM_ROOT="${rm_root}" \
	bash "${BSNG_ROOT}/share/nas/prepare-nas.sh" 2>&1) || true
assert_contains "groupadd ${GNAME}" "${sim}" "prepare-nas.sh planifie la création du groupe sur le serveur"

# L'aller ET le retour : sans LOG_GROUP, aucun groupe n'est touché — et le
# script doit RÉUSSIR. Son statut était jeté par le `case` sur sa sortie : une
# mort sur un chemin vide aurait donné un texte sans « groupadd », donc un ok.
vide_rc=0
vide=$(env SUDO_USER="$(id -un)" BSNG_LOG_GROUP="" BSNG_RM_ROOT="${rm_root}" \
	bash "${BSNG_ROOT}/share/nas/prepare-nas.sh" 2>&1) || vide_rc=$?
assert_eq "0" "${vide_rc}" "sans LOG_GROUP, prepare-nas.sh réussit : ${vide}"
case ${vide} in
*groupadd*) fail "prepare-nas.sh touche à un groupe alors que LOG_GROUP est vide" ;;
*) ok "sans LOG_GROUP, prepare-nas.sh ne crée aucun groupe" ;;
esac

printf 'server-setup : groupe des journaux créé des deux côtés\n'
