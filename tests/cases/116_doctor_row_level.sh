#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 116 — un niveau de ligne inconnu doit mourir proprement, pas sur un
# symbole absent.
#
# `_doc_row` n'accepte que OK, WARN, FAIL et DEBUG. Un niveau hors vocabulaire
# signalait sa faute en appelant `die "${EX_UNEXPECTED}"` — une constante qui
# n'existe pas. Sous `set -u`, la ligne n'affichait donc pas son message : bash
# avortait sur « EX_UNEXPECTED: unbound variable », c'est-à-dire une erreur
# d'interpréteur à la place du diagnostic.
#
# Ce défaut était invisible pour le lint PAR MODULE : SC2154 y est toléré, un
# module seul ne pouvant pas connaître les globales des autres. Il n'apparaît
# qu'en analyse du programme entier (`shellcheck -x -a`). Le cas le fige.
#
# La fonction est éprouvée seule : le niveau fautif ne s'atteint par aucune
# commande, et lancer le binaire entier pour une branche morte serait payer
# trente secondes de doctor pour une ligne.

# shellcheck disable=SC2016 # $1 et ${lib} sont développés par le bash enfant :
# le script lui est passé entre quotes simples, c'est le principe.
run_capture bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config; do source "${lib}/${m}.sh"; done
	source "${lib}/cmd_doctor.sh"
	_doc_row BOGUS etiquette detail
' _ "${BSNG_ROOT}/lib"

assert_eq "1" "${RC}" "un niveau inconnu sort en échec (1), pas en plantage d'interpréteur"
assert_contains "unknown level 'BOGUS'" "${OUTPUT}" "le diagnostic nomme le niveau fautif"
assert_contains "OK, WARN, FAIL, DEBUG" "${OUTPUT}" "le diagnostic rappelle le vocabulaire admis"
case ${OUTPUT} in
*"unbound variable"*) fail "le message est noyé sous une erreur d'interpréteur (EX_UNEXPECTED ?)" ;;
*) ;;
esac

printf 'niveau de ligne : ok\n'
