# shellcheck enable=all
# shellcheck shell=bash
#
# utilitaires purs : chaînes, chemins, tailles, dates. Aucune dépendance
# aux autres modules, aucune écriture sur disque.

# true/false tolérants (la config est écrite à la main).
# SELinux actif sur cette machine. SELINUX_FS est dérivé d'une variable pour
# que les tests puissent simuler un système étiqueté.
selinux_enabled() {
	[[ -d ${SELINUX_FS:-/sys/fs/selinux} ]]
}

is_true() {
	case ${1,,} in
	1 | y | yes | oui | true | on) return 0 ;;
	*) return 1 ;;
	esac
}

is_abs() {
	[[ ${1} == /* ]]
}

# Nombre de caractères d'une chaîne, et non d'octets. `printf '%-Ns'` remplit
# sur les OCTETS : un libellé accentué (« dépendances » = 11 caractères,
# 12 octets) décalait la colonne du tableau de doctor d'un cran par accent.
# Indépendant de la locale : on compte les octets de continuation UTF-8, que
# le shell ne sait pas distinguer en locale C.
display_width() {
	local s=$1
	local LC_ALL=C
	local -i i n extra=0 b
	n=${#s}
	for ((i = 0; i < n; i++)); do
		printf -v b '%d' "'${s:i:1}"
		if ((b >= 128 && b <= 191)); then
			extra=$((extra + 1))
		fi
	done
	printf '%d\n' $((n - extra))
}

# Chemin source prêt pour rsync : exactement un slash final, car rsync copie le
# CONTENU d'un chemin terminé par "/" (sans lui il créerait un sous-dossier).
# La racine reste "/" : "/" + "/" donnerait "//", que POSIX laisse à
# l'interprétation du système (//hôte/partage ailleurs) et qui polluait le
# journal rsync.
src_trailing_slash() {
	local p=$1
	while [[ ${p} == ?*/ && ${p} != "/" ]]; do
		p=${p%/}
	done
	if [[ ${p} == "/" ]]; then
		printf '/\n'
	else
		printf '%s/\n' "${p}"
	fi
}

# Chemin absolu normalisé, sans exiger que la cible existe.
abspath() {
	local path=$1
	local dir base
	if [[ ${path} == /* ]]; then
		dir=${path}
	else
		dir=${PWD}/${path}
	fi
	# retire les composants vides, "." et ".."
	local -a parts=() out=()
	local part
	IFS=/ read -r -a parts <<<"${dir}"
	for part in "${parts[@]}"; do
		case ${part} in
		'' | '.') ;;
		'..') ((${#out[@]} > 0)) && unset 'out[${#out[@]}-1]' ;;
		*) out+=("${part}") ;;
		esac
	done
	printf '/%s\n' "$(IFS=/; printf '%s' "${out[*]}")"
}

# Taille type "10GiB", "512M", "1024" -> octets. Échoue si invalide.
parse_bytes() {
	local spec=$1
	local num unit
	if [[ ! ${spec} =~ ^([0-9]+)[[:space:]]*([KMGTPE]?)(i?B)?$ ]]; then
		return 1
	fi
	num=${BASH_REMATCH[1]}
	unit=${BASH_REMATCH[2]}
	local -i mult=1
	case ${unit} in
	'') mult=1 ;;
	K) mult=1024 ;;
	M) mult=1048576 ;;
	G) mult=1073741824 ;;
	T) mult=1099511627776 ;;
	P) mult=1125899906842624 ;;
	E) mult=1152921504606846976 ;;
	*) ;;
	esac
	local -i result=$((num * mult))
	# débordement 64 bits : une valeur absurde ne doit pas désactiver le contrôle
	if ((num > 0 && result <= 0)); then
		return 1
	fi
	printf '%s\n' "${result}"
}

# Octets -> "1.2 GiB". $2 = nombre de décimales (1 par défaut) : la progression
# a besoin de deux décimales, sinon un compteur qui avance de 14 MiB toutes les
# 5 s affiche la même valeur pendant deux minutes.
fmt_bytes() {
	local -i bytes=${1:-0} digits=${2:-1}
	if ((digits < 0 || digits > 3)); then
		digits=1
	fi
	if ((bytes < 1024)); then
		printf '%s B\n' "${bytes}"
		return 0
	fi
	local -a units=(KiB MiB GiB TiB PiB EiB)
	local -i idx=0 div=1024 scale=1 mult=1
	while ((idx < 5 && bytes / div >= 1024)); do
		div=$((div * 1024))
		idx=$((idx + 1))
	done
	for ((mult = 0; mult < digits; mult++)); do
		scale=$((scale * 10))
	done
	if ((digits == 0)); then
		printf '%s %s\n' "$((bytes / div))" "${units[idx]}"
		return 0
	fi
	printf '%s.%0*d %s\n' "$((bytes / div))" "${digits}" "$(((bytes % div) * scale / div))" "${units[idx]}"
}

# Durée lisible : 42s, 02m14s, 1h02m.
fmt_duration() {
	local -i total=${1:-0}
	if ((total < 60)); then
		printf '%ds\n' "${total}"
	elif ((total < 3600)); then
		printf '%02dm%02ds\n' $((total / 60)) $((total % 60))
	else
		printf '%dh%02dm\n' $((total / 3600)) $((total % 3600 / 60))
	fi
}

# « 1 directory », « 3 directories », « 0 directories » : jamais « (s) ».
# Le pluriel irrégulier — ou un groupe qui s'accorde au-delà du nom — se passe en
# troisième argument : plural 3 entry entries, plural 2 "file read" "files read".
# En anglais, seul 1 est au singulier : 0 prend le pluriel.
# Séparateur de milliers (« 600 701 ») : un compte de six chiffres collés ne se
# lit pas. Vit ici, dans la couche basse, parce que `plural` en dépend et que ui.sh
# est chargée après util.sh.
_fmt_thousands() {
	local n=${1:-0} grp=""
	[[ ${n} =~ ^[0-9]+$ ]] || {
		printf '%s' "${n}"
		return 0
	}
	while ((${#n} > 3)); do
		grp=" ${n: -3}${grp}"
		n=${n:0:${#n}-3}
	done
	printf '%s%s' "${n}" "${grp}"
}

plural() {
	local -i n=${1:-0}
	local one=$2 many=${3:-}
	[[ -n ${many} ]] || many=${one}s
	if ((n != 1)); then
		printf '%s %s' "$(_fmt_thousands "${n}")" "${many}"
	else
		printf '%s %s' "$(_fmt_thousands "${n}")" "${one}"
	fi
}

# Date UTC ISO 8601, seconde.
now_utc() {
	local ts
	ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
	printf '%s\n' "${ts}"
}

# Horodatage lisible : heure locale AVEC son décalage (« 2026-11-18T02:37:21+01:00 »).
# Pour les journaux et la progression — on lit ces lignes à l'œil, et une heure
# UTC oblige à faire la conversion de tête. Le décalage garde l'information
# complète. Les identifiants de snapshot portent la même heure locale (snap_ts).
now_local() {
	local ts
	ts=$(date '+%Y-%m-%dT%H:%M:%S%:z')
	printf '%s\n' "${ts}"
}

# Identifiant de snapshot : heure locale suivie de son décalage, compact et
# trié chronologiquement (« 2026-11-18T18-07-54+0100 »). L'heure locale se lit
# sans conversion de tête ; le décalage garde l'information complète et sépare
# les deux passages de 02:30 la nuit du changement d'heure. Les identifiants
# écrits avant ce choix portent un « Z » : is_snap_id accepte les deux, et un
# snapshot ancien reste restaurable sous son nom. Pendant la coexistence, le tri
# par nom peut inverser deux snapshots du même jour (décalage contre « Z ») :
# c'est le lien `latest` qui fait foi pour « le dernier ».
snap_ts() {
	local ts
	ts=$(date '+%Y-%m-%dT%H-%M-%S%z')
	printf '%s\n' "${ts}"
}

# Nom d'hôte utilisable dans un chemin.
sanitize_host() {
	local name=$1
	name=${name//[^A-Za-z0-9._-]/_}
	printf '%s\n' "${name}"
}

# Échappement JSON minimal pour les chaînes.
json_escape() {
	local s=$1
	s=${s//\\/\\\\}
	s=${s//\"/\\\"}
	s=${s//$'\n'/\\n}
	s=${s//$'\t'/\\t}
	printf '%s' "${s}"
}

# Nettoie une liste séparée par des espaces/virgules en tableau.
split_list() {
	local raw=$1
	raw=${raw//,/ }
	local -a items=()
	read -r -a items <<<"${raw}"
	printf '%s\n' "${items[@]}"
}

trim() {
	local s=$1
	s=${s#"${s%%[![:space:]]*}"}
	s=${s%"${s##*[![:space:]]}"}
	printf '%s' "${s}"
}

# Les trames de progression de rsync (--info=progress2) sont séparées par un
# retour chariot, et tout ce flux part dans le journal : sur un run réel de 1 h 25,
# 1 032 919 trames faisaient 79,7 Mio de texte pour 37 lignes utiles (mesuré). Ne
# garder que la DERNIÈRE trame de chaque ligne tombe à quelques Kio sans perdre une
# seule ligne de rsync — le journal est une mémoire, pas un écran : l'affichage
# en direct, lui, continue de recevoir toutes les trames.
strip_progress_frames() {
	local cr
	printf -v cr '\r'
	sed "s/.*${cr}//"
}

# Vrai si la valeur est un id de snapshot plausible.
is_snap_id() {
	[[ ${1} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}(Z|[+-][0-9]{4})(-[A-Za-z0-9._-]+)?$ ]]
}

# Jour (YYYY-MM-DD) et mois (YYYY-MM) d'un id de snapshot.
snap_day() {
	printf '%s' "${1:0:10}"
}

snap_month() {
	printf '%s' "${1:0:7}"
}

# Semaine ISO (YYYY-Www) pour une date YYYY-MM-DD.
iso_week() {
	local day=$1 week
	week=$(date -u -d "${day}" '+%G-W%V')
	printf '%s' "${week}"
}

# Vrai si $1 est dans le tableau passé en reste d'arguments.
in_array() {
	local needle=$1
	shift
	local item
	for item in "$@"; do
		[[ ${item} == "${needle}" ]] && return 0
	done
	return 1
}

# Suppression récursive d'une arborescence, en parallèle.
# Sur un dépôt réseau, un `rm -rf` coûte deux allers-retours PAR ENTRÉE (lecture
# d'attribut puis UNLINK) et NFS ne supprime pas en lot : c'est la latence qui
# domine, pas le débit, et 100 000 fichiers prennent des minutes. Plusieurs flux
# en vol transforment des attentes séquentielles en une seule. `-depth` garantit
# qu'un dossier n'est jamais supprimé avant son contenu.
# Repli séquentiel si xargs manque ; le dernier `rm` retire la racine et laisse
# remonter une erreur réelle (droits, E/S) plutôt que de la masquer.
rm_tree() {
	local target=$1
	case ${target} in
	"" | / | /.)
		die "${EX_FAIL}" "refusing to delete '${target}'"
		;;
		*) ;;
	esac
	[[ -e ${target} || -L ${target} ]] || return 0
	if [[ -L ${target} ]]; then
		rm -f -- "${target}"
		return
	fi
	if command -v xargs >/dev/null 2>&1; then
		find "${target}" -mindepth 1 -depth -print0 2>/dev/null |
			xargs -0 -r -n 32 -P 8 rm -rf -- 2>/dev/null || true
	fi
	# Sur NFS, une entrée supprimée pendant qu'un processus la tient encore est
	# renommée en .nfsXXXX puis relâchée un peu plus tard : le répertoire peut
	# redevenir non vide entre deux passes. Trois essais, puis on rend le code
	# au lieu de tuer le run par le piège d'erreurs.
	local -i attempt rc=1
	for attempt in 1 2 3; do
		rm -rf -- "${target}" 2>/dev/null && { rc=0; break; }
		rc=$?
		[[ -e ${target} ]] || { rc=0; break; }
		sleep "${attempt}"
	done
	return "${rc}"
}
