#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Le 18/11, une coupure Wi-Fi a démonté /media/NAS pendant un run : le fichier de
# journal a disparu sous les pieds du processus, `printf … >>` a renvoyé ENOENT,
# et `set -e` a tué une sauvegarde de 1 h 35 (« échec inattendu, ligne 88 »).
# Un journal est un accessoire : son absence ne doit pas interrompre le travail.

LIB=${BSNG_LIB_DIR:-${BSNG_ROOT}/lib}

# --- _log_file tolère un journal inécrivable ------------------------------
out=$(bash -c '
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	BSNG_LOG_FILE=$2/logs/run.log
	log_info "premier"
	log_info "second"
	echo "LOG:${BSNG_LOG_FILE:-vide}"
' _ "${LIB}" "${TS}/absent" 2>&1)
assert_contains "journal inécrivable" "${out}" "avertissement sur stderr"
assert_contains "LOG:vide" "${out}" "journal désactivé après le premier échec"
n=$(grep -c "journal inécrivable" <<<"${out}" || true)
assert_eq "1" "${n}" "un seul avertissement, pas un par ligne"
# le run continue : les deux messages sont bien sortis
assert_contains "premier" "${out}" "premier message émis"
assert_contains "second" "${out}" "second message émis"

# --- run_cmd garde le code de la commande, pas celui de bash --------------
out2=$(bash -c '
	# shellcheck source=../../lib/util.sh
	source "$1/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "$1/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "$1/core.sh"
	rc=0
	run_cmd "$2/logs/probe.log" "commande banale" bash -c "exit 0" || rc=$?
	echo "RC:${rc}"
' _ "${LIB}" "${TS}/absent" 2>&1)
assert_contains "RC:0" "${out2}" "un journal absent ne change pas le code retour"
assert_contains "journal inécrivable" "${out2}" "journal signalé avant exécution"
if [[ ${out2} == *"a échoué"* ]]; then
	fail "journal absent ne doit pas faire passer la commande pour un échec"
fi

# --- dépôt disparu : échec explicite, pas un faux succès ------------------
rc=0
mkdir -p "${TS}/depot"
(
	# shellcheck source=../../lib/util.sh
	source "${LIB}/util.sh"
	# shellcheck source=../../lib/ui.sh
	source "${LIB}/ui.sh"
	# shellcheck source=../../lib/core.sh
	source "${LIB}/core.sh"
	# shellcheck source=../../lib/dest.sh
	source "${LIB}/dest.sh"
	dest_assert_written "${TS}/depot"
) || rc=$?
assert_eq "0" "${rc}" "dépôt présent : aucune erreur"

rc=0
out3=$(
	(
		# shellcheck source=../../lib/util.sh
		source "${LIB}/util.sh"
		# shellcheck source=../../lib/ui.sh
		source "${LIB}/ui.sh"
		# shellcheck source=../../lib/core.sh
		source "${LIB}/core.sh"
		# shellcheck source=../../lib/dest.sh
		source "${LIB}/dest.sh"
		dest_assert_written "${TS}/disparu/snapshots/2026-01-01T00-00-00Z"
	) 2>&1
) || rc=$?
assert_eq "5" "${rc}" "dépôt disparu : code 5 (EX_BACKUP)"
assert_contains "le dépôt a disparu pendant la sauvegarde" "${out3}" "message explicite"

printf 'dépôt volatile : ok\n'
