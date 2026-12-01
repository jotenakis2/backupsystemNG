#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
#
# Cas 70 — une sortie, un seul style d'étiquette.
#
# `UI_TAG_STYLE` choisit entre « INFO » nu et « [INFO] » (polices à ligatures).
# Dans `init`, la configuration était lue APRÈS le dépôt des fichiers : les
# lignes « keeping existing » et « file created » sortaient donc au style par
# défaut, et tout le reste au style configuré — deux formats dans une même
# sortie, constaté chez l'utilisateur en `bracket`.
#
# Ce cas lit la sortie des deux côtés : tout est bracketté quand la clé dit
# bracket (l'étape comprise), rien ne l'est quand elle dit plain.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

# Les étiquettes Nues : un mot en capitales suivi d'espaces, sans crochet.
# « [INFO]  » ne matche pas (le crochet ouvrant est le premier caractère).
bare_tags() {
	printf '%s\n' "$1" | grep -cE '^(INFO|WARN|ERROR|OK|DEBUG|>>>) +' || true
}
bracket_tags() {
	printf '%s\n' "$1" | grep -cE '^\[(INFO|WARN|ERROR|OK|DEBUG|>>>)\] +' || true
}

# --- 1. bracket : une seule forme, dès la première ligne --------------------
conf_put UI_TAG_STYLE "bracket"
run_capture bsng init --yes
assert_eq 0 "${RC}" "init en style bracket : ${OUTPUT}"
assert_eq 0 "$(bare_tags "${OUTPUT}")" "aucune étiquette nue quand UI_TAG_STYLE=bracket"
nn=$(bracket_tags "${OUTPUT}")
if ((nn >= 3)); then
	ok "${nn} étiquettes brackettées, dont les lignes de fichiers"
else
	fail "trop peu d'étiquettes brackettées (${nn}) : ${OUTPUT}"
fi
# La bannière « >>> initializing » a été remplacée par le titre horodaté
# (« backupsystemNG … — start … ») : deux annonces du même fait, dont une sans
# l'heure. Ce qui reste à vérifier, c'est qu'elle ne revienne pas.
case ${OUTPUT} in
*">>>"*) fail "la bannière d'étape est revenue en plus du titre : ${OUTPUT}" ;;
*) ok "aucune bannière d'étape : le titre la remplace" ;;
esac

# --- 2. plain : l'autre sens, et aucune crochet qui traîne ------------------
conf_put UI_TAG_STYLE "plain"
run_capture bsng init --yes
assert_eq 0 "${RC}" "init en style plain : ${OUTPUT}"
assert_eq 0 "$(bracket_tags "${OUTPUT}")" "aucune étiquette entre crochets quand UI_TAG_STYLE=plain"
nues=$(bare_tags "${OUTPUT}")
if (( nues >= 3 )); then
	ok "étiquettes nues comme demandé"
else
	fail "aucune étiquette nue alors que le style est plain : ${OUTPUT}"
fi

# --- 3. la simulation s'annonce DEBUG, pas DRY ------------------------------
# L'étiquette d'une ligne de --dry-run dit ce qu'elle est, sur la même largeur
# que [INFO] et [ERROR] : 7 colonnes, aucun décalage de colonne.
run_capture bsng backup --dry-run
assert_eq 0 "${RC}" "backup --dry-run : ${OUTPUT}"
if printf '%s\n' "${OUTPUT}" | grep -qE '^(DEBUG|\[DEBUG\]) '; then
	ok "les lignes de simulation portent l'étiquette DEBUG"
else
	fail "aucune lignes en DEBUG dans la simulation : $(printf '%s' "${OUTPUT}" | head -3 | tr '\n' '|')"
fi
if printf '%s\n' "${OUTPUT}" | grep -qE '^(DRY|\[DRY\]) '; then
	fail "l'ancienne étiquette DRY traîne encore : $(printf '%s' "${OUTPUT}" | grep -E '^(DRY|\[DRY\]) ' | head -2 | tr '\n' '|')"
else
	ok "plus aucune ligne en DRY"
fi

# --- 4. --verbose : même étiquette, et la même couleur qu'[INFO] ------------
# Une seule étiquette pour le plan et pour la trace : « DBG » à côté de
# « DEBUG » se lisait comme un reste. La couleur est celle d'INFO (bleu), pas
# le jaune d'une alerte.
coloured=$(TERM=xterm-256color script -qec \
	"env -u NO_COLOR $(printf '%q ' "${BSNG_BIN}") --config $(printf '%q ' "${CONF}") --verbose backup --dry-run" \
	/dev/null 2>&1) || true
if printf '%s\n' "${coloured}" | grep -q 'DBG'; then
	fail "l'ancienne étiquette DBG subsiste sous --verbose : $(printf '%s' "${coloured}" | grep -m1 'DBG')"
else
	ok "plus aucune étiquette DBG sous --verbose"
fi
info_esc=$(printf '%s' "${coloured}" | grep -o $'\033\[[0-9;]*mINFO' | head -1) || info_esc=""
dbg_esc=$(printf '%s' "${coloured}" | grep -o $'\033\[[0-9;]*mDEBUG' | head -1) || dbg_esc=""
if [[ -n ${info_esc} && -n ${dbg_esc} ]]; then
	# « %q » pour que l'échec affiche la séquence ($'\E[34m') au lieu de la
	# laisser s'appliquer au terminal et de rendre le message illisible.
	assert_eq "$(printf '%q' "${info_esc%INFO}")" "$(printf '%q' "${dbg_esc%DEBUG}")" \
		"la trace porte la même couleur qu'INFO"
else
	fail "séquence de couleur absente (INFO='${info_esc}' DEBUG='${dbg_esc}') : ${coloured:0:120}"
fi

printf 'init : un seul style d étiquette, du premier au dernier message\n'