#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# check.sh — lint + tests. Aucune tolérance : shellcheck --enable=all doit
# sortir sans aucune remontée, y compris les règles de style.
#
# Jusqu'au 2026-11-19, la commande `shellcheck` de la machine était shuck en
# mode compatibilité, qui n'émet pas les optionnels de style
# (SC2248/2249/2250/2292/2312) et perd les erreurs de parsing. Le nom est
# revenu au vrai ShellCheck ; le gate vérifie donc explicitement qu'il parle au
# vrai binaire et échoue plutôt que de valider à vide.
#
# Le point d'entrée est linté avec -x : shellcheck suit les 'source' des
# modules et voit ainsi les variables globales partagées. -P SCRIPTDIR
# résout les directives 'source=' relativement au fichier, pas au CWD.
#
# Mesure (2026-11-20) : -x NE remonte PAS les diagnostics des fichiers sourcés,
# seulement leurs définitions. ~7 400 lignes de lib/ échappaient donc au gate.
# Les modules sont désormais lintés un par un, avec quatre exclusions motivées :
#   SC2034 variables posées dans un module et lues dans un autre
#   SC2154 variables définies ailleurs (même cause)
#   SC2312 substitution de commande dans une condition — style assumé partout
#   SC2249 case sans défaut — les cas couvrent toutes les valeurs possibles
#   SC1091 sources non suivis dans les fichiers de test
#   SC2016 expressions dans des scripts 'sh -c' à quotes simples (volontaire)
# Les scripts du serveur et les outils partagés sont lintés aussi : ils tournent
# en root sur le NAS, une coquille y coûte l'accès.
LINT_MODULE_EXCLUDES=(-e "SC2034,SC2154,SC2312,SC2249,SC1091,SC2016")

set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
cd -- "${here}"

status=0

printf '== shellcheck ==\n'
lint_bin=shellcheck
if ! command -v "${lint_bin}" >/dev/null 2>&1; then
	printf 'shellcheck absent : lint impossible\n' >&2
	status=1
elif ! "${lint_bin}" --version 2>/dev/null | grep -q 'shell script analysis tool'; then
	printf 'shellcheck present but not the real ShellCheck (shuck compat mode): refusing to lint\n' >&2
	status=1
elif ! "${lint_bin}" -x -P SCRIPTDIR --enable=all \
	bin/backupsystem \
	check.sh \
	tests/run.sh \
	tests/lib.sh \
	tests/cases/*.sh; then
	status=1
elif ! "${lint_bin}" -P SCRIPTDIR --enable=all "${LINT_MODULE_EXCLUDES[@]}" \
	lib/*.sh \
	share/bin/bsng-mail \
	share/nas/*.sh; then
	status=1
fi

printf '\n== tests ==\n'
if ! bash tests/run.sh; then
	status=1
fi

if ((status == 0)); then
	printf '\nOK\n'
else
	printf '\nÉCHEC\n' >&2
fi
exit "${status}"
