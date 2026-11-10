#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# check.sh — lint + tests. Aucune tolérance : shellcheck --enable=all doit
# sortir sans aucune remontée, y compris les règles de style.
#
# Le point d'entrée est linté avec -x : shellcheck suit les 'source' des
# modules et voit ainsi les variables globales partagées. -P SCRIPTDIR
# résout les directives 'source=' relativement au fichier, pas au CWD.

set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
cd -- "${here}"

status=0

printf '== shellcheck ==\n'
if ! command -v shellcheck >/dev/null 2>&1; then
	printf 'shellcheck absent : lint impossible\n' >&2
	status=1
else
	if ! shellcheck -x -P SCRIPTDIR --enable=all \
		bin/backupsystem \
		check.sh \
		tests/run.sh \
		tests/lib.sh \
		tests/cases/*.sh; then
		status=1
	fi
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
