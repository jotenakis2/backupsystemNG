#!/usr/bin/env bash
# bsng-verify — empreintes SHA-256 d'un snapshot, calculées SUR le serveur.
#
# Appelé par backupsystemNG via sudo, en transport ssh : la lecture des fichiers
# se fait sur le disque du serveur, donc rien ne traverse le réseau. C'est ce qui
# rend CHECKSUMS utilisable sans monter le volume.
#
#   bsng-verify record <dossier> [--sample N]   écrit <dossier>/checksums.sha256
#   bsng-verify check  <dossier>                contrôle et nomme les échecs
#
# Codes : 0 tout va bien, 1 au moins une empreinte diffère, 2 usage,
#         4 chemin refusé (hors de la racine autorisée) ou empreintes absentes.
#
# Racine autorisée : la même que l'assistant de suppression, lue dans
# /etc/bsng-rmtree.root (défaut /media/diskusb/data/backup). Le confinement est
# fait sur les chemins RÉELS des deux côtés : un lien intermédiaire ne doit pas
# permettre de sortir de l'arborescence.
set -uo pipefail

ROOT_FILE=/etc/bsng-rmtree.root
ROOT=$(cat -- "${ROOT_FILE}" 2>/dev/null) || ROOT=""
ROOT=${ROOT:-/media/diskusb/data/backup}
# BSNG_VERIFY_ROOT permet de tester le confinement sans écrire dans /etc ; sudo
# réinitialise l'environnement, donc la valeur ne peut pas venir de l'appelant
# distant en production.
ROOT=${BSNG_VERIFY_ROOT:-${ROOT}}

usage() {
	printf 'usage: bsng-verify record <dossier> [--sample N] | check <dossier>\n' >&2
	exit 2
}

refuse() {
	printf 'bsng-verify: %s\n' "$*" >&2
	exit 4
}

(($# >= 2)) || usage
action=$1
target=$2
shift 2

sample=0
while (($#)); do
	case $1 in
	--sample)
		[[ ${2:-} =~ ^[0-9]+$ ]] || usage
		sample=$2
		shift 2
		;;
	*) usage ;;
	esac
done

case ${action} in
record | check) ;;
*) usage ;;
esac

[[ -d ${target} ]] || refuse "répertoire absent : ${target}"
real_root=$(realpath -e -- "${ROOT}" 2>/dev/null) || refuse "racine autorisée illisible : ${ROOT}"
real_target=$(realpath -e -- "${target}" 2>/dev/null) || refuse "chemin illisible : ${target}"
case ${real_target} in
"${real_root}" | "${real_root}"/*) ;;
*) refuse "chemin hors de la racine autorisée (${real_root}) : ${real_target}" ;;
esac

cd -- "${real_target}" || refuse "entrée impossible : ${real_target}"

# Le fichier d'empreintes lui-même ne s'empreint pas, et les temporaires d'un
# calcul interrompu non plus.
find_files() {
	find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*' -print0
}

case ${action} in
record)
	tmp=$(mktemp .checksums.XXXXXX) || exit 1
	if ((sample > 0)); then
		find_files | shuf -z -n "${sample}" | sort -z | xargs -0 -r sha256sum >"${tmp}"
	else
		find_files | sort -z | xargs -0 -r sha256sum >"${tmp}"
	fi
	chmod 0600 -- "${tmp}" 2>/dev/null || true
	mv -f -- "${tmp}" checksums.sha256 || {
		rm -f -- "${tmp}"
		exit 1
	}
	n=$(wc -l <checksums.sha256)
	n=${n// /}
	printf 'CHECKED=%s\n' "${n}"
	;;

check)
	[[ -f checksums.sha256 ]] || refuse "aucune empreinte dans ${real_target}"
	total=$(wc -l <checksums.sha256 | tr -d ' ')
	out=$(sha256sum -c --quiet -- checksums.sha256 2>&1)
	rc=$?
	printf 'CHECKED=%s\n' "${total}"
	# seules les lignes d'échec sont retenues ; le résumé de sha256sum est du bruit
	printf '%s\n' "${out}" | sed -n 's/.*FAILED.*/&/p' | sed 's/^/FAILED /'
	# sha256sum peut échouer sans écrire FAILED (fichier de sommes illisible,
	# disque en erreur) : le code seul fait alors foi, et il est remonté.
	if ((rc != 0)) && ! printf '%s\n' "${out}" | grep -q 'FAILED'; then
		printf 'FAILED (sha256sum a échoué, code %s)\n' "${rc}"
	fi
	((rc == 0)) && exit 0
	exit 1
	;;
*)
	usage
	;;
esac
