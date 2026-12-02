#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 118 — la liste des snapshots de la TUI ne mesure pas chaque arbre.
#
# `_tui_snapshots` affichait la taille de chaque snapshot par un `du` DISTANT
# (`snap_size_bytes` → `dest_size_bytes`) : un aller-retour par snapshot, sur un
# dépôt en ssh. Avec une vingtaine de snapshots, l'écran restait sur le titre une
# minute sans un mot — vécu au lanceur, menu « Snapshots », avant que le tableau
# n'apparaisse. La CLI, elle, lit `SIZE_BYTES` dans le manifeste depuis
# toujours : la TUI fait maintenant pareil, et `latest` est résolu une fois par
# arbre au lieu d'une fois par snapshot.
#
# Le cas le prouve par substitution : `snap_size_bytes` est remplacé par une
# doublure qui ÉCHOUE et se signale. Si la TUI l'appelait encore, le tableau
# afficherait « 0 B » et la doublure laisserait une trace.

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde de départ"
id=$(latest_id)

# gum est doublé : `pager` recopie stdin, le reste ne fait rien.
mkdir -p -- "${TS}/fakebin"
cat >"${TS}/fakebin/gum" <<'FAKE'
#!/bin/sh
case ${1:-} in
pager) cat ;;
style) shift; while (($#)); do case $1 in --foreground | --padding) shift 2 ;; *) shift ;; esac; done ;;
*) : ;;
esac
exit 0
FAKE
chmod +x -- "${TS}/fakebin/gum"

# Les libellés d'icônes viennent de l'initialisation de la TUI, pas du module :
# ils sont posés ci-dessous en ASCII, pour que le cas ne dépende pas de la police
# (et hors du bash -c : une apostrophe fermerait la chaîne entre quotes simples).
sonde=$(PATH="${TS}/fakebin:${PATH}" bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_tui.sh"
	# La TUI vit sur un contexte chargé : sans lui, SNAP_ROOT est vide et la
	# fonction répondrait « aucun snapshot » — le cas passerait pour la mauvaise
	# raison.
	BSNG_CONFIG_FILE=$2 ctx_load
	tui_i18n_init
	TUI_INFO="[i]" TUI_CHECK="[+]" TUI_ERR="[!]" TUI_SNAPS="[S]"
	# Doublure : elle se signale et échoue, comme un dépôt muet.
	snap_size_bytes() { printf "APPEL_SNAP_SIZE_BYTES\n" >&2; return 1; }
	_tui_snapshots </dev/null
' _ "${BSNG_ROOT}/lib" "${CONF}" 2>&1) || true

assert_contains "${id}" "${sonde}" "le tableau liste le snapshot"
assert_contains "system" "${sonde}" "l'arbre est nommé"
case ${sonde} in
*APPEL_SNAP_SIZE_BYTES*) fail "la TUI mesure encore chaque snapshot par un du distant" ;;
*) ;;
esac
# La taille vient du manifeste : elle est renseignée, pas réduite à zéro.
octets=$(sed -n 's/^SIZE_BYTES=//p' "${SYSSNAPS}/${id}/manifest.env" | head -n1) || octets=""
[[ -n ${octets} ]] || fail "le manifeste ne porte pas SIZE_BYTES : le cas ne prouverait rien"
taille_attendue=$(bash -c 'source "$1/util.sh"; fmt_bytes "$2"' _ "${BSNG_ROOT}/lib" "${octets}")
case ${sonde} in
*"${taille_attendue}"*) ;;
*) fail "la taille du manifeste (${taille_attendue}) n'apparaît pas dans le tableau : ${sonde}" ;;
esac

printf 'tui : liste sans mesure distante\n'
