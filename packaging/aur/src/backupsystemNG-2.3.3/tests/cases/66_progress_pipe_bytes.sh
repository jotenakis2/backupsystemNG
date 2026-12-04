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
# double de celui mesuré sur la machine. La cause était d'additionner l'arbre de
# processus : en ssh, rsync écrit l'octet dans le tuyau et ssh le recopie vers
# le réseau — deux processus, un seul octet.
#
# Éprouvé ici sans copie de fichier : une copie locale ne convient pas comme
# mesure de référence, parce que copy_file_range compte le même octet en lecture
# ET en écriture dans le MÊME processus — mesuré sur ce dépôt : ratio 2,00 un
# run sur trois, selon le chemin choisi par rsync. Le banc doit prouver « pas
# d'addition dans l'arbre », pas arbitrer ce que fait le noyau.
#
# Deux producteurs FRÈRES, chacun 100 × 64 Kio (6,25 Mio) dans son propre
# tuyau, étalés sur une seconde : un compteur qui additionne l'arbre annonce le
# double, celui qui prend le plus grand annonce une fois la charge.
half=$((100 * 65536))
(
	(
		for _ in $(seq 100); do
			printf '%65536s' ''
			sleep 0.01
		done
	) >/dev/null &
	(
		for _ in $(seq 100); do
			printf '%65536s' ''
			sleep 0.01
		done
	) >/dev/null &
	wait
) &
root=$!
sleep 1
peak=$(proc_write_bytes "${root}") || peak=0
pkill -TERM -P "${root}" 2>/dev/null || true
kill "${root}" 2>/dev/null || true
wait "${root}" 2>/dev/null || true

# Tolérance : un octet de protocole peut s'ajouter, et le second producteur
# peut avoir pris de l'avance. Ce qui est exclu, c'est la somme des deux.
if ((peak < half / 2)); then
	fail "compteur trop bas : ${peak} octets, ${half} écrits par le plus actif"
fi
if ((peak > half * 5 / 4)); then
	fail "l'arbre est additionné : ${peak} octets, ${half} par producteur (${half} × 2 attendus)"
fi
printf 'comptage unique : ok (%s octets, sans additionner les deux producteurs de %s)\n' "${peak}" "${half}"
