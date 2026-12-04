#!/bin/sh
# bsng-rmtree — supprime une arborescence du dépôt de sauvegarde, et rien d'autre.
#
# Appelé par backupsystemNG via sudo (règle NOPASSWD, transport « ssh ») pour
# que la suppression d'un snapshot soit faite en local sur le serveur : un
# rm -rf par NFS coûte deux allers-retours par entrée.
#
# Le shell ne voit jamais de commande arbitraire : ce script n'accepte qu'un
# chemin, et seulement sous la racine déclarée dans /etc/bsng-rmtree.root.
set -eu

# Racine autorisée : celle de l'installation (écrite par prepare-nas.sh).
# Pas de repli codé en dur — il vaudrait le chemin d'une autre installation. Le
# refus de « .. » porte sur les composants du chemin, pas sur la sous-chaîne :
# un dossier nommé « a..b » est légitime.
# L'usage AVANT la configuration : pas de chemin = erreur d'appel (2).
target=${1:-}
if [ -z "${target}" ]; then
	printf '[ERROR] no path given\n' >&2
	exit 2
fi

# BSNG_RMTREE_ROOT vient de l'APPELANT : c'est lui qui fixe la racine autorisée
# en mode --user, où il n'y a ni root ni /etc. Il gagne sur le fichier — un
# serveur qui a déjà reçu `server-setup` garde /etc/bsng-rmtree.root, et la
# version qui relisait /etc malgré la variable refusait alors le dépôt du
# compte (« outside /media/… », constaté sur un vrai run).
root=${BSNG_RMTREE_ROOT:-}
if [ -z "${root}" ] && [ -r /etc/bsng-rmtree.root ]; then
	# `|| :` : à EOF sans saut de ligne, read renvoie 1 mais affecte la ligne.
	read -r root < /etc/bsng-rmtree.root || :
fi
if [ -z "${root}" ]; then
	printf '[ERROR] no allowed root\t/etc/bsng-rmtree.root is missing or empty (run "%s" from the machine that takes the backup)\n' "backupsystem server-setup --apply" >&2
	exit 4
fi
# Le retrait du / final AVANT le contrôle : « / » devient la chaîne vide, et le
# motif "${root}/*" devient "/*", qui accepte TOUT chemin absolu. Un fichier
# hérité d'une installation antérieure, ou édité à la main, transformait donc
# l'assistant en rm -rf arbitraire en root.
root=${root%/}
if [ -z "${root}" ]; then
	printf '[ERROR] no allowed root\trefusing "/" as confinement: it would allow every path\n' >&2
	exit 4
fi

case /${target}/ in
*/../*)
	printf '[ERROR] suspicious path\t%s\n' "${target}" >&2
	exit 2
	;;
*) : ;;
esac
case ${target} in
"${root}"/*) ;;
*)
	printf '[ERROR] refusing to delete\t%s (outside %s)\n' "${target}" "${root}" >&2
	exit 2
	;;
esac

exec rm -rf -- "${target}"
