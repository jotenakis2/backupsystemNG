#!/usr/bin/env bash
# bsng-verify — empreintes SHA-256 d'un snapshot, calculées SUR le serveur.
#
# Appelé par backupsystemNG via sudo, en transport ssh : la lecture des fichiers
# se fait sur le disque du serveur, donc rien ne traverse le réseau. C'est ce qui
# rend CHECKSUMS utilisable sans monter le volume.
#
#   bsng-verify record <dossier> [--budget OCTETS] [--sample N]
#                                               écrit <dossier>/checksums.sha256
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
budget=0
cap=33554432 # 32 Mio par fichier : un seul gros fichier ne doit pas manger le budget
while (($#)); do
	case $1 in
	--sample)
		[[ ${2:-} =~ ^[0-9]+$ ]] || usage
		sample=$2
		shift 2
		;;
	--budget)
		[[ ${2:-} =~ ^[0-9]+$ ]] || usage
		budget=$2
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
	rc=0
	total=0
	if ((budget > 0)); then
		# Tirage aléatoire jusqu'à épuisement du BUDGET d'octets, plafond par
		# fichier : le coût ne dépend ni du nombre de fichiers ni du hasard.
		# Boucle bash plutôt qu'awk : printf "%s\0" n'est pas portable (mawk).
		total=0
		lignes=$(mktemp) || exit 1
		find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*' \
			-printf '%s\t%p\0' >"${lignes}"
		shuf -z <"${lignes}" >"${lignes}.melange"
		{
			while IFS=$'\t' read -r -d '' size path; do
				((size > cap)) && continue
				((total + size > budget)) && break
				printf '%s\0' "${path}"
				total=$((total + size))
			done <"${lignes}.melange"
		} | sort -z | xargs -0 -r sha256sum >"${tmp}"
		rc=$?
		rm -f -- "${lignes}" "${lignes}.melange"
	elif ((sample > 0)); then
		find_files | shuf -z -n "${sample}" | sort -z | xargs -0 -r sha256sum >"${tmp}"
		rc=$?
	else
		find_files | sort -z | xargs -0 -r sha256sum >"${tmp}"
		rc=$?
	fi
	# Un fichier illisible sort de sha256sum sans ligne d'empreinte : le fichier
	# serait publié amputé, et « check » certifierait un snapshot dont une partie
	# n'a jamais été hachée. On refuse plutôt que de mentir sur l'intégrité.
	if ((rc != 0)); then
		printf 'bsng-verify: checksum computation failed (code %s), refusing to publish a partial list\n' "${rc}" >&2
		rm -f -- "${tmp}"
		exit 1
	fi
	# Une liste vide n'est pas une preuve non plus.
	if [[ ! -s ${tmp} ]]; then
		printf 'bsng-verify: no file could be hashed, refusing to publish an empty list\n' >&2
		rm -f -- "${tmp}"
		exit 1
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
