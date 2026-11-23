#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : la commande de suivi annoncée est lançable par l'utilisateur.
#
# Défaut constaté : un run réel (`sudo backupsystem backup`) annonçait
# « progress  tail -f /tmp/backupsystem/<id>.progress ». Le répertoire de run est
# privé (700, root) — la commande copiée telle quelle rendait « Permission
# denied » sur le propre écran de l'utilisateur. Le suivi doit donc porter le
# « sudo » que la personne devra effectivement taper, et rien de plus : sans
# sudo (run non privilégié, fichier à soi), l'ajouter serait du bruit.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

# shellcheck source=/dev/null
. "${BSNG_ROOT}/lib/core.sh"

# root via sudo : l'humain n'est pas root, son répertoire est privé → sudo.
assert_eq "sudo tail -f /run/x.progress" "$(progress_follow_cmd /run/x.progress 0 mbanjieu)" \
	"root via sudo : la commande porte sudo"
# root sans sudo (console root, conteneur) : personne à qui prêter une erreur.
assert_eq "tail -f /run/x.progress" "$(progress_follow_cmd /run/x.progress 0 '')" \
	"root sans sudo : pas de sudo inutile"
# utilisateur normal : le fichier lui appartient.
assert_eq "tail -f /run/x.progress" "$(progress_follow_cmd /run/x.progress 1000 '')" \
	"utilisateur normal : tail direct"

# Et la ligne du bloc de contexte utilise bien cette commande : un run réel non
# privilégié ne doit pas afficher « sudo ». (En simulation il n'y a pas de
# fichier de progression du tout, donc la ligne n'existe pas.)
sandbox_init
run_capture bsng -c "${CONF}" backup --only data
assert_eq 0 "${RC}" "run réel : ${OUTPUT}"
assert_contains "tail -f " "${OUTPUT}" "le suivi du flux est annoncé"
if printf '%s\n' "${OUTPUT}" | grep -q 'sudo tail -f'; then
	fail "un run non privilégié annonce « sudo tail -f » : $(printf '%s\n' "${OUTPUT}" | grep 'tail -f')"
fi
ok "un run non privilégié n'annonce pas sudo"
