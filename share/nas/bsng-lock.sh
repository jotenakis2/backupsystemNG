#!/bin/sh
# bsng-lock — prend le verrou d'un dépôt de sauvegarde, côté serveur.
#
# Pourquoi un binaire dédié : dans le transport « ssh », le verrou ne peut pas
# être un flock (personne ne garde le descripteur ouvert d'un bout à l'autre du
# run), et « mkdir » est la seule opération atomique disponible sans inventer un
# protocole. Ce script ne sait faire qu'une chose : créer UN répertoire, sous la
# racine autorisée. Il n'exécute aucune commande venue d'ailleurs.
#
# Usage   : bsng-lock acquire <racine-du-dépôt>
# Sortie  : 0 verrou pris · 3 déjà tenu · 4 chemin refusé · 2 usage
set -eu

# Racine autorisée : celle de l'installation, sinon la valeur historique.
# BSNG_LOCK_ROOT existe pour les tests : sans lui, le script ne peut être
# éprouvé que sur un vrai serveur, et c'est ainsi qu'un refus de tout chemin
# absolu a pu passer inaperçu.
root=${BSNG_LOCK_ROOT:-}
if [ -z "${root}" ]; then
	root=/media/diskusb/data/backup
	if [ -r /etc/bsng-rmtree.root ]; then
		read -r root < /etc/bsng-rmtree.root || true
	fi
fi
root=${root%/}

usage() {
	printf '[ERROR] usage\t%s acquire <repository-root>\n' "$0" >&2
	exit 2
}

[ $# -eq 2 ] || usage
action=${1}
repo=${2}

# Le chemin doit être absolu, sans composant relatif.
case ${repo} in
/*) ;;
*)
	printf '[ERROR] path rejected\tabsolute path expected: %s\n' "${repo}" >&2
	exit 4
	;;
esac
old_ifs=${IFS}
IFS=/
set -f
for comp in ${repo}; do
	case ${comp} in
	# le « / » initial produit un composant vide : ce n'est pas une anomalie,
	# et le refuser rejetait TOUS les chemins absolus.
	'') continue ;;
	'.' | '..')
		printf '[ERROR] path rejected\tcomponent "%s": %s\n' "${comp}" "${repo}" >&2
		exit 4
		;;
	*) ;;
	esac
done
IFS=${old_ifs}
set +f

# Confinement réel, pas lexical : « mkdir -p » suit les liens intermédiaires,
# donc un composant symlink vers l'extérieur passerait un simple test de
# préfixe. On compare les chemins résolus.
repo_real=$(realpath -m -- "${repo}" 2>/dev/null) || {
	printf '[ERROR] unreadable path\t%s\n' "${repo}" >&2
	exit 4
}
root_real=$(realpath -m -- "${root}" 2>/dev/null) || {
	printf '[ERROR] unreadable root\t%s\n' "${root}" >&2
	exit 4
}
case ${repo_real} in
"${root_real}" | "${root_real}"/*) ;;
*)
	printf '[ERROR] path outside the allowed root\t%s (root: %s)\n' "${root_real}" "${repo_real}" >&2
	exit 4
	;;
esac

lock=${repo_real}/.backupsystem/lock

case ${action} in
acquire)
	mkdir -p "${repo_real}/.backupsystem" 2>/dev/null || true
	if mkdir "${lock}" 2>/dev/null; then
		exit 0
	fi
	if [ -d "${lock}" ]; then
		printf '[ERROR] lock already held\t%s\n' "${lock}" >&2
		exit 3
	fi
	printf '[ERROR] cannot create the lock\t%s\n' "${lock}" >&2
	exit 1
	;;
*)
	usage
	;;
esac
