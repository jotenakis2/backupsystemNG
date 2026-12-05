#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 138 — l'échec du verrou distant nomme la raison donnée par le serveur.
#
# Vécu : une unité systemd lançait `prune --quiet`, et le journal ne gardait que
# « ERROR remote lock failed (code 1) ». Sous --quiet la ligne [ERROR] de
# l'assistant n'est jamais affichée, et un run arrêté au préflight n'a pas encore
# ouvert de journal : la raison n'existait nulle part. Le client la reprend
# maintenant dans son message fatal — c'est la seule trace possible, et c'est
# elle qui distingue un verrou tenu d'un chemin abîmé.
set -uo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
sandbox_init

fake=${TS}/bin
mkdir -p -- "${fake}"
export PATH="${fake}:${PATH}"

# On appelle la prise de verrou seule : un run complet demanderait un faux
# serveur pour tout le préflight (identité, rsync, empreinte du FS), et ce cas
# ne parle que de la façon dont l'échec est rapporté.
remote_lock() {
	run_capture env DEST="${DEST}" bash -c '
		set -uo pipefail
		# shellcheck source=../../lib/util.sh
		source "${BSNG_ROOT}/lib/util.sh"
		# shellcheck source=../../lib/core.sh
		source "${BSNG_ROOT}/lib/core.sh"
		# shellcheck source=../../lib/ui.sh
		source "${BSNG_ROOT}/lib/ui.sh"
		# shellcheck source=../../lib/config.sh
		source "${BSNG_ROOT}/lib/config.sh"
		# shellcheck source=../../lib/snapshot.sh
		source "${BSNG_ROOT}/lib/snapshot.sh"
		# shellcheck source=../../lib/dest.sh
		source "${BSNG_ROOT}/lib/dest.sh"
		# shellcheck source=../../lib/repo.sh
		source "${BSNG_ROOT}/lib/repo.sh"
		# shellcheck source=../../lib/tui-i18n.sh
		source "${BSNG_ROOT}/lib/tui-i18n.sh"
		CFG[SSH_HOST]=backup@nas.test
		CFG[DEST_TRANSPORT]=ssh
		CFG[SSH_PATH]=/data/backup/ordi
		DEST_RAW="${DEST}"
		DEST_META="${DEST}/.backupsystem"
		DEST_NO_LOCAL=1
		_dest_lock_remote
	'
}

# --- 1. le serveur refuse le verrou et le dit ------------------------------
# « [ERROR] libellé<TAB>valeur » est la forme des trois assistants ; elle est
# reprise telle quelle dans le message fatal.
cat >"${fake}/ssh" <<'FAKE'
#!/usr/bin/env bash
printf '[ERROR] cannot create the lock\t%s (mkdir: File exists)\n' "${FAKE_LOCK_PATH}" >&2
exit 1
FAKE
chmod +x -- "${fake}/ssh"
export FAKE_LOCK_PATH="/data/backup/ordi/.backupsystem/lock"

remote_lock
assert_eq "4" "${RC}" "l'échec du verrou distant sort en préflight (${RC}): ${OUTPUT}"
assert_contains "remote lock failed (code 1)" "${OUTPUT}" "l'échec du verrou est annoncé"
assert_contains "cannot create the lock" "${OUTPUT}" "la raison donnée par le serveur l'accompagne"

# --- 2. un serveur muet n'ajoute pas de séparateur vide --------------------
cat >"${fake}/ssh" <<'FAKE'
#!/usr/bin/env bash
exit 255
FAKE
chmod +x -- "${fake}/ssh"

remote_lock
assert_eq "4" "${RC}" "un ssh qui ne répond pas sort aussi en préflight (${RC}): ${OUTPUT}"
assert_contains "remote lock failed (code 255) on /data/backup/ordi/.backupsystem/lock" "${OUTPUT}" \
	"le code de ssh est rapporté, avec le chemin du serveur"
case ${OUTPUT} in
*"lock: "*) fail "aucune raison à ajouter quand le serveur n'en donne pas : ${OUTPUT}" ;;
*) : ;;
esac

exit 0
