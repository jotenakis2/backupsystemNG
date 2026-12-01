#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# check.sh — lint + tests. Aucune tolérance : shellcheck --enable=all doit
# sortir sans aucune remontée, y compris les règles de style.
#
# Usage :
#   ./check.sh            lint + tous les tests (le gate)
#   ./check.sh --lint     lint seul (quelques secondes)
#   ./check.sh --tests    tests seuls (variables de BSNG_JOBS)
#   ./check.sh --fast     lint + un filet de 8 cas (une vingtaine de secondes)
#   ./check.sh --only 26,55,82
#                         lint + les cas nommés (préfixe de nom)
#
# --fast est un FILET, pas une validation (≈ 20 s). Il couvre la suppression,
# les exclusions, la réparation de « latest », la mesure des fichiers écrits et
# le schéma du manifeste. Selon ce qu'on touche, viser avec --only :
# sauvegarde/restauration → 03,55,58 · vérification → 09,77 · archivage → 06,82 ·
# transport ssh → 29,46 · mise en page → 11,18. Le gate complet reste dû avant
# une publication, un changement de manifeste ou du transport.
#
# Jusqu'au 2026-11-19, la commande `shellcheck` de la machine était shuck en
# mode compatibilité, qui n'émet pas les optionnels de style
# (SC2248/2249/2250/2292/2312) et perd les erreurs de parsing. Le nom est
# revenu au vrai ShellCheck ; le gate vérifie donc explicitement qu'il parle au
# vrai binaire et échoue plutôt que de valider à vide.
#
# Mesure (2026-11-20) : -x NE remonte PAS les diagnostics des fichiers sourcés,
# seulement leurs définitions. ~7 400 lignes de lib/ échappaient donc au gate.
# Les modules sont lintés un par un. Deux familles d'exclusions, très
# différentes — ne pas les confondre :
#
# 1. Artefacts du lint par module (indiscutables, un module seul ne peut pas les
#    éviter) : SC2034 (variable posée ici, lue ailleurs), SC2154 (définie
#    ailleurs), SC1091 (source d'un chemin dynamique), SC2329 (fonction jamais
#    appelée : les doublures de test, chargées par PATH).
# 2. Choix de style NON bloquants, mesurés : SC2312 (286), SC2249 (26), SC2016
#    (2). Ce ne sont pas des faux positifs : la règle machine du dépôt les
#    revendique pour le point d'entrée, qui les respecte. Ils sont tolérés pour
#    lib/ parce que les corriger demanderait de réécrire des centaines de
#    conditions, sans changer un comportement. Assumé, pas caché.
#
# Les scripts qui tournent en root sur le NAS (share/nas) sont lintés SANS
# concession de style : une coquille y coûte l'accès au serveur.
#
# Performance : le point d'entrée n'est PAS linté avec -x. Il ne fait que
# définir six variables et appeler main() ; -x y forçait le parse complet des
# 14 modules (49 s) pour les relinter juste après (12 s). Sans -x, il coûte
# 0,1 s, au prix de deux exclusions (SC1091, SC2034) qui sont exactement ce que
# -x servait à éviter. Les cinq passes sont indépendantes : elles tournent en
# parallèle et leurs codes se cumulent.
LINT_ENTRY_EXCLUDES=(-e "SC1091,SC2034")
# Le harnais (check.sh, tests/lib.sh) n'a aucune raison d'avoir besoin des
# exclusions des cas : il ne définit pas de globales lues ailleurs. Une faute de
# frappe sur une variable y serait donc un vrai défaut, et doit rester visible.
LINT_HARNESS_EXCLUDES=(-e "SC1091")
# SC2312 : le harnais passe des substitutions en argument d'assertion
# (`assert_eq "0000" "$(umask)" …`) ; le statut de la substitution n'est pas
# le signal, l'assertion l'est. Toléré ici une fois plutôt qu'en tête de
# chaque cas de test : 539 occurrences mesurées, 305 d'entre elles sont des
# assertions. Les modules portent la même tolérance (LINT_MODULE_EXCLUDES).
LINT_TEST_EXCLUDES=(-e "SC1091,SC2034,SC2154,SC2312,SC2329")
LINT_MODULE_EXCLUDES=(-e "SC2034,SC2154,SC2329,SC2312")
LINT_SHARE_EXCLUDES=(-e "SC2034,SC2154,SC1091")
# Scripts de VM (outils de développement, jamais installés) : mêmes exclusions
# que les modules, plus SC2250 (accolades autour de toute variable) — purement
# cosmétique, et 135 occurrences qui masqueraient le reste. Les « ls | grep »
# ont été corrigés (SC2010/SC2012), eux pouvaient mentir sur un nom exotique.
LINT_VM_EXCLUDES=(-e "SC2034,SC2154,SC2312")

set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
cd -- "${here}"

# Filet rapide : cinq cas courts qui attrapent le plus vite une régression de
# comportement ou de mise en page. Mesuré sur la machine de l'auteur (cas seul) :
# 38 → 5 s · 07 → 9 s · 54 → 9 s · 43 → 11 s · 26 → 14 s. Les cas lourds
# (03 backup+restore → 31 s, 09 verify → 36 s, 58 couverture → 24 s) se
# demandent nommément : --only 03,55,58.
FAST_CASES="07 26 38 43 54"

mode=all
fast_cases=""
case ${1:-} in
"") ;;
--lint) mode=lint ;;
--tests) mode=tests ;;
--fast)
	mode=all
	fast_cases=${FAST_CASES}
	;;
--only)
	mode=all
	fast_cases=${2:-}
	if [[ -z ${fast_cases} ]]; then
		printf '--only demande une liste de cas (ex. 26,55,82)\n' >&2
		exit 2
	fi
	;;
-h | --help)
	printf 'usage : %s [--lint|--tests|--fast|--only LIST]\n' "${0##*/}" >&2
	exit 0
	;;
*)
	printf 'argument inconnu : %s (attendu --lint, --tests, --fast, --only)\n' "$1" >&2
	exit 2
	;;
esac

status=0

# --- lint ---------------------------------------------------------------
if [[ ${mode} != "tests" ]]; then
	printf '== shellcheck ==\n'
	lint_bin=shellcheck
	# La version est lue UNE fois, hors de la condition : un « cmd | grep -q »
	# ou une substitution de processus dans un `elif` rend la garde elle-même
	# fragile (SC2312), et cette garde existe pour attraper les gardes molles.
	lint_version=""
	if command -v "${lint_bin}" >/dev/null 2>&1; then
		lint_version=$("${lint_bin}" --version 2>/dev/null) || lint_version=""
	fi
	if ! command -v "${lint_bin}" >/dev/null 2>&1; then
		printf 'shellcheck absent : lint impossible\n' >&2
		status=1
	elif [[ ${lint_version} != *"shell script analysis tool"* ]]; then
		printf 'shellcheck present but not the real ShellCheck (shuck compat mode): refusing to lint\n' >&2
		status=1
	else
		# Une passe par famille de fichiers, toutes en parallèle. Leurs sorties
		# sont recopiées telles quelles (shellcheck écrit sur stdout et stderr),
		# et le code agrégé décide.
		tmp_lint=$(mktemp -d) || {
			printf 'répertoire temporaire impossible\n' >&2
			exit 1
		}
		trap 'rm -rf -- "${tmp_lint}"' EXIT

		run_lint() {
			local tag=$1
			shift
			"${lint_bin}" -P SCRIPTDIR --enable=all "$@" \
				>"${tmp_lint}/${tag}.out" 2>&1 || echo "${tag}" >"${tmp_lint}/${tag}.rc"
		}

		pids=()
		run_lint entry "${LINT_ENTRY_EXCLUDES[@]}" bin/backupsystem &
		pids+=($!)
		run_lint harness "${LINT_HARNESS_EXCLUDES[@]}" check.sh tests/lib.sh &
		pids+=($!)
		# tests/lib.sh figure aussi ici : shellcheck n'évalue SC2311 (set -e
		# désactivé dans une substitution) qu'en voyant le fichier qui pose
		# l'errexit. Sans lui, chaque cas isolé produirait cinq faux positifs.
		run_lint tests "${LINT_TEST_EXCLUDES[@]}" tests/run.sh tests/lib.sh tests/cases/*.sh tests/bin/* &
		pids+=($!)
		run_lint modules "${LINT_MODULE_EXCLUDES[@]}" lib/*.sh &
		pids+=($!)
		# La complétion bash est un programme, pas un document : livrée aux
		# utilisateurs, elle a longtemps échappé au lint parce que son nom ne
		# finit pas par « .sh » (27 remontées le jour où on l'a branchée).
		run_lint share "${LINT_SHARE_EXCLUDES[@]}" share/bin/bsng-mail share/nas/*.sh \
			share/completions/*.bash &
		pids+=($!)
		run_lint vm "${LINT_VM_EXCLUDES[@]}" tests/vm/*.sh &
		pids+=($!)
		for pid in "${pids[@]}"; do
			wait "${pid}" || true
		done

		# Réaffichage dans un ordre stable, indépendant de l'ordre d'arrivée.
		for tag in entry harness tests modules share vm; do
			cat -- "${tmp_lint}/${tag}.out"
			if [[ -f ${tmp_lint}/${tag}.rc ]]; then
				status=1
			fi
		done
	fi
fi

# --- tubes qui mentent ---------------------------------------------------
# `producteur | grep -q` sous pipefail rend 141 dès que grep sort au premier
# résultat : le producteur prend un SIGPIPE et le tube entier est en échec.
# Un test « présent / absent » répond alors FAUX — vert sur une machine au
# repos, rouge sur un runner chargé — et dans lib/ l'outil se trompe lui-même
# (compte absent d'un groupe, clé crue inconnue). Le motif est interdit : un
# herestring (`grep -q PAT <<<"${var}"`) ou une substitution de processus
# (`grep -q PAT < <(cmd)`) font le même travail sans tuyau.
#
# Le motif est écrit avec une classe d'un caractère pour ne pas se dénoncer
# lui-même : ce fichier contient « gr[e]p », que l'expression ne reconnaît pas.
if [[ ${mode} != "tests" ]]; then
	printf '\n== tubes vers grep -q ==\n'
	tubes=$(grep -rnE --include='*.sh' --exclude-dir=.git -- "\|[[:space:]]*gr[e]p[[:space:]]+-[a-zA-Z]*q" . 2>/dev/null |
		grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
	if [[ -n ${tubes} ]]; then
		printf '%s\n' "${tubes}"
		printf 'un tube vers grep -q ment sous pipefail (SIGPIPE, code 141) :\n' >&2
		printf 'un herestring (<<<) ou une substitution de processus (< <(cmd)) font le même\n' >&2
		printf 'travail sans tuyau ; le producteur ne meurt plus du SIGPIPE\n' >&2
		status=1
	fi
fi

# --- tests --------------------------------------------------------------
if [[ ${mode} != "lint" ]]; then
	printf '\n== tests ==\n'
	if ! BSNG_CASES="${fast_cases}" bash tests/run.sh; then
		status=1
	fi
fi

if ((status == 0)); then
	printf '\nOK\n'
else
	printf '\nÉCHEC\n' >&2
fi
exit "${status}"
