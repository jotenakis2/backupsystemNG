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
# TMPDIR privé : les bacs à sable et les fichiers volatils des runs de test ne
# doivent jamais croiser ceux d'un run réel (ni entre deux passes).
_tmp_private=$(mktemp -d "${TMPDIR:-/tmp}/bsng-run.XXXXXX")
export TMPDIR=${_tmp_private}
trap 'rm -rf -- "${_tmp_private}"' EXIT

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

if ((pass == 1)); then
	printf '\n1 test réussi, '
else
	printf '\n%s tests réussis, ' "${pass}"
fi
if ((fail == 1)); then
	printf '1 échec\n'
else
	printf '%s échecs\n' "${fail}"
fi
if ((fail > 0)); then
	printf 'échecs : %s\n' "${failed[*]}" >&2
	exit 1
fi
exit 0
