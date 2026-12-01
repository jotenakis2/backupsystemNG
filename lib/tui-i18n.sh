# shellcheck shell=bash
#
# TUI en français, CLI en anglais. Ce module ne couvre QUE les menus, questions
# et messages de la TUI : la CLI, le journal, les pages de manuel et le README
# restent anglais, comme le veut la règle de publication. Un run lancé depuis la
# TUI parle donc anglais, exactement comme depuis un terminal — deux
# vocabulaires ne se mélangent pas dans une même ligne.
#
# Les catalogues sont des DONNÉES : share/backupsystemNG/tui/<langue>.conf, une
# paire CLÉ=texte par ligne, lues SANS eval. Un texte qui contient un guillemet,
# un $, un % ou un point-virgule reste du texte.

# Catalogue de la langue choisie, puis l'anglais en repli : une clé absente de
# la traduction rend l'anglais, jamais la clé nue.
declare -gA TUI_I18N=()
declare -gA TUI_I18N_FALLBACK=()
# Langue effectivement chargée, en anglais par défaut : les cas de test la
# lisent (cas 85), et un module qui interroge la langue avant l'init obtient
# une valeur au lieu d'un « unbound variable ».
TUI_LANG="en"

# Répertoire des catalogues. BSNG_SHARE_DIR désigne .../templates : les
# catalogues sont à côté, mais l'arbre du dépôt les range sous share/tui. Le
# premier répertoire qui contient en.conf gagne.
_tui_i18n_dir() {
	local base=${BSNG_LIB_DIR:-/usr/local/lib/backupsystemNG}
	local cand
	for cand in \
		"${BSNG_SHARE_DIR:+${BSNG_SHARE_DIR%/templates}/tui}" \
		"${base%/lib/backupsystemNG}/share/backupsystemNG/tui" \
		"${base%/lib}/share/tui" \
		"/usr/local/share/backupsystemNG/tui" \
		"/usr/share/backupsystemNG/tui"; do
		[[ -n ${cand} && -r ${cand}/en.conf ]] || continue
		printf '%s\n' "${cand}"
		return 0
	done
	printf '%s\n' "${base%/lib/backupsystemNG}/share/backupsystemNG/tui"
}

# Lit un catalogue dans le tableau nommé par $2 (nameref, pas d'eval).
_tui_i18n_read() {
	local file=$1 key value line
	local -n table=$2
	[[ -r ${file} ]] || return 1
	while IFS= read -r line || [[ -n ${line} ]]; do
		[[ -z ${line} || ${line} == '#'* || ${line} != *=* ]] && continue
		key=${line%%=*}
		value=${line#*=}
		key=${key//[[:space:]]/}
		[[ -n ${key} ]] || continue
		# shellcheck disable=SC2004 # nameref : l’indice n’est pas arithmétique
		table["${key}"]=${value}
	done <"${file}"
}

# Langue de la TUI : TUI_LANGUAGE si elle nomme une langue, sinon la locale.
# « auto » et le vide suivent LC_ALL, puis LC_MESSAGES, puis LANG.
tui_language() {
	local want=${CFG[TUI_LANGUAGE]:-auto} loc
	case ${want,,} in
	fr | fr_* | fr.*) printf 'fr\n' && return 0 ;;
	en | en_* | en.*) printf 'en\n' && return 0 ;;
	*) ;;
	esac
	loc=${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}
	case ${loc,,} in
	fr*) printf 'fr\n' ;;
	*) printf 'en\n' ;;
	esac
}

# Charge les catalogues. À appeler une fois, après ctx_load (TUI_LANGUAGE vient
# de la configuration).
tui_i18n_init() {
	local dir lang
	dir=$(_tui_i18n_dir)
	lang=$(tui_language)
	# shellcheck disable=SC2034 # lue par le cas 85 (assert_eq "fr" "${TUI_LANG}") :
	# le lint du programme entier ne voit que le programme, pas les tests.
	TUI_LANG=${lang}
	TUI_I18N=()
	TUI_I18N_FALLBACK=()
	_tui_i18n_read "${dir}/en.conf" TUI_I18N_FALLBACK || true
	if [[ ${lang} != en ]]; then
		# Une traduction incomplète n'est pas une erreur : chaque clé absente
		# retombe sur l'anglais via t_t.
		_tui_i18n_read "${dir}/${lang}.conf" TUI_I18N || true
	fi
}

# Texte de la clé $1, dans la langue de la TUI. Les arguments suivants sont
# passés à printf quand le texte porte des %s.
t_t() {
	local key=$1 text
	shift
	if [[ -n ${TUI_I18N[${key}]:-} ]]; then
		text=${TUI_I18N[${key}]}
	elif [[ -n ${TUI_I18N_FALLBACK[${key}]:-} ]]; then
		text=${TUI_I18N_FALLBACK[${key}]}
	else
		text=${key}
	fi
	if (($# > 0)); then
		# shellcheck disable=SC2059 # la chaîne de format vient de la table de
		# traduction, jamais d'une entrée utilisateur : c'est elle qu'il faut
		# interpréter, pas la recopier telle quelle.
		printf "${text}" "$@"
	else
		printf '%s' "${text}"
	fi
}
