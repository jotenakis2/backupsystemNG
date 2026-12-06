#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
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

# --- 7. la cause système accompagne un échec de création -------------------
# Un lien mort (ou un fichier d'un autre type) : `-f` est faux, `mkdir` échoue
# en EEXIST, `-d` est faux. L'ancien message ne disait que « cannot create the
# lock » — ni la raison, ni même que le chemin était occupé par autre chose
# qu'un répertoire. C'est cette raison qui distingue un dépôt abîmé d'un export
# en lecture seule, et elle est la seule chose qui reste quand le run meurt
# avant d'avoir un journal.
ln -sfn -- "${TS}/nulle-part" "${depot}/.backupsystem/lock"
run_capture lock "${depot}"
assert_eq "1" "${RC}" "chemin occupé par un lien mort : échec (${RC})"
assert_contains "[ERROR] cannot create the lock" "${OUTPUT}" "l'échec reste étiqueté"
# La forme du message système n'est pas au contrat : GNU coreutils dit
# « File exists », uutils (Ubuntu 26.04) « Already exists » sur ce chemin.
# Ce qui est éprouvé, c'est que la raison de mkdir soit REPORTÉE — le bug
# d'origine était un message sans cause, pas une traduction.
assert_contains "(mkdir:" "${OUTPUT}" "la cause du système est nommée"
rm -f -- "${depot}/.backupsystem/lock"

exit 0
