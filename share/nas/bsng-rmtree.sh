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

# Racine autorisée : celle de l'installation (écrite par prepare-nas.sh), sinon
# la valeur historique. Le refus de « .. » porte sur les composants du chemin,
# pas sur la sous-chaîne : un dossier nommé « a..b » est légitime.
root=/media/diskusb/data/backup
if [ -r /etc/bsng-rmtree.root ]; then
	read -r root < /etc/bsng-rmtree.root || true
fi
root=${root%/}

target=${1:-}
if [ -z "${target}" ]; then
	printf 'bsng-rmtree : aucun chemin\n' >&2
	exit 2
fi

case /${target}/ in
*/../*)
	printf 'bsng-rmtree : chemin suspect : %s\n' "${target}" >&2
	exit 2
	;;
*) : ;;
esac
case ${target} in
"${root}"/*) ;;
*)
	printf 'bsng-rmtree : refus de supprimer %s (hors de %s)\n' "${target}" "${root}" >&2
	exit 2
	;;
esac

exec rm -rf -- "${target}"
