# shellcheck enable=all
# shellcheck shell=bash
#
# utilitaires purs : chaînes, chemins, tailles, dates. Aucune dépendance
# aux autres modules, aucune écriture sur disque.

# true/false tolérants (la config est écrite à la main).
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
	esac
	local -i result=$((num * mult))
	# débordement 64 bits : une valeur absurde ne doit pas désactiver le contrôle
	if ((num > 0 && result <= 0)); then
		return 1
	fi
	printf '%s\n' "${result}"
}

# Octets -> "1.2 GiB" (une décimale, sans dépendance awk).
fmt_bytes() {
	local -i bytes=${1:-0}
	if ((bytes < 1024)); then
		printf '%s B\n' "${bytes}"
		return 0
	fi
	local -a units=(KiB MiB GiB TiB PiB EiB)
	local -i idx=0 div=1024
	while ((idx < 5 && bytes / div >= 1024)); do
		div=$((div * 1024))
		idx=$((idx + 1))
	done
	printf '%s.%s %s\n' "$((bytes / div))" "$(((bytes % div) * 10 / div))" "${units[idx]}"
}

# Date UTC ISO 8601, seconde.
now_utc() {
	local ts
	ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
	printf '%s\n' "${ts}"
}

# Identifiant de snapshot : trié chronologiquement, sans ':' ni espace.
snap_ts() {
	local ts
	ts=$(date -u '+%Y-%m-%dT%H-%M-%SZ')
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

# Vrai si la valeur est un id de snapshot plausible.
is_snap_id() {
	[[ ${1} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z(-[A-Za-z0-9._-]+)?$ ]]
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
