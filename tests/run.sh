#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# run.sh — lance tous les cas de tests. Chaque cas est un processus isolé :
# exit 0 = succès, tout le reste = échec.
#
# Les cas tournent en parallèle (BSNG_JOBS, défaut : min(nproc, 8)) parce qu'ils
# sont indépendants : chacun construit son bac à sable dans SON répertoire
# temporaire. Un TMPDIR partagé ne serait pas seulement lent : deux cas
# écriraient dans le même ${TMPDIR}/backupsystem-test, et le cas 18 lit le
# fichier de progression qu'un autre aurait laissé.
#
# BSNG_JOBS=1 rejoue tout séquentiellement : c'est ce qu'on veut pour déboguer
# un cas qui n'échoue que sous charge.
#
# La sortie est réaffichée dans l'ordre des fichiers, pas dans l'ordre d'arrivée.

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

# Sortie des cas en échec, pour la CI : le bac à sable est supprimé en sortie de
# passe, donc un artefact qui lirait TMPDIR ne trouverait rien. Vide = pas
# d'artefact (exécution locale).
BSNG_ARTIFACTS=${BSNG_ARTIFACTS:-}
if [[ -n ${BSNG_ARTIFACTS} ]]; then
	mkdir -p -- "${BSNG_ARTIFACTS}" 2>/dev/null || BSNG_ARTIFACTS=""
fi

# Un cas qui pend bloquerait le gate entier : le délai transforme un blocage en
# échec diagnosticable. Le plus lent tourne en ~30 s ; 300 s ne coupe rien de
# légitime, même sur un runner à deux cœurs.
case_timeout=${BSNG_CASE_TIMEOUT:-300}

jobs=${BSNG_JOBS:-}
if [[ -z ${jobs} ]]; then
	jobs=$(nproc 2>/dev/null || echo 4)
	((jobs > 8)) && jobs=8
fi
((jobs < 1)) && jobs=1

# Un répertoire par cas : il sert de TMPDIR au cas et reçoit sa sortie brute.
work=$(mktemp -d "${TMPDIR}/case.XXXXXX")
trap 'rm -rf -- "${_tmp_private}" "${work}"' EXIT

declare -a names=() dirs=()
declare -A running=()

idx=0
for case_file in "${here}"/cases/*.sh; do
	idx=$((idx + 1))
	name=$(basename -- "${case_file}")
	dir=${work}/$(printf '%03d' "${idx}")
	mkdir -p -- "${dir}"
	names+=("${name}")
	dirs+=("${dir}")

	(
		# « || rc=$? » : sous errexit, un « bash cas » en échec sortait du
		# sous-shell avant l'écriture du fichier, et l'artefact annonçait
		# toujours « code : 1 » quel que soit le vrai code.
		rc=0
		TMPDIR=${dir} timeout "${case_timeout}" bash "${case_file}" >"${dir}/out" 2>&1 || rc=$?
		if ((rc == 124)); then
			printf 'délai de %s s dépassé — cas bloqué\n' "${case_timeout}" >>"${dir}/out"
		fi
		printf '%s\n' "${rc}" >"${dir}/rc"
	) &
	running[$!]=1

	# Plafond de parallélisme : on attend qu'un processus se libère.
	while ((${#running[@]} >= jobs)); do
		wait -n || true
		for pid in "${!running[@]}"; do
			kill -0 "${pid}" 2>/dev/null || unset "running[${pid}]"
		done
	done
done
wait || true

pass=0
fail=0
failed=()
for i in "${!names[@]}"; do
	name=${names[i]}
	dir=${dirs[i]}
	rc=$(cat -- "${dir}/rc" 2>/dev/null) || rc=1
	output=$(cat -- "${dir}/out" 2>/dev/null) || output=""
	if [[ ${rc} == "0" ]]; then
		printf 'ok    %s\n' "${name}"
		pass=$((pass + 1))
	else
		printf 'FAIL  %s\n' "${name}"
		printf '%s\n' "${output}" | sed 's/^/      /'
		if [[ -n ${BSNG_ARTIFACTS} ]]; then
			{
				printf 'cas  : %s\ncode : %s\n\n' "${name}" "${rc}"
				printf '%s\n' "${output}"
			} >"${BSNG_ARTIFACTS}/${name}.log" || true
		fi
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
