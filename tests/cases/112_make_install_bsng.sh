#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Cas 112 — `make install` pose `bsng`, le nom qu'on tape.
#
# Les outils livrés portent déjà ce préfixe (`bsng-mail`, et les scripts du
# NAS) et la documentation écrit `bsng`. Installer un second binaire
# reviendrait à tenir deux fichiers en phase ; c'est donc un lien vers
# `backupsystem`, et un lien RELATIF pour qu'un arbre de staging reste valide
# une fois déplacé.
#
# Le cas installe dans un DESTDIR jetable : rien de système n'est touché, et
# l'uninstall doit retirer le lien comme le reste.

if ! command -v make >/dev/null 2>&1; then
	ok "make absent : le lien d'installation n'est pas vérifiable ici"
	exit 0
fi

stage=${TS}/staging
run_capture make -s -C "${BSNG_ROOT}" install DESTDIR="${stage}" PREFIX=/usr
assert_eq "0" "${RC}" "make install en staging — ${OUTPUT}"

if [[ ! -L ${stage}/usr/bin/bsng ]]; then
	fail "make install ne pose pas /usr/bin/bsng (lien attendu)"
fi
assert_eq "backupsystem" "$(readlink -- "${stage}/usr/bin/bsng")" \
	"le lien est relatif, donc valide une fois l'arbre déplacé"

# Le lien sert vraiment : c'est le même binaire qui répond.
run_capture "${stage}/usr/bin/bsng" --version
assert_eq "0" "${RC}" "bsng --version passe par le lien — ${OUTPUT}"
assert_contains "backupsystemNG" "${OUTPUT}" "c'est bien le binaire du projet"

# Les complétions nomment aussi `bsng`, sinon le lien est une coquille vide
# pour quiconque complète à la tabulation.
assert_contains "bsng" "$(cat "${stage}/usr/share/zsh/site-functions/_backupsystem")" \
	"la complétion zsh connaît bsng"
assert_contains "bsng" "$(cat "${stage}/usr/share/bash-completion/completions/backupsystem")" \
	"la complétion bash connaît bsng"

run_capture make -s -C "${BSNG_ROOT}" uninstall DESTDIR="${stage}" PREFIX=/usr
assert_eq "0" "${RC}" "make uninstall en staging — ${OUTPUT}"
if [[ -e ${stage}/usr/bin/bsng || -L ${stage}/usr/bin/bsng ]]; then
	fail "make uninstall laisse /usr/bin/bsng derrière lui"
fi
