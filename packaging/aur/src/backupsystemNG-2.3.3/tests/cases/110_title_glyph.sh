#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

sandbox_init

# Le glyphe « ⧉ » du titre n'est affiché que si le terminal peut le dessiner.
# Ce cas éprouve la DÉCISION, pas le rendu : un faux `fc-list` dit si une police
# fournit le caractère, et un pty dit si l'on est dans un vrai terminal.
#
# Le défaut est toujours le silence : locale UTF-8, vrai terminal (ni `dumb` ni
# `linux`), une police qui fournit le caractère, et pas de `--quiet`.
GLYPH='⧉'
fake=${TS}/fakefont
mkdir -p -- "${fake}"

font_present() {
	cat >"${fake}/fc-list" <<'F'
#!/usr/bin/env bash
printf 'Police Fictive\n'
F
	chmod +x -- "${fake}/fc-list"
}

font_absent() {
	cat >"${fake}/fc-list" <<'F'
#!/usr/bin/env bash
: # aucune police ne fournit le caractère
F
	chmod +x -- "${fake}/fc-list"
}

# Sur un pty : le seul moyen d'obtenir autre chose que « pas de décoration ».
# `script -qec` garde les couleurs et le code de sortie de l'enfant.
titre_pty() {
	OUTPUT=$(env TERM=xterm-256color script -qec \
		"$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" prune --dry-run)" /dev/null 2>&1)
}

refute_glyph() { # $1 = sortie, $2 = ce que le cas éprouve
	if [[ ${1} == *"${GLYPH}"* ]]; then
		fail "${2} : le glyphe est présent alors qu'il ne devrait pas"
	fi
}

# --- 1. hors terminal : aucun glyphe -------------------------------------
run_capture bsng prune --dry-run
assert_eq "0" "${RC}" "prune --dry-run de référence"
refute_glyph "${OUTPUT}" "hors terminal (journal, tube)"

# --- 2. terminal + police : le glyphe ------------------------------------
font_present
PATH="${fake}:${PATH}"
titre_pty
assert_contains "${GLYPH} backupsystemNG" "${OUTPUT}" \
	"terminal et police : le titre porte le glyphe"

# --- 3. aucune police ne le fournit : silence ----------------------------
font_absent
titre_pty
refute_glyph "${OUTPUT}" "aucune police ne fournit le caractère"

# --- 4. console noyau : silence, même avec la police ---------------------
font_present
OUTPUT=$(env TERM=linux script -qec \
	"$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" prune --dry-run)" /dev/null 2>&1)
refute_glyph "${OUTPUT}" "TERM=linux (console noyau, aucun repli de police)"

# --- 5. locale non UTF-8 : silence --------------------------------------
OUTPUT=$(env LC_ALL=C TERM=xterm-256color script -qec \
	"$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" prune --dry-run)" /dev/null 2>&1)
refute_glyph "${OUTPUT}" "locale C"

# --- 6. --quiet : silence, même sur un terminal -------------------------
OUTPUT=$(env TERM=xterm-256color script -qec \
	"$(printf '%q ' "${BSNG_BIN}" --no-color --quiet --config "${CONF}" prune --dry-run)" /dev/null 2>&1)
refute_glyph "${OUTPUT}" "--quiet"

ok "glyphe du titre : terminal + police + UTF-8, sinon silence"
