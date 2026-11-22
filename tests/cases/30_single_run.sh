#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : un second run ne peut pas démarrer en parallèle.
#
# Le verrou historique est un flock posé sur un fichier : supprimer ce fichier
# le contourne (le premier run garde son verrou sur l'inode disparu, le second
# en crée un neuf). La garde par /proc doit donc refuser un second run même
# quand le fichier de verrou a été effacé à la main.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Premier run figé (SIGSTOP) : il tient sa place de façon déterministe, sans
# dépendre de la vitesse du disque du jour.
bsng config set LOG_GROUP "$(id -gn)" >/dev/null
for i in $(seq 1 5000); do : >"${HOME_SRC}/alice/f${i}.dat"; done

bsng backup --only specific >/dev/null 2>&1 &
# Attendre que le dossier de snapshot existe : c'est là que les droits doivent
# déjà être posés, avant toute fin de partie. Budget large (20 s) : les cas
# tournent désormais en parallèle, et une machine chargée met plusieurs secondes
# à simplement lancer le run. Un budget trop court ne testait pas le verrou, il
# testait la vitesse du disque.
for i in $(seq 1 200); do
	find "${DATASNAPS}" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null | grep -q . && break
	sleep 0.1
done
# le dossier est créé puis ses droits posés immédiatement : laisser la main au
# run le temps de ces deux appels, sans dépendre de la vitesse de la machine.
for i in $(seq 1 100); do
	left=$(find "${DATASNAPS}" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)
	[[ -n ${left} && $(stat -c %a "${left}") == 2750 ]] && break
	sleep 0.1
done
first=$(pgrep -f -- "\-\-config ${CONF}.* backup" | head -1)
[[ -n ${first} ]] || fail "le premier run n'a pas démarré"
kill -STOP "${first}" 2>/dev/null || true

# le cas qui fuyait : le fichier de verrou disparaît pendant le run
rm -f -- "${DEST}/.backupsystem/lock"

# Droits posés DÈS la création : avec LOG_GROUP, 2750 tout de suite (l'umask
# seul donnerait 700, et c'est ce que laissait un run interrompu).
shopt -s nullglob
dirs=("${DATASNAPS}"/*)
shopt -u nullglob
[[ ${#dirs[@]} -gt 0 ]] || fail "aucun snapshot en cours à inspecter"
assert_eq "2750" "$(stat -c %a "${dirs[0]}")" "droits posés dès la création, run encore en cours"

run_capture bsng backup --only specific
assert_eq "8" "${RC}" "un second run doit être refusé : ${OUTPUT}"
assert_contains "already running" "${OUTPUT}" "le refus est explicite"

kill -CONT "${first}" 2>/dev/null || true
wait 2>/dev/null || true

# et une fois le premier terminé, un nouveau run passe
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "après la fin du premier, un run normal démarre : ${OUTPUT}"
