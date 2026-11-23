#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 66 — le compteur d'octets voit ce qui part dans un TUYAU.
#
# Défaut constaté sur une vraie sauvegarde en transport ssh : l'affichage disait
# « links » (le repli prévu quand rien ne circule) alors qu'un flux de 40 Mo/s
# sortait de la machine.
#
# Cause : le compteur lisait /proc/<pid>/io « write_bytes », qui ne compte que
# les octets envoyés à la COUCHE DE STOCKAGE. En ssh, le client n'écrit rien sur
# un disque — il écrit dans un socket. Mesuré : wchar croissait de 5 Mo/s pendant
# que write_bytes restait à 0.
#
# Contrat : proc_write_bytes compte les octets passés à write(2), tuyaux et
# sockets compris.

set -u
. "$(dirname "$0")/../lib.sh"

# shellcheck source=/dev/null
. "${BSNG_ROOT}/lib/core.sh"

# Un producteur VIVANT qui écrit dans un tuyau : le cas de rsync en ssh. Il écrit
# pendant environ une seconde, donc il existe encore au moment de la mesure —
# sans quoi le test dirait 0 pour la mauvaise raison, exactement comme le défaut
# qu'il doit attraper. Aucun FIFO : rien ne peut se bloquer, et c'est la raison
# pour laquelle la version précédente de ce cas tournait indéfiniment.
# shellcheck disable=SC2312 # le code de la substitution de processus n'a pas de sens ici
(
	# Le sleep n'est pas décoratif : sans lui, les 19 Mio partent en quelques
	# millisecondes et le producteur est MORT au moment de la mesure — le test
	# dirait alors 0 pour la mauvaise raison.
	for _ in $(seq 200); do
		printf '%65536s' ''
		sleep 0.01
	done
) > >(cat >/dev/null) &
writer=$!

sleep 1
bytes=$(proc_write_bytes "${writer}") || bytes=0
kill "${writer}" 2>/dev/null || true
wait "${writer}" 2>/dev/null || true

if ((bytes <= 0)); then
	fail "proc_write_bytes ignore un flux de tuyau (mesuré : ${bytes})"
fi

# Et le compteur ne doit pas inventer : il ne compte pas ce qui n'a pas été écrit.
idle=$(proc_write_bytes "$$") || idle=0
((idle >= 0)) || fail "compteur négatif pour le shell courant : ${idle}"

printf 'compteur de flux : ok (%s octets vus dans un tuyau)\n' "${bytes}"

# --- le même octet ne se compte pas deux fois -------------------------------
# Seconde constatation sur une vraie sauvegarde : le débit annoncé valait le
# double de celui mesuré sur la machine. Deux causes, la même erreur :
# additionner l'arbre de processus compte plusieurs fois la même charge. En ssh,
# rsync écrit l'octet dans le tuyau et ssh le recopie vers le réseau ; en local,
# rsync recopie avec copy_file_range, que le noyau compte en lecture ET en
# écriture — un seul processus annonçait déjà 2×.
# Vérification sur le cas mesurable : un rsync local bridé. La mesure doit
# annoncer la taille du fichier, pas le double.
payload=$((256 * 1024 * 1024))
mkdir -p "${TS}/rs" "${TS}/rd"
dd if=/dev/zero of="${TS}/rs/gros.bin" bs=1M count=256 status=none
rsync -a --bwlimit=100m "${TS}/rs/" "${TS}/rd/" >/dev/null 2>&1 &
root=$!
peak=0
while kill -0 "${root}" 2>/dev/null; do
	seen=$(proc_write_bytes "${root}") || seen=0
	((seen > peak)) && peak=${seen}
	sleep 0.1
done
wait "${root}" 2>/dev/null || true

# Tolérance : la mesure peut attraper un état intermédiaire, et un octet de
# protocole vient s'ajouter. Ce qui est exclu, c'est le doublement.
if ((peak < payload * 3 / 4)); then
	fail "compteur trop bas : ${peak} octets pour ${payload} écrits"
fi
if ((peak > payload * 5 / 4)); then
	fail "le même octet est compté deux fois : ${peak} octets pour ${payload} écrits"
fi
printf 'comptage unique : ok (%s octets pour %s écrits)\n' "${peak}" "${payload}"
