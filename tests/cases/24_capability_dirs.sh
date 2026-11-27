#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : sélection des répertoires fouillés pour les capacités de fichier.
#
# L'attribut security.capability ne peut vivre que sur un exécutable, donc le
# parcours est borné aux emplacements de binaires — `getcap -r /` ne termine pas
# (mesuré : > 120 s, tué) quand la liste bornée prend 0,1 s. Doivent être
# ajoutés les binaires du compte (~/.local/bin, ~/bin) et les répertoires
# visibles des comptes sauvegardés, mais pas les couches d'images de conteneurs
# (chemins à hachage éphémère) ni les caches.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# shellcheck source=../../lib/util.sh
source "${BSNG_ROOT}/lib/util.sh" 2>/dev/null || true
# shellcheck source=../../lib/config.sh
source "${BSNG_ROOT}/lib/config.sh" 2>/dev/null || true
# core.sh : _capability_dirs passe par system_source(), qui y vit. Sans lui, le
# cas échouait sur « system_source: command not found » alors que le produit va
# bien — le binaire charge tous les modules.
# shellcheck source=../../lib/ui.sh
source "${BSNG_ROOT}/lib/ui.sh" 2>/dev/null || true
# shellcheck source=../../lib/core.sh
source "${BSNG_ROOT}/lib/core.sh" 2>/dev/null || true
# shellcheck source=../../lib/cmd_backup.sh
source "${BSNG_ROOT}/lib/cmd_backup.sh" 2>/dev/null || true

# configuration réelle du bac à sable : la validation ne doit signaler que
# CAP_ROOTS, pas le reste
config_load "${CONF}" >/dev/null 2>&1 || true

# le bac à sable fournit ${TS}/home/alice (docs + .cache) : on complète avec ce
# qu'un vrai compte porte
mkdir -p -- "${HOME_SRC}/alice/.local/bin" "${HOME_SRC}/alice/bin" \
	"${HOME_SRC}/alice/.local/share/containers/storage/overlay/abc/diff/usr/bin"

CFG[BSNG_SYSTEM_SOURCE]=${ROOT_SRC}
CFG[DATA_ROOT]=${HOME_SRC}
CFG[DATA_PATHS]="."
CFG[CAP_ROOTS]=""

found=$(_capability_dirs)
absent() { printf '%s\n' "${found}" | grep -qxF -- "$1" && fail "ne devrait pas être fouillé : $1"; return 0; }

assert_contains "/usr/bin" "${found}" "emplacement système"
assert_contains "${HOME_SRC}/alice/.local/bin" "${found}" "binaires du compte"
assert_contains "${HOME_SRC}/alice/bin" "${found}" "${HOME}/bin du compte"
assert_contains "${HOME_SRC}/alice/docs" "${found}" "répertoire visible du compte"
absent "${HOME_SRC}/alice/.cache"
absent "${HOME_SRC}/alice/.local/share/containers/storage"
assert_eq "0" "$(printf '%s\n' "${found}" | grep -c 'containers' || true)" "aucune couche de conteneur"

# CAP_ROOTS : chemins supplémentaires, refusés s'ils n'existent pas
mkdir -p -- "${TS}/exotic"
CFG[CAP_ROOTS]="${TS}/exotic"
found=$(_capability_dirs)
assert_contains "${TS}/exotic" "${found}" "CAP_ROOTS ajouté"

# dédoublonnage : deux fois le même chemin ne doit apparaître qu'une fois
CFG[CAP_ROOTS]="${TS}/exotic ${TS}/exotic"
assert_eq "1" "$(_capability_dirs | grep -cxF "${TS}/exotic")" "CAP_ROOTS dédoublonné"

# validation : un chemin absent est refusé par la configuration
CFG[CAP_ROOTS]="${TS}/nexiste-pas"
verr=$(config_validate relaxed 2>&1 || true)
assert_contains "missing directory" "${verr}" "CAP_ROOTS absent signalé"
CFG[CAP_ROOTS]="relatif"
verr=$(config_validate relaxed 2>&1 || true)
assert_contains "absolute paths" "${verr}" "CAP_ROOTS relatif signalé"
