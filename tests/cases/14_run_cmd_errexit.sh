#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312,SC2178,SC2128 # assertions : fonctions et substitutions appelees dans les conditions ; variables scalaires
# shellcheck disable=SC2178,SC2128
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
assert_contains "expected exit code" "${out2}" "avertissement attendu pour code attendu"
assert_contains "RC:7" "${out2}" "code 7 retourne malgre avertissement"

# d) plusieurs codes attendus (rsync : 23 et 24) et un code hors liste reste une erreur
out3=$(bash -c '
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	RUN_CMD_EXPECTED_RC="23,24" run_cmd "" "code24" bash -c "exit 24" || rc=$?
	echo "RC:${rc}"
' _ "${BSNG_LIB_DIR}" 2>&1)
assert_contains "expected exit code" "${out3}" "liste de codes : 24 attendu"
assert_contains "RC:24" "${out3}" "liste de codes : code retourné"
out4=$(bash -c '
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	RUN_CMD_EXPECTED_RC="23,24" run_cmd "" "code1" bash -c "exit 1" || rc=$?
	echo "RC:${rc}"
' _ "${BSNG_LIB_DIR}" 2>&1)
assert_contains "failed (exit code" "${out4}" "code hors liste : erreur signalée"
if [[ ${out4} == *"expected exit code"* ]]; then
	fail "code hors liste ne doit pas être annoncé comme attendu"
fi

# e) _rsync_part : les codes 23/24 de rsync sont annoncés comme attendus (donc
# en avertissement), plus comme un échec — c'est la ligne « [ERR ] rsync … a
# échoué » que l'utilisateur voyait avant le message de transfert partiel.
out5=$(bash -c '
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	# shellcheck source=../../lib/cmd_backup.sh
	source "$1/cmd_backup.sh"
	RSYNC_LOG=""
	rc=0
	_rsync_part "faux rsync" "rsync bidon" bash -c "exit 23" || rc=$?
	echo "RC:${rc}"
' _ "${BSNG_LIB_DIR}" 2>&1)
# Le message vient de la partie, pas de run_cmd : une seule ligne par fait, avec
# le nombre d'entrées et la cause. run_cmd reste générique (cas ci-dessus).
assert_contains "partial transfer" "${out5}" "code 23 annoncé comme transfert partiel"
assert_contains "RC:0" "${out5}" "code 23 non bloquant pour la sauvegarde"
if [[ ${out5} == *"failed (exit code"* ]]; then
	fail "code 23 ne doit pas être annoncé comme un échec : ${out5}"
fi

printf 'run_cmd errexit : ok\n'
