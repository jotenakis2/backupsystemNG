#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : le script serveur bsng-lock.sh, exécuté POUR DE VRAI.
#
# Leçon qui a motivé ce cas : les cas 29/46 simulent bsng-lock dans le faux ssh,
# donc le vrai script n'était jamais exécuté — et il refusait tous les chemins
# absolus (le « / » initial produisait un composant vide, rejeté comme « .. »).
# Un verrou impossible à prendre ne se voyait dans aucun test.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

script=${BSNG_ROOT}/share/nas/bsng-lock.sh
[[ -x ${script} ]] || fail "script absent ou non exécutable : ${script}"

racine=${TS}/serveur
depot=${racine}/ordi
mkdir -p -- "${depot}"

lock() { BSNG_LOCK_ROOT=${racine} "${script}" acquire "$@"; }

# --- 1. chemin absolu sous la racine : accepté -----------------------------
run_capture lock "${depot}"
assert_eq "0" "${RC}" "chemin absolu accepté : ${OUTPUT}"
assert_is_dir "${depot}/.backupsystem/lock" "le verrou est un répertoire"

# --- 2. deuxième prise : déjà tenu, code 3 --------------------------------
run_capture lock "${depot}"
assert_eq "3" "${RC}" "verrou déjà tenu => code 3"
assert_contains "[ERROR] lock already held" "${OUTPUT}" "message explicite, étiqueté"
rmdir -- "${depot}/.backupsystem/lock"

# --- 3. chemins refusés ----------------------------------------------------
for mauvais in "${racine}/../ailleurs" "${racine}/ordi/../../etc" "relatif/depot" "${racine}"; do
	if [[ ${mauvais} == "${racine}" ]]; then
		continue # la racine elle-même est légitime
	fi
	run_capture lock "${mauvais}"
	assert_eq "4" "${RC}" "chemin refusé : ${mauvais}"
done

# --- 4. hors racine : refusé même si le dossier existe --------------------
externe=${TS}/hors-racine
mkdir -p -- "${externe}"
run_capture lock "${externe}"
assert_eq "4" "${RC}" "dossier hors racine refusé"
assert_contains "outside the allowed root" "${OUTPUT}" "la cause est nommée"
assert_missing "${externe}/.backupsystem/lock" "rien n'a été créé hors racine"

# --- 5. un lien intermédiaire ne contourne pas le confinement -------------
mkdir -p -- "${TS}/externe2"
ln -sfn -- "${TS}/externe2" "${racine}/lien"
run_capture lock "${racine}/lien"
assert_eq "4" "${RC}" "lien symbolique sortant refusé"
assert_missing "${TS}/externe2/.backupsystem/lock" "le lien n'a pas servi de porte"

# --- 6. usage -------------------------------------------------------------
run_capture env BSNG_LOCK_ROOT="${racine}" "${script}"
assert_eq "2" "${RC}" "sans argument : usage (code 2)"

exit 0
