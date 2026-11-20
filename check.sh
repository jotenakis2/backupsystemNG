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
# Les modules sont lintés un par un. Deux familles d'exclusions, très
# différentes — ne pas les confondre :
#
# 1. Artefacts du lint par module (indiscutables, un module seul ne peut pas les
#    éviter) : SC2034 (variable posée ici, lue ailleurs), SC2154 (définie
#    ailleurs), SC1091 (source d'un chemin dynamique).
# 2. Choix de style NON bloquants, mesurés : SC2312 (286), SC2249 (26), SC2016
#    (2). Ce ne sont pas des faux positifs : la règle machine du dépôt les
#    revendique pour le point d'entrée, qui les respecte. Ils sont tolérés pour
#    lib/ parce que les corriger demanderait de réécrire des centaines de
#    conditions, sans changer un comportement. Assumé, pas caché.
#
# Les scripts qui tournent en root sur le NAS (share/nas) sont lintés SANS
# concession de style : une coquille y coûte l'accès au serveur.
LINT_MODULE_EXCLUDES=(-e "SC2034,SC2154,SC2312,SC2249,SC2016")
# Scripts de VM (outils de développement, jamais installés) : mêmes exclusions,
# plus SC2250 (accolades autour de toute variable) — purement cosmétique, et
# 135 occurrences qui masqueraient le reste. Les « ls | grep » ont été corrigés
# (SC2010/SC2012), eux pouvaient mentir sur un nom de fichier exotique.
LINT_VM_EXCLUDES=(-e "SC2034,SC2154,SC2312,SC2249,SC2016,SC2250")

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
	lib/*.sh; then
	status=1
elif ! "${lint_bin}" -P SCRIPTDIR --enable=all -e SC2034,SC2154,SC1091 \
	share/bin/bsng-mail \
	share/nas/*.sh; then
	status=1
elif ! "${lint_bin}" -P SCRIPTDIR --enable=all "${LINT_VM_EXCLUDES[@]}" \
	tests/vm/*.sh; then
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
