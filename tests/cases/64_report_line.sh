#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 64 — un message capturé ne doit jamais réécrire la ligne qui l'affiche.
#
# Défaut constaté : `doctor` affichait «  ERROR] ssh transport » au lieu de
# « [ERROR] ssh transport ». Ce n'était ni la police ni le terminal : le message
# d'erreur de ssh contient un RETOUR CHARIOT, et un CR au milieu d'une ligne
# renvoie le curseur en colonne 0 — la suite du message se réécrit par-dessus le
# début de la ligne, étiquette comprise.
#
# Contrat : ui_one_line ramène toute sortie capturée à une seule ligne, sans CR,
# sans saut de ligne, sans tabulation et sans caractère de contrôle.

set -u
. "$(dirname "$0")/../lib.sh"

# La fonction est dans lib/ui.sh, chargée par le binaire. On charge le fichier
# seul : c'est une fonction pure, elle ne demande aucun contexte.
# shellcheck source=/dev/null
. "${BSNG_ROOT}/lib/ui.sh"

# ssh écrit « … timed out\r\n » : après remplacement des sauts de ligne, le CR
# restait, et le rapport se réécrivait.
raw=$'ssh: connect to host nas port 22: Connection timed out\r\n'
out=$(ui_one_line "${raw}")

case ${out} in
*$'\r'*) fail "un retour chariot subsiste dans le message" ;;
*$'\n'*) fail "un saut de ligne subsiste dans le message" ;;
*$'\t'*) fail "une tabulation subsiste dans le message" ;;
*) : ;;
esac
assert_eq "ssh: connect to host nas port 22: Connection timed out" "${out}" "message ramené sur une ligne"

# Un message qui commence par un CR ne doit pas manger l'étiquette qui le suit.
row="[ERROR] $(ui_one_line $'\rssh: refused\r\n')"
case ${row} in
"[ERROR] ssh: refused"*) : ;;
*) fail "l'étiquette est intacte malgré un CR en tête: '${row}'" ;;
esac

# Les caractères de contrôle (séquence ANSI comprise) disparaissent : laissés,
# ils déplacent le curseur ou changent la couleur de la ligne voisine.
# NB : « ESC[31m » est la séquence complète — le 'm' qui suit le 31 appartient à
# la séquence, pas au texte. D'où la concaténation explicite ci-dessous.
out=$(ui_one_line $'\033[31m'"mount"$'\033[0m\r')
assert_eq "mount" "${out}" "séquence ANSI retirée"

printf 'ligne de rapport : ok\n'
