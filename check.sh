#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# check.sh — lint + tests. Aucune tolérance : shellcheck --enable=all doit
# sortir sans aucune remontée, y compris les règles de style.
#
# Depuis 2026-11, la commande `shellcheck` de la machine est shuck 0.2.11 en
# mode compatibilité : codes SCxxxx et suppressions identiques, mais les
# optionnels de style SC2248/SC2249/SC2250/SC2292/SC2312 ne sont pas encore
# émis. Le gate ci-dessous utilise donc `shellcheck-real` (vrai ShellCheck
# 0.11.0) quand il est présent, et échoue plutôt que de valider à vide.
#
# Le point d'entrée est linté avec -x : shellcheck suit les 'source' des
# modules et voit ainsi les variables globales partagées. -P SCRIPTDIR
# résout les directives 'source=' relativement au fichier, pas au CWD.

set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
cd -- "${here}"

status=0

printf '== shellcheck ==\n'
lint_bin=shellcheck-real
if ! command -v "${lint_bin}" >/dev/null 2>&1; then
	printf 'shellcheck-real absent : les optionnels de style (SC2248/2249/2250/2292/2312) ne peuvent pas être vérifiés\n' >&2
	lint_bin=shellcheck
	status=1
fi
if ! command -v "${lint_bin}" >/dev/null 2>&1; then
	printf 'shellcheck absent : lint impossible\n' >&2
	status=1
elif ! "${lint_bin}" -x -P SCRIPTDIR --enable=all \
	bin/backupsystem \
	check.sh \
	tests/run.sh \
	tests/lib.sh \
	tests/cases/*.sh; then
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
