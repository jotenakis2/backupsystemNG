#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 118 — la TUI lit par la CLI, elle ne relit pas le dépôt.
#
# Elle a déjà divergé : son tableau des snapshots mesurait chaque arbre par un
# `du` DISTANT (`snap_size_bytes`) au lieu de lire `SIZE_BYTES` dans le
# manifeste, comme le fait `list` — un aller-retour ssh par snapshot, une minute
# d'écran figé sur le titre, et deux vérités pour une même taille.
#
# Ce cas fige la règle : les données de la TUI viennent de commandes CLI.
#   - le tableau des snapshots EST `list` (paginé), plus une réécriture ;
#   - les sélecteurs lisent `list --json` (identifiant, famille, latest) ;
#   - la présence des empreintes vient de `list parts --json`.
# Les primitives du dépôt sont doublées et se signalent : si la TUI les appelle
# encore, le cas rougit.

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde de départ"
id=$(latest_id)

# gum est doublé : `pager` recopie stdin, le reste ne rend rien.
mkdir -p -- "${TS}/fakebin"
cat >"${TS}/fakebin/gum" <<'FAKE'
#!/bin/sh
case ${1:-} in
pager) cat ;;
*) : ;;
esac
exit 0
FAKE
chmod +x -- "${TS}/fakebin/gum"

# --- 1. `list parts --json` dit si le snapshot porte ses empreintes ---------
# Le fichier est posé puis retiré : selon la configuration du bac à sable, les
# empreintes sont calculées ou non, et le cas ne doit pas dépendre du défaut.
: >"${SYSSNAPS}/${id}/checksums.sha256"
parts_json=$(bsng list parts --snapshot "${id}" --part system --json)
case ${parts_json} in
*'"checksums":true'*) ;;
*) fail "list parts --json ne dit pas que les empreintes sont là : ${parts_json}" ;;
esac
rm -f -- "${SYSSNAPS}/${id}/checksums.sha256"
parts_json=$(bsng list parts --snapshot "${id}" --part system --json)
case ${parts_json} in
*'"checksums":false'*) ;;
*) fail "list parts --json ne dit pas l'absence d'empreintes : ${parts_json}" ;;
esac

# --- 2. les sélecteurs lisent `list --json` : trois champs -------------------
# (les libellés d'icônes sont posés en ASCII, hors du bash -c : une apostrophe
# fermerait la chaîne entre quotes simples)
lignes=$(bash -c '
	set -Eeuo pipefail
	lib=$1 conf=$2 bin=$3
	for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_tui.sh"
	BSNG_CONFIG_FILE="${conf}" ctx_load
	TUI_BIN=${bin} TUI_ARGS=(--config "${conf}")
	_tui_snapshot_rows
' _ "${BSNG_ROOT}/lib" "${CONF}" "${BSNG_BIN}" 2>&1) || true
case ${lignes} in
*$'\t'"${id}"$'\t'*) ;;
*) fail "les lignes du sélecteur ne viennent pas de list --json : ${lignes}" ;;
esac
champs=$(printf '%s\n' "${lignes}" | head -n1 | awk -F'\t' '{print NF}')
assert_eq "3" "${champs}" "chaque ligne porte famille, identifiant et latest"

# --- 3. le tableau des snapshots lance `list`, et ne mesure rien ------------
trace="${TS}/appels.log"
: >"${trace}"
cat >"${TS}/fakebin/bsng-faux" <<FAKE
#!/usr/bin/env bash
printf '%s\\n' "\$*" >>"${trace}"
case \$* in
*list*) printf 'NUM SNAPSHOT ID FAMILY STATUS SIZE PARTS MARKER\\n  1 ${id} system success 1 KiB system  yes\\n' ;;
esac
exit 0
FAKE
chmod +x -- "${TS}/fakebin/bsng-faux"

sortie=$(PATH="${TS}/fakebin:${PATH}" bash -c '
	set -Eeuo pipefail
	lib=$1 conf=$2 bin=$3
	for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_tui.sh"
	BSNG_CONFIG_FILE="${conf}" ctx_load
	tui_i18n_init
	TUI_INFO="[i]" TUI_CHECK="[+]" TUI_ERR="[!]" TUI_SNAPS="[S]"
	TUI_BIN=${bin} TUI_ARGS=(--config "${conf}")
	# Doublures : elles se signalent si on les appelle encore.
	snap_size_bytes() { printf "APPEL_SNAP_SIZE_BYTES\n" >&2; return 1; }
	snap_manifest_get() { printf "APPEL_SNAP_MANIFEST\n" >&2; return 1; }
	snap_latest() { printf "APPEL_SNAP_LATEST\n" >&2; return 1; }
	_tui_snapshots </dev/null
' _ "${BSNG_ROOT}/lib" "${CONF}" "${TS}/fakebin/bsng-faux" 2>&1) || true

assert_contains "list" "$(cat -- "${trace}")" "le tableau lance la commande list"
assert_contains "${id}" "${sortie}" "la sortie de list est affichée telle quelle"
case ${sortie} in
*APPEL_SNAP_SIZE_BYTES* | *APPEL_SNAP_MANIFEST* | *APPEL_SNAP_LATEST*)
	fail "la TUI relit encore le dépôt au lieu d'appeler la CLI : ${sortie}"
	;;
*) ;;
esac

printf 'tui : lit par la cli\n'
