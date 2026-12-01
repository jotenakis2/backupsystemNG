#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Cas 112 — ce que `make install` pose en plus du binaire : `bsng`, l'icône et
# le lanceur de la TUI.
#
# `bsng` est le nom qu'on tape — les outils livrés portent déjà ce préfixe
# (`bsng-mail`, les scripts du NAS) et la documentation l'écrit. C'est un lien
# RELATIF vers `backupsystem` : une seule version à tenir, et un arbre de
# staging qui reste valide une fois déplacé.
#
# L'icône et l'entrée de bureau ne sont pas de la décoration : sans icône un
# lanceur s'affiche avec un point d'interrogation générique, et sans `Exec`
# correct il n'ouvre rien. La TUI a besoin d'un terminal et des droits, d'où
# `Terminal=true` et `sudo` — ce sont ces deux propriétés que le cas vérifie,
# pas la prose du fichier.
#
# Le cas installe dans un DESTDIR jetable : rien de système n'est touché, et
# l'uninstall doit tout reprendre.

if ! command -v make >/dev/null 2>&1; then
	ok "make absent : l'installation n'est pas vérifiable ici"
	exit 0
fi

stage=${TS}/staging
run_capture make -s -C "${BSNG_ROOT}" install DESTDIR="${stage}" PREFIX=/usr
assert_eq "0" "${RC}" "make install en staging — ${OUTPUT}"

# --- le nom court ---------------------------------------------------------
if [[ ! -L ${stage}/usr/bin/bsng ]]; then
	fail "make install ne pose pas /usr/bin/bsng (lien attendu)"
fi
assert_eq "backupsystem" "$(readlink -- "${stage}/usr/bin/bsng")" \
	"le lien est relatif, donc valide une fois l'arbre déplacé"
run_capture "${stage}/usr/bin/bsng" --version
assert_eq "0" "${RC}" "bsng --version passe par le lien — ${OUTPUT}"
assert_contains "backupsystemNG" "${OUTPUT}" "c'est bien le binaire du projet"

# Les complétions nomment aussi `bsng`, sinon le lien est une coquille vide
# pour quiconque complète à la tabulation.
assert_contains "bsng" "$(cat "${stage}/usr/share/zsh/site-functions/_backupsystem")" \
	"la complétion zsh connaît bsng"
assert_contains "bsng" "$(cat "${stage}/usr/share/bash-completion/completions/backupsystem")" \
	"la complétion bash connaît bsng"

# --- l'icône et le lanceur ------------------------------------------------
for f in "${stage}/usr/share/applications/backupsystemNG.desktop" \
	"${stage}/usr/share/icons/hicolor/scalable/apps/backupsystemNG.svg" \
	"${stage}/usr/share/icons/hicolor/256x256/apps/backupsystemNG.png" \
	"${stage}/usr/share/icons/hicolor/32x32/apps/backupsystemNG.png"; do
	assert_exists "${f}" "installation de ${f#"${stage}/usr/share/"}"
done

entree=${stage}/usr/share/applications/backupsystemNG.desktop
assert_contains "Exec=sudo bsng tui" "$(cat "${entree}")" \
	"le lanceur demande les droits et ouvre la TUI"
assert_contains "Terminal=true" "$(cat "${entree}")" \
	"une TUI ne se lance pas sans terminal"
assert_contains "Icon=backupsystemNG" "$(cat "${entree}")" \
	"l'icône nommée est celle qui est installée"
assert_contains "TryExec=bsng" "$(cat "${entree}")" \
	"un bureau sait si le binaire est là avant de proposer l'entrée"
if command -v desktop-file-validate >/dev/null 2>&1; then
	run_capture desktop-file-validate "${entree}"
	assert_eq "0" "${RC}" "entrée de bureau valide — ${OUTPUT}"
fi

# --- l'uninstall reprend tout --------------------------------------------
run_capture make -s -C "${BSNG_ROOT}" uninstall DESTDIR="${stage}" PREFIX=/usr
assert_eq "0" "${RC}" "make uninstall en staging — ${OUTPUT}"
for f in "${stage}/usr/bin/bsng" "${entree}" \
	"${stage}/usr/share/icons/hicolor/scalable/apps/backupsystemNG.svg" \
	"${stage}/usr/share/icons/hicolor/256x256/apps/backupsystemNG.png"; do
	if [[ -e ${f} || -L ${f} ]]; then
		fail "make uninstall laisse ${f#"${stage}"} derrière lui"
	fi
done
