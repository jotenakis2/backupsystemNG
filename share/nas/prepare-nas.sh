#!/usr/bin/env bash
# Préparation du NAS pour le transport « ssh » de backupsystemNG.
#
#   - installe rsync s'il manque (Debian : /usr/bin/rsync)
#   - autorise UN SEUL binaire en root, sans mot de passe : rsync
#     (pas de shell root, pas de connexion root : l'utilisateur SSH reste le tien)
#
# Sans --apply, rien n'est modifié : le script décrit ce qu'il ferait.
#
#   sudo bash prepare-nas.sh --root /srv/backups --user alice            # simulation
#   sudo bash prepare-nas.sh --root /srv/backups --user alice --apply    # pour de vrai
#
# En pratique on ne le lance pas à la main : `backupsystem server-setup --apply`
# l'envoie sur le serveur avec la racine de SSH_PATH et le compte de SSH_HOST.
set -euo pipefail

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
die() {
	printf '\nSTOP: %s\n' "$*" >&2
	exit 1
}
run() {
	if ((APPLY)); then
		"$@"
	else
		printf '  [dry run] %s\n' "$*"
	fi
}

APPLY=0
# Racine autorisée et compte ssh : DONNÉS, jamais devinés. Un défaut codé en
# dur (« /srv/backups », « alice ») ne vaut que pour une
# installation, et confinerait les autres à un chemin qui n'est pas le leur.
RM_ROOT=${BSNG_RM_ROOT:-}
SSH_USER=${BSNG_SSH_USER:-}
while (($# > 0)); do
	case $1 in
	--apply) APPLY=1 ;;
	--root)
		shift
		[[ -n ${1:-} && ${1} != -* ]] || die "--root needs a value (the repository root on this server)"
		RM_ROOT=$1
		;;
	--root=*) RM_ROOT=${1#*=} ;;
	--user)
		shift
		[[ -n ${1:-} && ${1} != -* ]] || die "--user needs a value (the ssh account the client uses)"
		SSH_USER=$1
		;;
	--user=*) SSH_USER=${1#*=} ;;
	-h | --help)
		printf 'usage: %s [--apply] --root /repo/root [--user NAME]\n' "$0"
		printf '\n  --root  repository root ON THIS SERVER: the confinement for\n'
		printf '          bsng-lock, bsng-verify and bsng-rmtree (required)\n'
		printf '  --user  ssh account used by the client (default: SUDO_USER)\n'
		exit 0
		;;
	*) die "unknown argument: $1 (see --help)" ;;
	esac
	shift
done

USER_NAME=${SSH_USER:-${SUDO_USER:-}}
SUDO_FILE=/etc/sudoers.d/rsync-backup
RSYNC=/usr/bin/rsync
HELPER=/usr/local/sbin/bsng-rmtree
LOCK_HELPER=/usr/local/sbin/bsng-lock
VERIFY_HELPER=/usr/local/sbin/bsng-verify

# Les ARGUMENTS d'abord, le privilège ensuite : un chemin relatif ou un drapeau
# sans valeur est une faute de saisie, pas un problème de droits — et la dire
# avant « run this as root » rend le refus lisible (et testable sans root).
[[ -n ${RM_ROOT} ]] || die "--root is required: the repository root on THIS server (e.g. --root /srv/backups). It is what confines bsng-lock, bsng-verify and bsng-rmtree."
case ${RM_ROOT} in
/*) ;;
*) die "--root must be an absolute path: ${RM_ROOT}" ;;
esac
[[ ${RM_ROOT%/} != "" ]] || die "--root cannot be / : it would remove the confinement of the three helpers."
[[ -n ${USER_NAME} ]] || die "--user is required (the ssh account the client uses), or run with sudo from that account."

uid=$(id -u)
[[ ${uid} -eq 0 ]] || die "run this as root: sudo bash $0"

say "0. checks"
host=$(hostname)
info "host           : ${host}"
info "user           : ${USER_NAME} (the one who connects over ssh)"
# Le script vise n'importe quel serveur Linux raisonnable : Debian/Ubuntu (apt),
# Fedora/RHEL (dnf/yum), Arch (pacman). Il ne connaissait qu'apt-get, donc il
# refusait un NAS Fedora avant même de regarder s'il avait rsync.
pkg_install() {
	# pkg_install <paquet...> : installe si le gestionnaire est connu
	if command -v apt-get >/dev/null; then
		run apt-get update -qq
		run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
	elif command -v dnf >/dev/null; then
		run dnf install -y "$@"
	elif command -v zypper >/dev/null; then
		run zypper --non-interactive install --no-recommends "$@"
	elif command -v yum >/dev/null; then
		run yum install -y "$@"
	elif command -v pacman >/dev/null; then
		run pacman -S --noconfirm "$@"
	else
		die "no known package manager (apt-get, dnf, zypper, yum, pacman): install rsync by hand"
	fi
}
# « . /etc/os-release » dans une substitution masquait son code de retour
os_release=$(uname -s)
if . /etc/os-release; then
	os_release=${PRETTY_NAME}
fi
info "distribution   : ${os_release}"
if [[ ${USER_NAME} == root ]]; then
	die "lancez ce script avec sudo depuis votre compte, pas depuis une session root"
fi
id "${USER_NAME}" >/dev/null 2>&1 || die "utilisateur inconnu : ${USER_NAME}"

# Ce script s'exécute SUR le serveur qui reçoit les sauvegardes. Lancé sur le
# poste client, il installe des assistants au mauvais endroit et autorise un
# sudoers qui ne sert à rien — le tout sans le dire.
if [[ ! -d ${RM_ROOT} ]]; then
	die "${RM_ROOT} not found: this script runs ON the backup server, not on the backed-up machine. Copy it there (scp) and run it from your own account, with sudo."
fi

say "1. rsync"
if command -v rsync >/dev/null; then
	RSYNC=$(command -v rsync)
	# PAS de « rsync --version | head -1 » : head ferme le tuyau, rsync meurt du
	# SIGPIPE, pipefail rend 141 et set -e arrête tout — sans un mot, juste après
	# le titre de section. Même piège que « … | grep -q », deux lignes plus bas.
	rsync_ver=$(rsync --version)
	rsync_ver=${rsync_ver%%$'\n'*}
	info "already installed: ${rsync_ver}"
else
	info "missing: installing it through the distribution package manager"
	pkg_install rsync
	((APPLY)) || info "after installation, rsync will be at ${RSYNC}"
fi
if ((APPLY)) && [[ -x ${RSYNC} ]]; then
	# Pas de « … | grep -q » : grep ferme le tuyau dès la première correspondance,
	# rsync meurt du SIGPIPE et pipefail rend le test faux à tort.
	caps=$(rsync --version)
	case ${caps} in
	*xattrs*) info "capabilities   : xattrs and ACL compiled in" ;;
	*) info "warning: this rsync does not handle xattrs (-X has no effect)" ;;
	esac
	info "path           : ${RSYNC}"
fi

# Installe ou met à jour un assistant. La PRÉSENCE ne dit rien de la version :
# un fichier installé il y a deux mois existe, répond, et restait en place parce
# que le test ne regardait que son existence. On compare donc le contenu, et le
# message dit lequel des deux cas on est.
install_helper() { # $1=cible $2=nom du fichier livré, puis les emplacements à essayer
	local target=$1 name=$2
	shift 2
	local src="" c
	for c in "$@"; do
		if [[ -r ${c} ]]; then
			src=${c}
			break
		fi
	done
	[[ -n ${src} ]] || die "${name} not found (looked in: $*)"
	if [[ -x ${target} ]]; then
		if cmp -s -- "${src}" "${target}"; then
			info "up to date, unchanged: ${target}"
			return 0
		fi
		info "updated: ${target} (the delivered file differs from the installed one)"
	else
		info "installing ${target} from ${src}"
	fi
	run install -m 0700 -o root -g root "${src}" "${target}"
}

say "2. removal helper (bsng-rmtree)"
install_helper "${HELPER}" bsng-rmtree.sh \
	"${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas/bsng-rmtree.sh" \
	"$(dirname -- "$0")/bsng-rmtree.sh" \
	"${HOME_DIR:-/home/${USER_NAME}}/bsng-rmtree.sh"
# La racine autorisée accompagne l'assistant, qu'il vienne d'être installé ou
# non : sans ce fichier, l'assistant refuse tout chemin (et le dit).
# Un seul niveau de shell : %q, et PAS d'apostrophes autour de ${RM_ROOT} —
# les deux ensemble se referment sur une apostrophe du chemin (/srv/O'Brien),
# et une valeur forgée exécuterait une substitution de commande en root.
printf -v rm_q '%q' "${RM_ROOT}"
run sh -c "printf '%s\\n' ${rm_q} > /etc/bsng-rmtree.root"
run chmod 0644 /etc/bsng-rmtree.root

say "2a. lock helper (bsng-lock)"
install_helper "${LOCK_HELPER}" bsng-lock.sh \
	"${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas/bsng-lock.sh" \
	"$(dirname -- "$0")/bsng-lock.sh"

say "2b. checksum helper (bsng-verify)"
install_helper "${VERIFY_HELPER}" bsng-verify.sh \
	"${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas/bsng-verify.sh" \
	"$(dirname -- "$0")/bsng-verify.sh"

say "2c. log group (LOG_GROUP)"
# Le groupe rend les journaux lisibles sans root, et c'est le rsync du SERVEUR
# qui le pose sur les fichiers du dépôt. Il doit donc exister ICI : un nom
# inconnu échoue en silence côté réception (« Unknown --groupmap name on
# receiver », code 0), et l'accès promis n'arriverait jamais. Le nom vient de la
# configuration du poste (BSNG_LOG_GROUP) ; il est revalidé, il finit dans une
# commande root.
LOG_GROUP=${BSNG_LOG_GROUP:-}
if [[ -n ${LOG_GROUP} ]]; then
	if ! [[ ${LOG_GROUP} =~ ^[a-z_][a-z0-9_-]{0,30}$ ]]; then
		die "group name rejected: ${LOG_GROUP}"
	fi
	if getent group "${LOG_GROUP}" >/dev/null 2>&1; then
		# gid lu à part : dans un argument, la substitution masquerait le code
		# de retour du tuyau (SC2312, et le gate est sans tolérance ici).
		gid=$(getent group "${LOG_GROUP}" | cut -d: -f3)
		info "already present: ${LOG_GROUP} (gid ${gid})"
	else
		run groupadd "${LOG_GROUP}"
		((APPLY)) || info "after creation: the gid is assigned by the server"
	fi
	# Pas de « id -nG … | grep -q » : grep ferme le tuyau, tr meurt du SIGPIPE,
	# pipefail rend le test faux et l'avertissement apparaîtrait à tort.
	if [[ ${APPLY} == 1 ]]; then
		case " $(id -nG "${USER_NAME}") " in
		*" ${LOG_GROUP} "*) ;;
		*)
			info "warning: ${USER_NAME} is not a member of ${LOG_GROUP}"
			info "  to read the logs without root: sudo usermod -aG ${LOG_GROUP} ${USER_NAME} (then log in again)"
			;;
		esac
	fi
else
	info "LOG_GROUP empty: logs stay root:root 600"
fi

say "3. sudo rule (four binaries, no password)"
# Idempotent ET cumulatif : si le fichier existe déjà avec la seule règle rsync
# (première version du script), la seconde doit être AJOUTÉE, pas ignorée.
want_rsync="${USER_NAME} ALL=(root) NOPASSWD: ${RSYNC}"
want_helper="${USER_NAME} ALL=(root) NOPASSWD: ${HELPER}"
want_lock="${USER_NAME} ALL=(root) NOPASSWD: ${LOCK_HELPER}"
want_verify="${USER_NAME} ALL=(root) NOPASSWD: ${VERIFY_HELPER}"
have_rsync=0
have_helper=0
have_lock=0
have_verify=0
if [[ -f ${SUDO_FILE} ]]; then
	grep -qxF "${want_rsync}" "${SUDO_FILE}" && have_rsync=1
	grep -qxF "${want_helper}" "${SUDO_FILE}" && have_helper=1
	grep -qxF "${want_lock}" "${SUDO_FILE}" && have_lock=1
	grep -qxF "${want_verify}" "${SUDO_FILE}" && have_verify=1
fi
if ((have_rsync && have_helper && have_lock && have_verify)); then
	info "already in place: ${SUDO_FILE}"
else
	((have_rsync)) || info "to add: ${want_rsync}"
	((have_helper)) || info "to add: ${want_helper}"
	((have_lock)) || info "to add: ${want_lock}"
	((have_verify)) || info "to add: ${want_verify}"
	if ((APPLY)); then
		# On ne touche pas au fichier en place avant de l'avoir validé : un
		# sudoers.d invalide peut rendre sudo inutilisable sur le serveur.
		draft=$(mktemp) || die "fichier temporaire impossible"
		if [[ -f ${SUDO_FILE} ]]; then
			cat -- "${SUDO_FILE}" >"${draft}" || die "lecture impossible : ${SUDO_FILE}"
		fi
		{
			((have_rsync)) || printf '%s\n' "${want_rsync}"
			((have_helper)) || printf '%s\n' "${want_helper}"
			((have_lock)) || printf '%s\n' "${want_lock}"
			((have_verify)) || printf '%s\n' "${want_verify}"
		} >>"${draft}"
		if ! visudo -c -f "${draft}" >/dev/null; then
			rm -f -- "${draft}"
			die "invalid sudo rule: nothing was written to ${SUDO_FILE}"
		fi
		install -m 0440 -o root -g root -- "${draft}" "${SUDO_FILE}"
		rm -f -- "${draft}"
		info "rule installed and validated: ${SUDO_FILE}"
	fi
fi

say "4. verification"
if ((APPLY)); then
	if su - "${USER_NAME}" -c "sudo -n ${RSYNC} --version" >/dev/null 2>&1; then
		info "ok : ${USER_NAME} lance ${RSYNC} en root sans mot de passe"
	else
		die "the rule does not take effect — check ${SUDO_FILE} and /etc/sudoers"
	fi
	# Constater la création, pas la supposer : c'est la seule chose que le poste
	# ne peut pas vérifier seul, et un groupe manquant n'émet aucun message.
	if [[ -n ${LOG_GROUP} ]]; then
		getent group "${LOG_GROUP}" >/dev/null 2>&1 ||
			die "group ${LOG_GROUP} missing after creation — the server rsync would keep the original group"
		info "ok: group ${LOG_GROUP} present on the server"
	fi
else
	info "[dry run] sudo -n rsync --version, tested from ${USER_NAME}"
fi

say "5. on the laptop, in /etc/backupsystemNG/backupsystemNG.conf"
info "DEST_TRANSPORT=\"ssh\""
# `hostname -I` n'existe pas partout (ce inetutils 2.8 d'Arch refuse l'option et
# rend 64) : sous `set -e`, ce code TERMINAIT le script — après les sections
# utiles, donc sans que personne ne le remarque, et avec un statut d'échec pour
# une installation pourtant faite. Deux sources, puis la ligne se tait plutôt
# que d'écrire une adresse vide.
nas_ip=$(hostname -I 2>/dev/null | awk '{print $1}') || nas_ip=""
if [[ -z ${nas_ip} ]]; then
	nas_ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{print $7; exit}') || nas_ip=""
fi
if [[ -n ${nas_ip} ]]; then
	info "SSH_HOST=\"${USER_NAME}@${nas_ip}\""
else
	info "SSH_HOST=\"${USER_NAME}@<this server's address>\" (not detected here)"
fi
info "SSH_RSYNC_PATH=\"sudo ${RSYNC}\""

say "6. for the backup itself"
info "the destination root must be writable by root over ssh:"
info "  ${RSYNC} must be able to create directories and apply chown — the case as root"
info "remember --numeric-ids (already set by the tool) so that uid/gid survive"

if [[ ${APPLY} == 1 ]]; then
	ended="applied"
else
	ended="dry run only, re-run with --apply"
fi
printf '\ndone: %s\n' "${ended}"
