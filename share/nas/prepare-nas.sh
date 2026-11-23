#!/usr/bin/env bash
# Préparation du NAS pour le transport « ssh » de backupsystemNG.
#
#   - installe rsync s'il manque (Debian : /usr/bin/rsync)
#   - autorise UN SEUL binaire en root, sans mot de passe : rsync
#     (pas de shell root, pas de connexion root : l'utilisateur SSH reste le tien)
#
# Sans --apply, rien n'est modifié : le script décrit ce qu'il ferait.
#
#   sudo bash prepare-nas.sh            # simulation
#   sudo bash prepare-nas.sh --apply    # pour de vrai
set -euo pipefail

APPLY=0
[[ ${1:-} == "--apply" ]] && APPLY=1

USER_NAME=${SUDO_USER:-olivier}
SUDO_FILE=/etc/sudoers.d/rsync-backup
RSYNC=/usr/bin/rsync
HELPER=/usr/local/sbin/bsng-rmtree
LOCK_HELPER=/usr/local/sbin/bsng-lock
VERIFY_HELPER=/usr/local/sbin/bsng-verify
RM_ROOT=${BSNG_RM_ROOT:-/media/diskusb/data/backup}

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }
die() {
	printf '\nARRÊT : %s\n' "$*" >&2
	exit 1
}
run() {
	if ((APPLY)); then
		"$@"
	else
		printf '  [simulation] %s\n' "$*"
	fi
}

uid=$(id -u)
[[ ${uid} -eq 0 ]] || die "à lancer en root : sudo bash $0"

say "0. contrôles"
host=$(hostname)
info "hôte           : ${host}"
info "utilisateur    : ${USER_NAME} (celui qui se connecte en ssh)"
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
		die "aucun gestionnaire de paquets connu (apt-get, dnf, zypper, yum, pacman) : installer rsync à la main"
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
	die "${RM_ROOT} introuvable : ce script s'exécute SUR le serveur des sauvegardes, pas sur la machine sauvegardée. Copiez-le là-bas (scp) et lancez-le depuis votre compte, avec sudo."
fi

say "1. rsync"
if command -v rsync >/dev/null; then
	RSYNC=$(command -v rsync)
	# PAS de « rsync --version | head -1 » : head ferme le tuyau, rsync meurt du
	# SIGPIPE, pipefail rend 141 et set -e arrête tout — sans un mot, juste après
	# le titre de section. Même piège que « … | grep -q », deux lignes plus bas.
	rsync_ver=$(rsync --version)
	rsync_ver=${rsync_ver%%$'\n'*}
	info "déjà installé : ${rsync_ver}"
else
	info "absent : installation par le gestionnaire de paquets de la distribution"
	pkg_install rsync
	((APPLY)) || info "après installation, rsync sera dans ${RSYNC}"
fi
if ((APPLY)) && [[ -x ${RSYNC} ]]; then
	# Pas de « … | grep -q » : grep ferme le tuyau dès la première correspondance,
	# rsync meurt du SIGPIPE et pipefail rend le test faux à tort.
	caps=$(rsync --version)
	case ${caps} in
	*xattrs*) info "capacités      : xattrs et ACL compilés" ;;
	*) info "attention : ce rsync ne gère pas les xattrs (-X sans effet)" ;;
	esac
	info "chemin         : ${RSYNC}"
fi

say "2. assistant de suppression (bsng-rmtree)"
if [[ -x ${HELPER} ]]; then
	info "déjà installé : ${HELPER}"
else
	# Le script est livré avec l'outil (share/backupsystemNG/nas/) : le chercher
	# là d'abord évite d'imposer « copiez-le dans votre HOME ».
	source_helper=""
	for candidate in \
		"${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas/bsng-rmtree.sh" \
		"$(dirname -- "$0")/bsng-rmtree.sh" \
		"${HOME_DIR:-/home/${USER_NAME}}/bsng-rmtree.sh"; do
		if [[ -r ${candidate} ]]; then
			source_helper=${candidate}
			break
		fi
	done
	[[ -n ${source_helper} ]] ||
		die "bsng-rmtree.sh introuvable (cherché dans ${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas, $(dirname -- "$0"), ${HOME_DIR:-/home/${USER_NAME}})"
	info "installation de ${HELPER} depuis ${source_helper} (racine autorisée : ${RM_ROOT})"
	# 0700 : c'est un outil root, exécuté par sudo. Aucune raison qu'un autre
	# compte puisse le lancer, même sans effet.
	run install -m 0700 -o root -g root "${source_helper}" "${HELPER}"
	run sh -c "printf '%s\\n' '${RM_ROOT}' > /etc/bsng-rmtree.root"
	run chmod 0644 /etc/bsng-rmtree.root
fi

say "2 bis. assistant de verrou (bsng-lock)"
if [[ -x ${LOCK_HELPER} ]]; then
	info "déjà installé : ${LOCK_HELPER}"
else
	source_lock=""
	for candidate in \
		"${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas/bsng-lock.sh" \
		"$(dirname -- "$0")/bsng-lock.sh"; do
		if [[ -r ${candidate} ]]; then
			source_lock=${candidate}
			break
		fi
	done
	[[ -n ${source_lock} ]] ||
		die "bsng-lock.sh introuvable (cherché dans ${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas et $(dirname -- "$0"))"
	info "installation de ${LOCK_HELPER} depuis ${source_lock}"
	run install -m 0700 -o root -g root "${source_lock}" "${LOCK_HELPER}"
fi

say "2 ter. assistant d'empreintes (bsng-verify)"
if [[ -x ${VERIFY_HELPER} ]]; then
	info "déjà installé : ${VERIFY_HELPER}"
else
	source_verify=""
	for candidate in \
		"${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas/bsng-verify.sh" \
		"$(dirname -- "$0")/bsng-verify.sh"; do
		if [[ -r ${candidate} ]]; then
			source_verify=${candidate}
			break
		fi
	done
	[[ -n ${source_verify} ]] ||
		die "bsng-verify.sh introuvable (cherché dans ${SHARE_DIR:-/usr/local/share/backupsystemNG}/nas et $(dirname -- "$0"))"
	info "installation de ${VERIFY_HELPER} depuis ${source_verify}"
	run install -m 0700 -o root -g root "${source_verify}" "${VERIFY_HELPER}"
fi

say "2 quater. groupe des journaux (LOG_GROUP)"
# Le groupe rend les journaux lisibles sans root, et c'est le rsync du SERVEUR
# qui le pose sur les fichiers du dépôt. Il doit donc exister ICI : un nom
# inconnu échoue en silence côté réception (« Unknown --groupmap name on
# receiver », code 0), et l'accès promis n'arriverait jamais. Le nom vient de la
# configuration du poste (BSNG_LOG_GROUP) ; il est revalidé, il finit dans une
# commande root.
LOG_GROUP=${BSNG_LOG_GROUP:-}
if [[ -n ${LOG_GROUP} ]]; then
	if ! [[ ${LOG_GROUP} =~ ^[a-z_][a-z0-9_-]{0,30}$ ]]; then
		die "nom de groupe refusé : ${LOG_GROUP}"
	fi
	if getent group "${LOG_GROUP}" >/dev/null 2>&1; then
		# gid lu à part : dans un argument, la substitution masquerait le code
		# de retour du tuyau (SC2312, et le gate est sans tolérance ici).
		gid=$(getent group "${LOG_GROUP}" | cut -d: -f3)
		info "déjà présent : ${LOG_GROUP} (gid ${gid})"
	else
		run groupadd "${LOG_GROUP}"
		((APPLY)) || info "après création : gid attribué par le serveur"
	fi
	# Pas de « id -nG … | grep -q » : grep ferme le tuyau, tr meurt du SIGPIPE,
	# pipefail rend le test faux et l'avertissement apparaîtrait à tort.
	if [[ ${APPLY} == 1 ]]; then
		case " $(id -nG "${USER_NAME}") " in
		*" ${LOG_GROUP} "*) ;;
		*)
			info "attention : ${USER_NAME} n'est pas membre de ${LOG_GROUP}"
			info "  pour lire les journaux sans root : sudo usermod -aG ${LOG_GROUP} ${USER_NAME} (puis se reconnecter)"
			;;
		esac
	fi
else
	info "LOG_GROUP vide : les journaux restent root:root 600"
fi

say "3. règle sudo (quatre binaires, sans mot de passe)"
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
	info "déjà en place : ${SUDO_FILE}"
else
	((have_rsync)) || info "à ajouter : ${want_rsync}"
	((have_helper)) || info "à ajouter : ${want_helper}"
	((have_lock)) || info "à ajouter : ${want_lock}"
	((have_verify)) || info "à ajouter : ${want_verify}"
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
			die "règle sudo invalide : rien n'a été écrit dans ${SUDO_FILE}"
		fi
		install -m 0440 -o root -g root -- "${draft}" "${SUDO_FILE}"
		rm -f -- "${draft}"
		info "règle installée et validée : ${SUDO_FILE}"
	fi
fi

say "4. vérification"
if ((APPLY)); then
	if su - "${USER_NAME}" -c "sudo -n ${RSYNC} --version" >/dev/null 2>&1; then
		info "ok : ${USER_NAME} lance ${RSYNC} en root sans mot de passe"
	else
		die "la règle ne prend pas effet — vérifier ${SUDO_FILE} et /etc/sudoers"
	fi
	# Constater la création, pas la supposer : c'est la seule chose que le poste
	# ne peut pas vérifier seul, et un groupe manquant n'émet aucun message.
	if [[ -n ${LOG_GROUP} ]]; then
		getent group "${LOG_GROUP}" >/dev/null 2>&1 ||
			die "groupe ${LOG_GROUP} absent après création — le rsync du serveur garderait le groupe d'origine"
		info "ok : groupe ${LOG_GROUP} présent sur le serveur"
	fi
else
	info "[simulation] sudo -n rsync --version, testé depuis ${USER_NAME}"
fi

say "5. côté portable, dans /etc/backupsystemNG/backupsystemNG.conf"
info "DEST_TRANSPORT=\"ssh\""
nas_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
info "SSH_HOST=\"${USER_NAME}@${nas_ip}\""
info "SSH_RSYNC_PATH=\"sudo ${RSYNC}\""

say "6. pour la sauvegarde elle-même"
info "la racine de destination doit être accessible en écriture à root par ssh :"
info "  ${RSYNC} doit pouvoir créer des dossiers et poser chown — c'est le cas en root"
info "pensez à --numeric-ids (déjà posé par l'outil) pour que les uid/gid traversent"

if [[ ${APPLY} == 1 ]]; then
	ended="appliqué"
else
	ended="simulation seule, relancer avec --apply"
fi
printf '\nterminé : %s\n' "${ended}"
