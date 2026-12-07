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
# Le second lanceur ouvre la TUI du COMPTE : `--user` (le mode ne se déduit
# jamais de l'uid) et pas de sudo (le mode refuse root). Deux entrées qui
# porteraient le même nom sans dire lequel des deux dépôts elles ouvrent
# seraient un piège.
entree_user=${stage}/usr/share/applications/backupsystemNG-user.desktop
assert_exists "${entree_user}" "le lanceur du mode --user est posé"
assert_contains "Exec=bsng --user tui" "$(cat "${entree_user}")" \
	"le lanceur --user porte l'option"
assert_contains "Terminal=true" "$(cat "${entree_user}")" \
	"la TUI du compte a besoin d'un terminal elle aussi"
if [[ $(cat "${entree_user}") == *"Exec=sudo"* ]]; then
	fail "le lanceur --user ne doit pas élever les droits"
fi
if command -v desktop-file-validate >/dev/null 2>&1; then
	for f in "${entree}" "${entree_user}"; do
		run_capture desktop-file-validate "${f}"
		assert_eq "0" "${RC}" "entrée de bureau valide (${f##*/}) — ${OUTPUT}"
	done
fi

# --- l'uninstall reprend tout --------------------------------------------
run_capture make -s -C "${BSNG_ROOT}" uninstall DESTDIR="${stage}" PREFIX=/usr
assert_eq "0" "${RC}" "make uninstall en staging — ${OUTPUT}"
for f in "${stage}/usr/bin/bsng" "${entree}" "${entree_user}" \
	"${stage}/usr/share/icons/hicolor/scalable/apps/backupsystemNG.svg" \
	"${stage}/usr/share/icons/hicolor/256x256/apps/backupsystemNG.png"; do
	if [[ -e ${f} || -L ${f} ]]; then
		fail "make uninstall laisse ${f#"${stage}"} derrière lui"
	fi
done
