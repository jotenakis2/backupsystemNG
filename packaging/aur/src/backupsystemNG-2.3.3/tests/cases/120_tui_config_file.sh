#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
# shellcheck disable=SC2016 # les extraits passés à `bash -c` sont évalués DANS le
# sous-shell : leurs ${…} doivent rester littéraux ici, sinon le cas testerait
# les variables du parent.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 120 — la TUI repart d'un écran propre, et on peut lui donner un autre
# fichier de configuration.
#
# Deux demandes de l'utilisateur, deux comportements qui se prouvent :
#   - le menu se redessine sur un écran effacé (sans cela, la sortie de
#     l'action précédente reste au-dessus et l'en-tête sort de l'écran) ;
#   - le sous-menu « configuration » sait charger un autre fichier, le défaut
#     restant backupsystemNG.conf, et un fichier refusé par le contrôle ne
#     prend pas la main.
#
# gum est doublé : `choose` rend l'élément nommé par CHOIX, `input` rend
# GUM_INPUT, `pager` recopie. Les libellés sont posés en ASCII
# (BSNG_TUI_PLAIN=1) pour être comparables.

# Un second fichier valide, dans le même répertoire que le défaut, et un
# troisième que le contrôle doit refuser.
cp -- "${CONF}" "$(dirname -- "${CONF}")/autre.conf"
printf 'BACKUP_SYSTEM=a_peu_pres\n' >"$(dirname -- "${CONF}")/casse.conf"

mkdir -p -- "${TS}/fakebin"
# `choose` répond par le mot cherché (CHOIX="autre.conf"), ou par le premier /
# dernier élément (CHOIX=__first__ / __last__) : les libellés traduits ne
# dépendent ainsi pas de la langue de la machine qui lance le cas.
cat >"${TS}/fakebin/gum" <<'FAKE'
#!/bin/sh
case ${1:-} in
choose)
	shift
	dernier=""
	for a in "$@"; do dernier=$a; done
	case ${CHOIX:-} in
	__first__) printf '%s\n' "${1:-}" ;;
	__last__) printf '%s\n' "${dernier}" ;;
	*)
		for a in "$@"; do
			case $a in
			*"${CHOIX}"*) printf '%s\n' "$a"; exit 0 ;;
			*) : ;;
			esac
		done
		printf '%s\n' "${dernier}"
		;;
	esac
	;;
input) printf '%s\n' "${GUM_INPUT}" ;;
pager) cat ;;
*) : ;;
esac
exit 0
FAKE
chmod +x -- "${TS}/fakebin/gum"
export PATH="${TS}/fakebin:${PATH}"

# tui EN SOUS-SHELL — source les modules, charge la configuration du bac à sable,
# appelle une fonction interne, rend ce qu'elle a laissé derrière elle.
tui() {
	local choix=$1 script=$2 entree=${3:-}
	PATH="${TS}/fakebin:${PATH}" BSNG_TUI_PLAIN=1 CHOIX="${choix}" GUM_INPUT="${entree}" \
		bash -c '
		set -Eeuo pipefail
		lib=$1 bin=$2 conf=$3
		# Les catalogues de la TUI se cherchent à partir de BSNG_LIB_DIR : sans
		# cette ligne la TUI lit ceux du système installé, et les clés neuves de
		# ce cas ne sont pas encore passées par make install.
		BSNG_LIB_DIR=${lib}
		for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
		source "${lib}/cmd_tui.sh"
		BSNG_CONFIG_FILE="${conf}" ctx_load
		TUI_BIN=${bin} TUI_ARGS=(--config "${conf}") TUI_CONF=${conf}
		_tui_icons
		tui_i18n_init
		'"${script}"'
	' _ "${BSNG_ROOT}/lib" "${BSNG_BIN}" "${CONF}" 2>&1
}

# --- 1. l'effacement existe et le menu l'appelle AVANT de dessiner ----------
out=$(bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_tui.sh"
	_tui_clear
' _ "${BSNG_ROOT}/lib" 2>&1) || true
case ${out} in
*$'\033[2J'*$'\033[H'*) ;;
*) fail "l'écran ne s'efface pas (séquence absente) : $(printf '%q' "${out}")" ;;
esac

ordre=$(grep -n '_tui_clear\|_tui_header "\${BSNG_APP}' "${BSNG_ROOT}/lib/cmd_tui.sh" | head -2 | cut -d: -f1 | paste -sd' ' -)
case ${ordre} in
*' '*) ;;
*) fail "le menu n'appelle pas l'effacement avant l'en-tête (lignes : ${ordre})" ;;
esac
[[ $(printf '%s' "${ordre}" | cut -d' ' -f1) -lt $(printf '%s' "${ordre}" | cut -d' ' -f2) ]] ||
	fail "l'effacement arrive après l'en-tête (lignes : ${ordre})"

# --- 2. le menu propose le défaut, les autres .conf, puis un chemin ---------
out=$(tui "__first__" '_tui_config_load; printf "CONF=%s\nOPT=%s\nARGS=%s\n" "${TUI_CONF}" "${OPT_CONFIG:-}" "${TUI_ARGS[*]}"')
case ${out} in
*"CONF=${CONF}"*) ;;
*) fail "le défaut ne laisse pas la session sur son fichier : ${out}" ;;
esac

# --- 3. un autre .conf du répertoire prend la main --------------------------
autre="$(dirname -- "${CONF}")/autre.conf"
out=$(tui "autre.conf" '_tui_config_load; printf "CONF=%s\nARGS=%s\n" "${TUI_CONF}" "${TUI_ARGS[*]}"')
case ${out} in
*"CONF=${autre}"*) ;;
*) fail "le fichier choisi n'est pas devenu la session : ${out}" ;;
esac
case ${out} in
*"--config ${autre}"*) ;;
*) fail "les commandes suivantes ne portent pas le nouveau fichier : ${out}" ;;
esac

# --- 4. un chemin saisi à la main ------------------------------------------
out=$(tui "__last__" '_tui_config_load; printf "CONF=%s\n" "${TUI_CONF}"' "${autre}")
case ${out} in
*"CONF=${autre}"*) ;;
*) fail "la saisie d'un chemin n'est pas retenue : ${out}" ;;
esac

# --- 5. un fichier refusé ne prend pas la main ------------------------------
out=$(tui "casse.conf" '_tui_config_load; printf "CONF=%s\n" "${TUI_CONF}"')
case ${out} in
*"CONF=${CONF}"*) ;;
*) fail "une configuration invalide a été chargée : ${out}" ;;
esac
# Le refus AFFICHE le contrôle de la CLI (anglais, quelle que soit la langue de
# la TUI) : c'est cette sortie qui prouve que le chemin de refus a bien tourné.
case ${out} in
*"must be true or false"*) ;;
*) fail "le refus n'affiche pas le diagnostic du contrôle : ${out}" ;;
esac
