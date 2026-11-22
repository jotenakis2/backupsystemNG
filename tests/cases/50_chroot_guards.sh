#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : chroot dans un système restauré — les garde-fous.
#
# Le chroot lui-même est prouvé en VM (il faut root et un vrai système à
# l'intérieur). Ici on éprouve ce qui doit refuser AVANT de monter quoi que ce
# soit : sans ces gardes, un --to mal saisi ouvre un chroot stérile et l'on croit
# à une restauration ratée.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- sans --to : usage ---------------------------------------------------
run_capture bsng chroot
assert_eq "2" "${RC}" "chroot sans --to => usage (2)"
assert_contains "--to" "${OUTPUT}" "l'option manquante est nommée"

# --- répertoire absent ---------------------------------------------------
run_capture bsng chroot --to "${TS}/absent"
assert_eq "4" "${RC}" "répertoire absent => 4"
assert_contains "directory missing" "${OUTPUT}" "la cause est nommée"

# --- refus sur la racine -------------------------------------------------
run_capture bsng chroot --to /
assert_eq "2" "${RC}" "chroot --to / => usage (2)"
assert_contains "already the running system" "${OUTPUT}" "le refus explique pourquoi"

# --- un dossier qui n'est pas un système ---------------------------------
mkdir -p -- "${TS}/pas-un-systeme/etc"
run_capture bsng chroot --to "${TS}/pas-un-systeme"
assert_eq "4" "${RC}" "sans /bin/sh => 4"
assert_contains "/bin/sh is missing" "${OUTPUT}" "le manque est nommé"
assert_contains "restored root" "${OUTPUT}" "le message dit quoi indiquer à la place"

# --- --shell inexistant : refus avant d'entrer ---------------------------
SYST="${TS}/systeme"
mkdir -p -- "${SYST}/bin" "${SYST}/etc" "${SYST}/proc" "${SYST}/sys" "${SYST}/dev" "${SYST}/run"
cp -f /bin/sh "${SYST}/bin/sh" 2>/dev/null || ln -sf /bin/sh "${SYST}/bin/sh"
run_capture bsng chroot --to "${SYST}" --shell /bin/zsh-inexistant
# le binaire /bin/sh copié est dynamique : selon la plateforme, le refus vient de
# --shell (4) ou du lancement. Les deux sont acceptables ici ; ce qui ne l'est
# pas, c'est un succès silencieux.
if [[ ${RC} == 0 ]]; then
	fail "chroot avec un interpréteur inexistant a réussi"
fi
assert_contains "zsh-inexistant" "${OUTPUT}" "l'interpréteur demandé est nommé"

printf 'chroot : ok\n'
