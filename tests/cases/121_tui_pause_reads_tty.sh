#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
# shellcheck disable=SC2016 # les extraits passés à `bash -c` sont évalués DANS le
# sous-shell : leurs ${…} doivent rester littéraux ici.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 121 — « appuyez sur Entrée » lit le TERMINAL, et reprend le premier plan
# quand il appartient à un groupe mort.
#
# Vécu : après une sauvegarde lancée depuis la TUI, l'invite s'affiche et la
# touche Entrée ne fait rien. Deux mécanismes connus de ce dépôt produisent
# exactement ce tableau — l'entrée standard consommée par le run, et le premier
# plan du terminal resté à un groupe disparu (SIGTTIN : le processus s'arrête,
# la console ne répond plus, aucune erreur). La TUI neutralise les deux :
# `_tui_pause` lit /dev/tty, et `_tui_tty_claim` reprend le terminal avant
# chaque lecture comme avant chaque menu.

# --- 1. l'invite lit le terminal, et rend la main quand une ligne arrive -----
out=$(TERM=xterm-256color script -qec "bash -c '
	set -Eeuo pipefail
	lib=\$1 conf=\$2
	for m in util core ui config snapshot dest repo tui-i18n; do source \"\${lib}/\${m}.sh\"; done
	source \"\${lib}/cmd_tui.sh\"
	BSNG_LIB_DIR=\${lib} BSNG_CONFIG_FILE=\${conf} ctx_load
	_tui_icons; tui_i18n_init
	printf \"avant\\n\"
	_tui_pause
	printf \"apres\\n\"
' _ \"${BSNG_ROOT}/lib\" \"${CONF}\"" /dev/null <<<"" 2>&1) || true
case ${out} in
*avant*) ;;
*) fail "le cas n'a pas pu lancer la pause : ${out}" ;;
esac
case ${out} in
*apres*) ;;
*) fail "la pause n'est pas revenue : la lecture n'aboutit pas — ${out}" ;;
esac

# --- 2. la lecture porte sur /dev/tty, pas sur l'entrée standard -------------
pause=$(sed -n '/^_tui_pause() {/,/^}/p' "${BSNG_ROOT}/lib/cmd_tui.sh")
case ${pause} in
*'</dev/tty'*) ;;
*) fail "la pause lit l'entrée standard : un run qui l'a consommée la fige" ;;
esac
case ${pause} in
*_tui_tty_claim*) ;;
*) fail "la pause ne reprend pas le premier plan avant de lire" ;;
esac
case ${pause} in
*_tui_reap_gum*) ;;
*) fail "la pause ne retire pas un gum orphelin avant de lire" ;;
esac

# --- 3. la reprise existe, et ne vole le terminal qu'à un groupe MORT --------
claim=$(sed -n '/^_tui_tty_claim() {/,/^}/p' "${BSNG_ROOT}/lib/cmd_tui.sh")
[[ -n ${claim} ]] || fail "_tui_tty_claim est absente"
case ${claim} in
*'/proc/%d'*) ;;
*) fail "la reprise ne vérifie pas que le groupe de premier plan est mort" ;;
esac
case ${claim} in
*tcsetpgrp*) ;;
*) fail "la reprise ne rend pas le premier plan" ;;
esac

# --- 4. le menu reprend le terminal AVANT de dessiner -----------------------
ordre=$(awk '/^_tui_menu\(\)/,/^}/' "${BSNG_ROOT}/lib/cmd_tui.sh" |
	grep -E '^[[:space:]]*(_tui_tty_claim|_tui_clear|_tui_header)' | head -3 |
	sed 's/^[[:space:]]*\(_tui_[a-z_]*\).*/\1/' | paste -sd' ' -)
case ${ordre} in
"_tui_tty_claim _tui_clear _tui_header") ;;
*) fail "l'ordre du tour de menu est inattendu : ${ordre}" ;;
esac

# --- 5. un gum orphelin de notre groupe est retiré avant la lecture ---------
# C'est LUI qui recevrait les touches : un gum resté en vie après son menu
# garde le terminal en mode brut et lit à notre place — la console affiche son
# invite et ne répond plus.
mkdir -p -- "${TS}/fakebin"
printf '#!/bin/sh\nsleep 60\n' >"${TS}/fakebin/gum"
chmod +x -- "${TS}/fakebin/gum"
# Le script intérieur est écrit à part : une chaîne « bash -c » entre apostrophes
# oblige à fermer la chaîne dès qu'une apostrophe française apparaît (l'envoi,
# l'ordonnanceur), ce qui rendait ce cas illisible.
cat >"${TS}/reap.sh" <<'INNER'
set -Eeuo pipefail
lib=$1
for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
source "${lib}/cmd_tui.sh"
# Les gum de NOTRE groupe seulement : `pgrep -x gum` voit aussi ceux d'un autre
# cas qui tourne en parallèle (le cas 140 en lance un vrai dans un pty), et le
# verdict tombait alors sur le gum du voisin.
moi=$(ps -o pgid= -p "$$" | tr -d ' ')
gums_ici() {
	local p
	for p in $(pgrep -x gum 2>/dev/null || true); do
		[[ $(ps -o pgid= -p "${p}" 2>/dev/null | tr -d ' ') == "${moi}" ]] || continue
		printf '%s ' "${p}"
	done
}
gum &
pid=$!
sleep 0.3
avant=$(gums_ici)
_tui_reap_gum cas
# Le signal est asynchrone : on attend la mort, puis on moissonne. Mesurer 0,3 s
# après l'envoi mesurait l'ordonnanceur — le cas rougissait sous charge, sur un
# zombie que le shell n'avait pas encore récolté.
for _ in $(seq 1 30); do
	st=$(ps -o stat= -p "${pid}" 2>/dev/null | tr -d " ") || st=""
	[[ -z ${st} || ${st} == Z* ]] && break
	sleep 0.1
done
wait "${pid}" 2>/dev/null || true
apres=$(gums_ici)
if [[ -z ${avant} ]]; then
	echo "AUCUN-GUM"
elif [[ -n ${apres} ]]; then
	echo "RESTE:${apres}"
else
	echo "RETIRE"
fi
INNER
out=$(PATH="${TS}/fakebin:${PATH}" TMPDIR="${TS}" bash "${TS}/reap.sh" "${BSNG_ROOT}/lib" 2>&1) || true
case ${out} in
*RETIRE*) ;;
*AUCUN-GUM*) fail "le faux gum n'a pas démarré : ${out}" ;;
*) fail "le gum orphelin n'est pas retiré : ${out}" ;;
esac
case "$(cat -- "${TS}/backupsystemNG-tui.log" 2>/dev/null)" in
*"killed stale gum"*) ;;
*) fail "le retrait n'est pas journalisé" ;;
esac
