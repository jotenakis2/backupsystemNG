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
root=/media/diskusb/data/backup
if [ -r /etc/bsng-rmtree.root ]; then
	read -r root < /etc/bsng-rmtree.root || true
fi
root=${root%/}

usage() {
	printf 'usage : %s acquire <racine-du-dépôt>\n' "$0" >&2
	exit 2
}

[ $# -eq 2 ] || usage
action=${1}
repo=${2}

# Confinement par composants, comme bsng-rmtree : un dossier nommé « a..b » est
# légitime, un composant « .. » ne l'est pas.
case ${repo} in
/*) ;;
*)
	printf 'chemin refusé (absolu attendu) : %s\n' "${repo}" >&2
	exit 4
	;;
esac
old_ifs=${IFS}
IFS=/
set -f
for comp in ${repo}; do
	case ${comp} in
	'' | . | ..)
		printf 'chemin refusé (composant « %s ») : %s\n' "${comp}" "${repo}" >&2
		exit 4
		;;
	*) ;;
	esac
done
IFS=${old_ifs}
set +f
case ${repo} in
"${root}" | "${root}"/*) ;;
*)
	printf 'chemin hors de la racine autorisée (%s) : %s\n' "${root}" "${repo}" >&2
	exit 4
	;;
esac

lock=${repo}/.backupsystem/lock

case ${action} in
acquire)
	mkdir -p "${repo}/.backupsystem" 2>/dev/null || true
	if mkdir "${lock}" 2>/dev/null; then
		exit 0
	fi
	if [ -d "${lock}" ]; then
		printf 'verrou déjà tenu : %s\n' "${lock}" >&2
		exit 3
	fi
	printf 'verrou impossible à créer : %s\n' "${lock}" >&2
	exit 1
	;;
*)
	usage
	;;
esac
