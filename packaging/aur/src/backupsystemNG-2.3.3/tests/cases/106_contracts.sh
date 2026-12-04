#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 106 — les contrats entre les quatre endroits qui redisent la même chose.
#
# L'aide (lib/cli.sh), les deux complétions, le gabarit livré, les manuels et les
# deux CHANGELOG décrivent la même interface. Aucun n'est généré : ce sont quatre
# copies tenues à la main, et elles ont dérivé — trois fois dans la même soirée
# (`init` et ses clés, `--source`, `--layout-map`), plus `--layout-map` qui
# manquait au zsh tandis qu'aucun test ne s'en apercevait.
#
# Ce cas ne juge pas la prose : il vérifie les quatre ensembles qui doivent être
# égaux, parce que leur inégalité est toujours un défaut, jamais un choix.
#
#   1. toute option étiquette de `--help` est offerte par les deux complétions ;
#   2. toute commande listée est offerte par les deux complétions ;
#   3. toute clé connue du binaire figure dans le gabarit livré (et l'inverse) ;
#   4. la version n'existe qu'une fois : binaire, deux manuels, deux CHANGELOG.
#
# Une extraction cassée doit échouer bruyamment : un `grep` qui ne trouve plus
# rien rendrait les quatre contrats verts pour la pire des raisons.

help_text=$(bsng --help) || fail "--help a échoué"

# --- 1. les options ------------------------------------------------------
# Les étiquettes occupent la colonne 3 (`  --snapshot REF  …`) ; la prose est
# plus indentée, donc elle ne peut pas entrer ici par accident.
mapfile -t help_opts < <(printf '%s\n' "${help_text}" | sed -n 's/^  \(--[a-z][a-z0-9-]*\).*/\1/p' | sort -u)
(( ${#help_opts[@]} >= 40 )) ||
	fail "extraction cassée : ${#help_opts[@]} options lues dans --help (40 attendues au moins)"

_check_options() {
	local file=$1 label=$2 o
	local -a have=() missing=()
	local -A seen=()
	[[ -r ${file} ]] || fail "complétion introuvable : ${file}"
	mapfile -t have < <(grep -oE -- '--[a-z][a-z0-9-]*' "${file}" | sort -u)
	(( ${#have[@]} >= 40 )) || fail "${label} : ${#have[@]} options lues, extraction cassée"
	# Comparaison par table, pas par tube : `printf … | grep -q` sous pipefail
	# rend 141 dès que grep sort en premier (EPIPE), et l'option présente était
	# déclarée absente — vert sur une machine, rouge sur le runner.
	for o in "${have[@]}"; do
		seen["${o}"]=1
	done
	for o in "${help_opts[@]}"; do
		[[ -n ${seen[${o}]:-} ]] || missing+=("${o}")
	done
	if (( ${#missing[@]} > 0 )); then
		fail "${label} : options de l'aide absentes — ${missing[*]}"
	fi
}

_check_options "${BSNG_ROOT}/share/completions/_backupsystem" "complétion zsh"
_check_options "${BSNG_ROOT}/share/completions/backupsystem.bash" "complétion bash"

# --- 2. les commandes ----------------------------------------------------
mapfile -t verbs < <(printf '%s\n' "${help_text}" |
	sed -n '/^COMMANDS$/,/^GLOBAL OPTIONS$/p' |
	sed -n 's/^  \([a-z][a-z0-9-]*\)  .*/\1/p' | sort -u)
(( ${#verbs[@]} >= 10 )) || fail "extraction cassée : ${#verbs[@]} commandes lues"

for f in "${BSNG_ROOT}/share/completions/_backupsystem" "${BSNG_ROOT}/share/completions/backupsystem.bash"; do
	for v in "${verbs[@]}"; do
		grep -qE "(^|[^a-z-])${v}([^a-z-]|$)" "${f}" ||
			fail "${f##*/} : commande absente de la complétion — ${v}"
	done
done

# --- 3. les clés de configuration ---------------------------------------
# « connue » se lit sans privilège (cas 105) ; le gabarit est celui qui part
# chez l'utilisateur, donc c'est lui qui doit être complet.
mapfile -t known < <(bsng config help | sed -n 's/^        \([A-Z][A-Z0-9_]*\).*/\1/p' | sort -u)
(( ${#known[@]} >= 40 )) || fail "extraction cassée : ${#known[@]} clés connues"
mapfile -t shipped < <(sed -n 's/^\([A-Z][A-Z0-9_]*\)=.*/\1/p' \
	"${BSNG_ROOT}/share/templates/backupsystemNG.conf" | sort -u)

# Deux tables, aucune comparaison par tube : même piège que dans _check_options
# (grep -q sort en premier, EPIPE, pipefail rend 141, la clé est dite absente).
declare -A known_seen=() shipped_seen=()
for k in "${known[@]}"; do known_seen["${k}"]=1; done
for k in "${shipped[@]}"; do shipped_seen["${k}"]=1; done

for k in "${known[@]}"; do
	[[ -n ${shipped_seen[${k}]:-} ]] ||
		fail "clé connue absente du gabarit livré : ${k} (l'utilisateur ne la découvrira pas)"
done
for k in "${shipped[@]}"; do
	[[ -n ${known_seen[${k}]:-} ]] ||
		fail "clé du gabarit inconnue du binaire : ${k} (elle ne ferait rien)"
done

# --- 4. la version -------------------------------------------------------
version=$("${BSNG_BIN}" --no-color --version | awk '{print $NF}')
[[ ${version} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version illisible : « ${version} »"

for man in "${BSNG_ROOT}/share/man/backupsystem.1" "${BSNG_ROOT}/share/man/backupsystem.fr.1"; do
	grep -qE "^\.TH .*\"backupsystemNG ${version}\"" "${man}" ||
		fail "${man##*/} : en-tête .TH ne porte pas backupsystemNG ${version}"
done
for chg in "${BSNG_ROOT}/CHANGELOG.md" "${BSNG_ROOT}/CHANGELOG-fr.md"; do
	grep -qE "^## ${version}([^0-9.]|$)" < <(head -n 40 "${chg}") ||
		fail "${chg##*/} : l'entrée la plus récente n'est pas ${version}"
done

ok "aide, complétions, gabarit, manuels et CHANGELOG disent la même interface (${#help_opts[@]} options, ${#verbs[@]} commandes, ${#known[@]} clés, v${version})"
