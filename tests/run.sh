#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# run.sh — lance tous les cas de tests. Chaque cas est un processus isolé :
# exit 0 = succès, tout le reste = échec.

set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
BSNG_ROOT=$(cd -- "${here}/.." && pwd -P)
export BSNG_ROOT
export BSNG_BIN="${BSNG_ROOT}/bin/backupsystem"
export BSNG_TESTING=1
export NO_COLOR=1
export TMPDIR=${TMPDIR:-/tmp}

pass=0
fail=0
failed=()

for case_file in "${here}"/cases/*.sh; do
	name=$(basename -- "${case_file}")
	if output=$(bash "${case_file}" 2>&1); then
		printf 'ok    %s\n' "${name}"
		pass=$((pass + 1))
	else
		printf 'FAIL  %s\n' "${name}"
		printf '%s\n' "${output}" | sed 's/^/      /'
		fail=$((fail + 1))
		failed+=("${name}")
	fi
done

printf '\n%s test(s) réussi(s), %s échec(s)\n' "${pass}" "${fail}"
if ((fail > 0)); then
	printf 'échecs : %s\n' "${failed[*]}" >&2
	exit 1
fi
exit 0
