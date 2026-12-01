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
# /etc/bsng-rmtree.root, sans valeur de repli. Le confinement est
# fait sur les chemins RÉELS des deux côtés : un lien intermédiaire ne doit pas
# permettre de sortir de l'arborescence.
set -uo pipefail

usage() {
	printf '[ERROR] usage\tbsng-verify record <dossier> [--sample N] | check <dossier> | sample <dossier> [N] | sample-check <dossier> [N]\n' >&2
	exit 2
}

# L'usage AVANT la configuration : une invocation fautive (2) ne doit pas être
# annoncée comme un défaut d'installation (4). Les trois actions connues sont
# record (empreintes), check (vérification), et sample (listing pour le contrôle
# de lisibilité) : oublier la troisième faisait tomber le client sur son repli
# lent, qui relisait l'arbre et signalait les liens sortants comme illisibles.
case ${1:-} in
record | check | sample | sample-check) ;;
*) usage ;;
esac

ROOT_FILE=/etc/bsng-rmtree.root
ROOT=$(cat -- "${ROOT_FILE}" 2>/dev/null) || ROOT=""
# BSNG_VERIFY_ROOT permet de tester le confinement sans écrire dans /etc ; sudo
# réinitialise l'environnement, donc la valeur ne peut pas venir de l'appelant
# distant en production. Il est appliqué AVANT le contrôle d'absence : la suite
# de tests s'en sert sans fichier /etc, et un refus placé avant rendrait
# l'override inutilisable — c'est ce qui a cassé le cas 48.
ROOT=${BSNG_VERIFY_ROOT:-${ROOT}}
if [[ -z ${ROOT} ]]; then
	printf '[ERROR] no allowed root\t%s is missing or empty (run "backupsystem server-setup --apply" from the machine that takes the backup)\n' "${ROOT_FILE}" >&2
	exit 4
fi

refuse() {
	printf '[ERROR] %s\n' "$*" >&2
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
record | check | sample | sample-check) ;;
*) usage ;;
esac

[[ -d ${target} ]] || refuse "directory missing: ${target}"
real_root=$(realpath -e -- "${ROOT}" 2>/dev/null) || refuse "unreadable allowed root: ${ROOT}"
real_target=$(realpath -e -- "${target}" 2>/dev/null) || refuse "unreadable path: ${target}"
case ${real_target} in
"${real_root}" | "${real_root}"/*) ;;
*) refuse "path outside the allowed root (${real_root}): ${real_target}" ;;
esac

cd -- "${real_target}" || refuse "cannot enter ${real_target}"

# Le fichier d'empreintes lui-même ne s'empreint pas, et les temporaires d'un
# calcul interrompu non plus.
find_files() {
	find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*' -print0
}

# Inventaire « taille <TAB> chemin » terminé par NUL, pour le tirage au sort.
# `find -printf` parcourt l'arbre métadonnée par métadonnée : sur 600 000
# fichiers d'un disque USB, cela faisait trois minutes à lui seul. `rsync
# --list-only` lit le même arbre en quelques secondes et donne aussi la taille.
# Nombre de hachages simultanés. Sur un disque rotatif, plusieurs lecteurs
# concurrents se disputent la tête : deux recouvrent la latence sans faire
# sauter le disque d'un secteur à l'autre. Sur SSD/NVMe, un par cœur.
checksum_jobs() {
	local dev base rot="" target
	target=$(readlink -f -- "${PWD}" 2>/dev/null) || target=${PWD}
	dev=$(df --output=source -- "${target}" 2>/dev/null | tail -1) || dev=""
	base=${dev##*/}
	case ${dev} in
	/dev/mapper/*)
		local real
		real=$(readlink -f -- "/dev/mapper/${base}" 2>/dev/null) || real=""
		base=${real##*/}
		;;
	/dev/*/*)
		base=${dev#/dev/}
		base=${base%%[0-9]*}
		;;
	*) : ;;
	esac
	if [[ -n ${base} ]]; then
		rot=$(cat "/sys/block/${base}/queue/rotational" 2>/dev/null) || rot=""
	fi
	if [[ ${rot} == 1 ]]; then
		printf '2\n'
	else
		nproc 2>/dev/null || printf '1\n'
	fi
}

# Repli sur find si rsync refuse (arbre exotique), pour ne pas casser la mesure.
inventory_sized() {
	local out
	out=$(mktemp) || return 1
	if rsync --list-only -r --no-human-readable ./ 2>/dev/null |
		awk '$1 ~ /^-/ && $NF != "checksums.sha256" && $NF !~ /^\.checksums\./ {
			size = $2
			$1 = $2 = $3 = $4 = ""
			sub(/^ +/, "")
			printf "%s\t%s\n", size, $0
		}' >"${out}" && [[ -s ${out} ]]; then
		# Nouvelle ligne, puis conversion en NUL : mawk (l'awk de Debian)
		# IGNORE "\0" dans printf — les enregistrements sortaient collés les uns
		# aux autres, shuf -z n'en voyait qu'un, et xargs recevait un unique
		# argument de plusieurs dizaines de mégaoctets : « argument list too
		# long », donc aucune empreinte enregistrée. `tr` ne dépend pas d'awk.
		tr '\n' '\0' <"${out}"
		rm -f -- "${out}"
		return 0
	fi
	rm -f -- "${out}"
	find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*' -printf '%s\t%p\0'
}

case ${action} in
record)
	# sha256sum n'a AUCUNE option de parallélisme (coreutils 9.12) : c'est xargs
	# qui fournit les processus. Sans -P, un seul cœur travaille, alors que le
	# disque peut en nourrir plusieurs. La sortie est retriée : avec -P, l'ordre
	# d'arrivée n'est plus celui des noms.
	tmp=$(mktemp .checksums.XXXXXX) || exit 1
	rc=0
	total=0
	JOBS=$(checksum_jobs)
	if ((budget > 0)); then
		# Tirage aléatoire jusqu'à épuisement du BUDGET d'octets, plafond par
		# fichier : le coût ne dépend ni du nombre de fichiers ni du hasard.
		# Boucle bash plutôt qu'awk : printf "%s\0" n'est pas portable (mawk).
		total=0
		lignes=$(mktemp) || exit 1
		inventory_sized >"${lignes}"
		shuf -z <"${lignes}" >"${lignes}.melange"
		{
			while IFS=$'\t' read -r -d '' size path; do
				# « ((condition)) && action » rend 1 quand la condition est
				# FAUSSE — et sous `set -e`, ce 1 tuait la boucle dès le premier
				# fichier sous le plafond : l'échantillon sortait vide, et le
				# bilan annonçait « 0 files » sans que rien ne signale l'erreur.
				if ((size > cap)); then
					continue
				fi
				if ((total + size > budget)); then
					break
				fi
				printf '%s\0' "${path}"
				total=$((total + size))
			done <"${lignes}.melange"
		} | sort -z | xargs -0 -P "${JOBS}" -n 200 -r sha256sum | LC_ALL=C sort -k2 >"${tmp}"
		rc=$?
		rm -f -- "${lignes}" "${lignes}.melange"
	elif ((sample > 0)); then
		find_files | shuf -z -n "${sample}" | sort -z |
			xargs -0 -P "${JOBS}" -n 200 -r sha256sum | LC_ALL=C sort -k2 >"${tmp}"
		rc=$?
	else
		find_files | sort -z | xargs -0 -P "${JOBS}" -n 200 -r sha256sum |
			LC_ALL=C sort -k2 >"${tmp}"
		rc=$?
	fi
	# Un fichier illisible sort de sha256sum sans ligne d'empreinte : le fichier
	# serait publié amputé, et « check » certifierait un snapshot dont une partie
	# n'a jamais été hachée. On refuse plutôt que de mentir sur l'intégrité.
	if ((rc != 0)); then
		printf '[ERROR] checksum computation failed (code %s), refusing to publish a partial list\n' "${rc}" >&2
		rm -f -- "${tmp}"
		exit 1
	fi
	# Une liste vide n'est pas une preuve non plus.
	if [[ ! -s ${tmp} ]]; then
		printf '[ERROR] no file could be hashed, refusing to publish an empty list\n' >&2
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

sample)
	# Tirage de N fichiers, « <taille><TAB><chemin> » séparés par des retours à
	# la ligne — jamais de NUL : le client lit cette sortie par substitution de
	# commande, qui les supprime, et toutes les lignes se collaient en une seule.
	#
	# Source la moins chère d'abord : `checksums.sha256` (quelques kilo-octets)
	# quand il existe, sinon un parcours de l'arbre. Parcourir six cent mille
	# entrées d'un disque USB pour en garder cent coûtait trente secondes.
	((${sample:-0} > 0)) || sample=100
	{
		if [[ -s checksums.sha256 ]]; then
			sed -n 's/^[0-9a-f]\{8,\}  //p' checksums.sha256 | shuf -n "${sample}"
		else
			find_files | shuf -z -n "${sample}" | tr '\0' '\n'
		fi
	} | while IFS= read -r p; do
		[[ -n ${p} ]] || continue
		[[ -f ${p} ]] || continue
		size=$(stat -c %s -- "${p}" 2>/dev/null) || size=0
		printf '%s\t%s\n' "${size}" "${p#./}"
	done
	;;
sample-check)
	# Contrôle d'intégrité BORNÉ : N lignes tirées de checksums.sha256, et rien
	# d'autre. Sans cette action, le client qui demandait --sample N en ssh
	# relisait tout le snapshot en annonçant « all recorded files » : un rapport
	# faux, et un coût non borné.
	[[ -s checksums.sha256 ]] || refuse "no checksums in ${real_target}"
	req=${sample:-0}
	((req > 0)) || req=100
	sub=$(mktemp) || refuse "cannot create a temporary file in ${real_target}"
	# shellcheck disable=SC2064 # ${sub} est figé ici, à la pose du piège : le
	# fichier temporaire doit être celui de CE passage.
	trap "rm -f -- '${sub}'" EXIT
	shuf -n "${req}" -- checksums.sha256 >"${sub}" || refuse "cannot sample the checksums"
	# Le total d'avant tirage : sans lui, le rapport annoncerait « all recorded
	# files » après en avoir lu dix.
	total_all=$(wc -l <checksums.sha256) || total_all=0
	printf 'TOTAL=%s\n' "${total_all// /}"
	total=$(wc -l <"${sub}" | tr -d ' ')
	out=$(LC_ALL=C sha256sum -c --quiet -- "${sub}" 2>&1)
	rc=$?
	printf 'CHECKED=%s\n' "${total}"
	covered=0
	while IFS= read -r line; do
		p=${line#*  }
		[[ -n ${p} && -f ${p} ]] || continue
		covered=$((covered + $(stat -c %s -- "${p}" 2>/dev/null || printf 0)))
	done <"${sub}"
	printf 'COVERED=%s\n' "${covered}"
	printf '%s\n' "${out}" | sed -n 's/.*FAILED.*/&/p' | sed 's/^/FAILED /'
	if ((rc != 0)) && ! printf '%s\n' "${out}" | grep -q 'FAILED'; then
		printf 'FAILED (sha256sum failed, code %s)\n' "${rc}"
	fi
	printf 'RC=%s\n' "${rc}"
	exit "${rc}"
	;;
check)
	# -s et non -f : un échantillon d'empreintes peut être VIDE (tous les
	# fichiers au-dessus du budget), et sha256sum -c échoue alors sur un fichier
	# vide — « aucune empreinte » est la vraie réponse.
	[[ -s checksums.sha256 ]] || refuse "no checksums in ${real_target}"
	total=$(wc -l <checksums.sha256 | tr -d ' ')
	out=$(LC_ALL=C sha256sum -c --quiet -- checksums.sha256 2>&1)
	rc=$?
	printf 'CHECKED=%s\n' "${total}"
	# Volume réellement couvert : somme des tailles des fichiers empreints.
	# L'assistant lit déjà ces fichiers pour les hacher ; le faire calculer ici
	# évite au client de rapatrier les empreintes ET de redemander un listing
	# borné — deux sessions de moins par snapshot.
	covered=0
	while IFS= read -r line; do
		p=${line#*  }
		[[ -n ${p} && -f ${p} ]] || continue
		covered=$((covered + $(stat -c %s -- "${p}" 2>/dev/null || printf 0)))
	done <checksums.sha256
	printf 'COVERED=%s\n' "${covered}"
	# seules les lignes d'échec sont retenues ; le résumé de sha256sum est du bruit
	# LC_ALL=C ci-dessus : sans lui, une locale française écrit « motd : ÉCHEC »
	# et la ligne est ignorée — l'assistant ne sait plus nommer le fichier fautif,
	# il ne reste que son code de sortie.
	printf '%s\n' "${out}" | sed -n 's/.*FAILED.*/&/p' | sed 's/^/FAILED /'
	# sha256sum peut échouer sans écrire FAILED (fichier de sommes illisible,
	# disque en erreur) : le code seul fait alors foi, et il est remonté.
	if ((rc != 0)) && ! printf '%s\n' "${out}" | grep -q 'FAILED'; then
		printf 'FAILED (sha256sum failed, code %s)\n' "${rc}"
	fi
	((rc == 0)) && exit 0
	exit 1
	;;
*)
	usage
	;;
esac
