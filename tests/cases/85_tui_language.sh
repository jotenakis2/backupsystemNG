#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# TUI en français, CLI en anglais.
#
# Ce qui peut casser sans bruit : une clé UTILISÉE par la TUI et absente des
# catalogues (elle s'afficherait telle quelle), une clé ajoutée à l'anglais et
# oubliée en français (repli silencieux, donc invisible), une langue lue ailleurs
# que là où on la règle, et un libellé traduit encore comparé au texte du code
# pour reconnaître un choix — la comparaison échouerait en silence et le menu ne
# ferait plus rien.
sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

TUI_DIR="${BSNG_ROOT}/share/tui"
EN="${TUI_DIR}/en.conf"
FR="${TUI_DIR}/fr.conf"

# --- 1. les deux catalogues portent les mêmes clés -------------------------
keys_of() {
	sed -n 's/^\([a-z0-9_.]*\)=.*/\1/p' "$1" | sort -u
}
keys_of "${EN}" >"${TS}/en.keys"
keys_of "${FR}" >"${TS}/fr.keys"
# Les deux listes viennent du MÊME sed : une clé qui sort de son format
# disparaît des deux côtés, la comparaison est vide et les deux assertions
# passent. La garde de non-vacuité vient donc AVANT (107 clés au catalogue).
assert_eq "1" "$(( $(wc -l <"${TS}/en.keys") >= 100 ? 1 : 0 ))" \
	"l'extraction a trouvé les clés anglaises (au moins 100)"
assert_eq "1" "$(( $(wc -l <"${TS}/fr.keys") >= 100 ? 1 : 0 ))" \
	"l'extraction a trouvé les clés françaises (au moins 100)"
assert_eq "" "$(comm -23 "${TS}/en.keys" "${TS}/fr.keys" | tr '\n' ' ')" \
	"aucune clé anglaise n'est absente du français"
assert_eq "" "$(comm -13 "${TS}/en.keys" "${TS}/fr.keys" | tr '\n' ' ')" \
	"aucune clé française n'existe hors de l'anglais"

# --- 2. toute clé appelée par la TUI existe dans le catalogue --------------
# Les clés dynamiques (`t_t "family.${fam}"`) sortent tronquées : on les écarte,
# la parité ci-dessus les couvre.
grep -oE 't_t "?[a-z][a-z0-9_]*\.[a-z0-9_.]+"?' "${BSNG_ROOT}/lib/cmd_tui.sh" |
	sed 's/^t_t "//; s/^t_t //; s/"$//; s/\.$//' | sort -u >"${TS}/used.keys"
assert_eq "" "$(comm -23 "${TS}/used.keys" "${TS}/en.keys" | tr '\n' ' ')" \
	"toute clé appelée par la TUI est dans le catalogue"
assert_eq "1" "$(( $(wc -l <"${TS}/used.keys") >= 40 ? 1 : 0 ))" \
	"l'extraction a bien trouvé les clés (au moins 40)"

# --- 3. la rétention se lit dans le fichier, pas au clavier ----------------
# Huit questions pour recopier des KEEP_* que `prune` lit déjà faisaient croire
# que la configuration ne s'appliquait pas.
assert_eq "" "$(grep -n 'prune\.\(last\|daily\|weekly\|monthly\)' "${BSNG_ROOT}/lib/cmd_tui.sh" || true)" \
	"la TUI ne redemande plus la politique de rétention"
assert_contains 'prune --dry-run --yes' "$(grep -A12 '^_tui_prune() {' "${BSNG_ROOT}/lib/cmd_tui.sh")" \
	"l'aperçu précède toujours la suppression"

# --- 4. plus aucun choix n'est reconnu par son libellé ---------------------
# `case ${x#*  } in "System")` marchait tant que le libellé était anglais.
assert_eq "" "$(grep -nE 'case \$\{(choice|mode|action|ck|part_choice)#\*  \} in' \
	"${BSNG_ROOT}/lib/cmd_tui.sh" || true)" \
	"les choix sont décodés par position, pas par libellé"

# --- 5. catalogue en mémoire : traduction, repli, clé inconnue -------------
BSNG_LIB_DIR=${BSNG_ROOT}/lib
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/util.sh"
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/config.sh"
# shellcheck source=/dev/null
source "${BSNG_LIB_DIR}/tui-i18n.sh"

CFG[TUI_LANGUAGE]=fr
tui_i18n_init
assert_eq "fr" "${TUI_LANG}" "la langue demandée est retenue"
assert_eq "Sauvegarder" "$(t_t menu.backup)" "clé traduite"
assert_eq "échec (code 4)" "$(t_t run.failed 4)" "un %s du catalogue reçoit son argument"
assert_eq "nope.nope" "$(t_t nope.nope)" "clé inconnue : rendue telle quelle, jamais vide"

CFG[TUI_LANGUAGE]=en
tui_i18n_init
assert_eq "Backup" "$(t_t menu.backup)" "anglais forcé"

# Une traduction incomplète : le français d'un côté, l'anglais en repli de
# l'autre. On fabrique un catalogue fr privé de menu.quit.
mkdir -p "${TS}/share/templates" "${TS}/share/tui"
cp -- "${EN}" "${TS}/share/tui/en.conf"
grep -v '^menu.quit=' "${FR}" >"${TS}/share/tui/fr.conf"
BSNG_SHARE_DIR="${TS}/share/templates"
CFG[TUI_LANGUAGE]=fr
tui_i18n_init
assert_eq "Quit" "$(t_t menu.quit)" "clé absente du français : repli anglais"
assert_eq "Restaurer" "$(t_t menu.restore)" "le reste du catalogue est bien traduit"

# --- 6. « auto » suit la locale -------------------------------------------
CFG[TUI_LANGUAGE]=auto
assert_eq "fr" "$(LC_ALL=fr_FR.UTF-8 tui_language)" "auto : locale française"
assert_eq "en" "$(LC_ALL=C tui_language)" "auto : locale C = anglais"
CFG[TUI_LANGUAGE]=fr
assert_eq "fr" "$(LC_ALL=C tui_language)" "une langue explicite gagne sur la locale"

# --- 7. la clé de configuration est tenue par le chargeur ------------------
run_capture bsng config get TUI_LANGUAGE
assert_eq "0" "${RC}" "config get TUI_LANGUAGE"
assert_eq "auto" "${OUTPUT}" "défaut : auto"
run_capture bsng config set TUI_LANGUAGE de
assert_eq "2" "${RC}" "langue sans catalogue : refusée"
assert_contains "auto, fr or en" "${OUTPUT}" "le refus nomme les langues livrées"
run_capture bsng config set TUI_LANGUAGE fr
assert_eq "0" "${RC}" "langue livrée : acceptée"

ok "TUI traduite, repli anglais, langue tenue par la configuration"
