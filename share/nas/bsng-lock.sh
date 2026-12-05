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

# Racine autorisée : celle de l'installation, écrite par prepare-nas.sh.
# Aucune valeur par défaut : un chemin de repli codé en dur confinerait à un
# dossier qui n'existe pas chez le suivant — soit tout est refusé avec un
# message qui parle d'un chemin inconnu, soit l'écriture est autorisée sous une
# arborescence qui n'est pas la sienne. Sans racine déclarée, on refuse.
# BSNG_LOCK_ROOT existe pour les tests : sans lui, le script ne peut être
# éprouvé que sur un vrai serveur, et c'est ainsi qu'un refus de tout chemin
# absolu a pu passer inaperçu.
usage() {
	printf '[ERROR] usage\t%s acquire <repository-root>\n' "$0" >&2
	exit 2
}

# L'usage AVANT la configuration : une invocation fautive est une erreur
# d'appel (2), pas un défaut d'installation (4).
[ $# -eq 2 ] || usage

root=${BSNG_LOCK_ROOT:-}
if [ -z "${root}" ] && [ -r /etc/bsng-rmtree.root ]; then
	# `|| :` et non `|| root=""` : à EOF sans saut de ligne, read renvoie 1
	# mais AFFECTE la ligne lue. L'écraser perdrait une racine valide.
	read -r root < /etc/bsng-rmtree.root || :
fi
if [ -z "${root}" ]; then
	printf '[ERROR] no allowed root\t/etc/bsng-rmtree.root is missing or empty (run "%s" from the machine that takes the backup)\n' "backupsystem server-setup --apply" >&2
	exit 4
fi
root=${root%/}
if [ -z "${root}" ]; then
	printf '[ERROR] no allowed root\trefusing "/" as confinement: it would allow every path\n' >&2
	exit 4
fi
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
	# Deux formes de verrou coexistent sur le même nom, selon le transport :
	#   - un RÉPERTOIRE, posé par cet assistant (mkdir est atomique, y compris
	#     entre clients d'un même export réseau) ;
	#   - un FICHIER, tenu par flock() du client qui atteint le dépôt par un
	#     montage (NFS, autofs) — et qui reste après son run.
	# Un fichier laissé par un run terminé ne doit pas bloquer ce chemin : on sonde
	# le verrou, pas la présence du fichier. Fichier libre → on le retire et on
	# reprend ; fichier tenu → quelqu'un travaille, on refuse.
	if [ -f "${lock}" ]; then
		if exec 9<"${lock}" 2>/dev/null && flock -n 9 2>/dev/null; then
			# Le retrait peut échouer (attribut immuable, montage en lecture
			# seule, droits du parent) : le taire ne laissait qu'un « cannot
			# create the lock » sans cause, et c'est la cause qui dit quoi faire.
			if ! reason=$( { rm -f -- "${lock}"; } 2>&1 ); then
				printf '[ERROR] stale lock file cannot be removed	%s (%s)\n' \
					"${lock}" "${reason}" >&2
				exit 1
			fi
		else
			printf '[ERROR] lock already held	%s (flock)\n' "${lock}" >&2
			exit 3
		fi
	fi
	# La sortie de mkdir est RETENUE : un échec qui n'est pas « déjà un
	# répertoire » (lien mort, fichier d'un autre type, lecture seule, espace)
	# n'a qu'une cause utile, celle du système — et l'ancien message la perdait.
	if out=$( { mkdir -- "${lock}"; } 2>&1 ); then
		exit 0
	fi
	if [ -d "${lock}" ]; then
		printf '[ERROR] lock already held	%s\n' "${lock}" >&2
		exit 3
	fi
	printf '[ERROR] cannot create the lock	%s (%s)\n' "${lock}" "${out}" >&2
	exit 1
	;;
*)
	usage
	;;
esac
