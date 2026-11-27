#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Racine autorisée des aides serveur : elle vient de la configuration, jamais
# d'un défaut.
#
# Le chemin du NAS de l'auteur était la valeur de repli codée en dur de
# bsng-lock, bsng-rmtree et bsng-verify, et prepare-nas.sh avait un compte par
# défaut. Chez un tiers, ces aides confinaient donc à un chemin inexistant.
# Ce cas tient les quatre propriétés qui remplacent ce défaut :
#   1. l'override de test est appliqué AVANT le refus d'absence de racine
#      (placé après, il rendait l'override inutilisable et cassait le cas 48) ;
#   2. sans racine déclarée, les trois aides refusent en code 4 avec un message ;
#   3. prepare-nas.sh exige --root, absolu et différent de / ;
#   4. la configuration refuse SSH_PATH=/ et les chemins relatifs.
sandbox_init

R=${BSNG_ROOT}/share/nas
ATELIER=${TS}/atelier
depot=${ATELIER}/depot
mkdir -p "${depot}"

# --- 1. l'override de test est honoré (bsng-verify) ------------------------
# Sans cette propriété, tout le reste est intestable : c'est exactement ce qui
# a cassé le cas 48.
run_capture env BSNG_VERIFY_ROOT="${depot}" bash "${R}/bsng-verify.sh" check "${depot}"
assert_eq 4 "${RC}" "verify refuse un dépôt sans empreintes (code 4)"
case ${OUTPUT} in
*"no allowed root"*) fail "l'override BSNG_VERIFY_ROOT est ignoré : ${OUTPUT}" ;;
*) ok "l'override de racine est appliqué avant le contrôle d'absence" ;;
esac

run_capture env BSNG_LOCK_ROOT="${depot}" sh "${R}/bsng-lock.sh" acquire "${depot}"
assert_eq 0 "${RC}" "lock prend le verrou quand la racine est fournie : ${OUTPUT}"

# sans override, mais avec la racine lue sur le disque
run_capture env BSNG_LOCK_ROOT="" sh "${R}/bsng-lock.sh" release "${depot}"

# --- 2. sans racine déclarée : refus explicite, jamais un repli -----------
if [[ -r /etc/bsng-rmtree.root ]]; then
	ok "racine déclarée sur cette machine, refus d'absence non testable ici"
else
	local_check=$(sh "${R}/bsng-rmtree.sh" "${depot}/x" 2>&1) && rc=0 || rc=$?
	assert_eq 4 "${rc}" "rmtree refuse sans racine déclarée"
	assert_contains "no allowed root" "${local_check}" \
		"le refus nomme /etc/bsng-rmtree.root"
	assert_contains "server-setup --apply" "${local_check}" \
		"le refus dit quoi lancer pour réparer"
fi

# --- 3. prepare-nas.sh : arguments obligatoires et validés ---------------
run_capture bash "${R}/prepare-nas.sh"
assert_eq 1 "${RC}" "prepare-nas sans --root refuse"
assert_contains "--root is required" "${OUTPUT}" "le refus nomme --root"

run_capture bash "${R}/prepare-nas.sh" --root relatif/backup
assert_eq 1 "${RC}" "prepare-nas refuse un chemin relatif"
assert_contains "must be an absolute path" "${OUTPUT}" "le refus dit pourquoi"

run_capture bash "${R}/prepare-nas.sh" --root / --user alice
assert_eq 1 "${RC}" "prepare-nas refuse la racine /"
assert_contains "cannot be /" "${OUTPUT}" "le refus dit ce que / casserait"

run_capture bash "${R}/prepare-nas.sh" --root
assert_eq 1 "${RC}" "prepare-nas refuse un --root sans valeur"
assert_contains "needs a value" "${OUTPUT}" "le refus est explicite (pas une sortie muette)"

run_capture bash "${R}/prepare-nas.sh" --bogus
assert_eq 1 "${RC}" "prepare-nas refuse un argument inconnu"
assert_contains "unknown argument" "${OUTPUT}" "le refus nomme l'argument"

run_capture bash "${R}/prepare-nas.sh" --help
assert_eq 0 "${RC}" "--help sort en 0"
assert_contains "--root" "${OUTPUT}" "--help documente la racine"

# --- 4. la configuration refuse une racine qui désactive le confinement --
# `config set` valide le fichier ENTIER : on pose les clés dans un ordre qui
# reste valide à chaque étape (le transport ssh en dernier).
bsng config set DESTINATION /srv/ignored >/dev/null
bsng config set SSH_HOST backup@nas.test >/dev/null
bsng config set SSH_PATH /data/backup/ordi >/dev/null
bsng config set DEST_TRANSPORT ssh >/dev/null

run_capture bsng config set SSH_PATH /
assert_eq 2 "${RC}" "SSH_PATH=/ est refusé"
assert_contains "cannot be the root /" "${OUTPUT}" "le refus nomme le confinement"

run_capture bsng config set SSH_PATH relatif/backup
assert_eq 2 "${RC}" "SSH_PATH relatif est refusé"
assert_contains "must be an absolute path" "${OUTPUT}" "le refus dit pourquoi"

run_capture bsng config set SSH_PATH /data/backup/ordi
assert_eq 0 "${RC}" "un chemin absolu passe : ${OUTPUT}"

ok "racine des aides serveur : override honoré, absence refusée, arguments validés"
