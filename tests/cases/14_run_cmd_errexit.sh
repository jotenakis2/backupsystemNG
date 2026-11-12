#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312,SC2178,SC2128 # assertions : fonctions et substitutions appelees dans les conditions ; variables scalaires
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# libs nécessaires
BSNG_LIB_DIR=${BSNG_ROOT}/lib
# shellcheck source=../../lib/util.sh
source "${BSNG_LIB_DIR}/util.sh"
# shellcheck source=../../lib/ui.sh
source "${BSNG_LIB_DIR}/ui.sh"
# shellcheck source=../../lib/core.sh
source "${BSNG_LIB_DIR}/core.sh"

# a) sans errexit dans l'appelant : run_cmd dans un || ne doit pas tuer le shell
out=$(bash -c '
	set +e
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	f() {
		local rc=0
		run_cmd "" "test" false || rc=$?
		false
		echo REACHED
	}
	f
' _ "${BSNG_LIB_DIR}")
rc=$?
assert_eq "0" "${rc}" "sous-bash sans errexit doit survivre"
assert_contains "REACHED" "${out}" "REACHED doit etre affiche"

# b) run_cmd retourne bien le code de la commande
rc=0
run_cmd "" "exit7" bash -c 'exit 7' || rc=$?
assert_eq "7" "${rc}" "run_cmd doit retourner le code de la commande"

# c) RUN_CMD_EXPECTED_RC attendu produit un avertissement non bloquant et retourne 7
out2=$(bash -c '
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	RUN_CMD_EXPECTED_RC=7 run_cmd "" "exit7" bash -c "exit 7" || rc=$?
	echo "RC:${rc}"
' _ "${BSNG_LIB_DIR}" 2>&1)
rc=$?
assert_contains "attendu" "${out2}" "avertissement attendu pour code attendu"
assert_contains "RC:7" "${out2}" "code 7 retourne malgre avertissement"

printf 'run_cmd errexit : ok\n'
