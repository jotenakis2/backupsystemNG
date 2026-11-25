#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : un code d'avertissement doit être expliqué, avec sa cause exacte, dans
# le journal du run.
#
# Constaté en vrai : le récapitulatif affichait « 1 avertissement — code 24 »
# et le journal ne disait nulle part ce que 24 veut dire ; le seul détail était
# le basename d'un fichier disparu, impossible à localiser. Le journal rsync,
# lui, portait le chemin complet et la ligne de rsync — mais rien ne le nommait.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Faux rsync : il reproduit ce que rsync écrit quand un fichier disparaît entre
# la construction de la liste et l'envoi, puis sort en 24.
mkdir -p -- "${TS}/bin"
cat >"${TS}/bin/rsync" <<'FAKE'
#!/bin/sh
printf 'file has vanished: "/home/x/ghost.txt"\n' >&2
printf 'rsync warning: some files vanished before they could be transferred (code 24) at main.c(1412) [sender=3.5.1]\n' >&2
printf 'Literal data: 1,234 bytes\n' >&2
exit 24
FAKE
chmod +x -- "${TS}/bin/rsync"
export PATH="${TS}/bin:${PATH}"

run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup avec code 24 : ${OUTPUT}"

# --- le récapitulatif dit ce que le code veut dire -----------------------
assert_contains "1 warning — code 24" "${OUTPUT}" "récapitulatif"
assert_contains "files vanished" "${OUTPUT}" "sens du code dans le récapitulatif"
assert_contains "rsync log" "${OUTPUT}" "journal détaillé nommé dans le récapitulatif"

# --- le volume réellement écrit, distinct de la taille apparente ----------
assert_contains "data written" "${OUTPUT}" "octets écrits par rsync"
assert_contains "1.2 KiB" "${OUTPUT}" "volume écrit formaté"

# --- la cause exacte : basename dans la sortie, chemin complet au journal --
assert_contains "ghost.txt" "${OUTPUT}" "fichier disparu nommé dans la sortie"

id=$(latest_id data)
log="${DATASNAPS}/${id}/logs/backup.log"
assert_exists "${log}"
logtxt=$(cat -- "${log}")
assert_contains "/home/x/ghost.txt" "${logtxt}" "chemin complet dans le journal"
# Le journal de l'arbre ne porte pas le récapitulatif du run (il vit dans la
# partie) mais l'explication, écrite au moment du transfert : ce qui a disparu,
# et pourquoi le code est 24.
assert_contains "files vanished between the list and the transfer" "${logtxt}" \
	"le journal explique le code, pas seulement la console"
# Le journal rsync vit à côté du journal du run, dans le même arbre : sa
# présence est une propriété du dossier, pas une ligne du récit (le
# récapitulatif, lui, est au niveau du run).
assert_exists "${DATASNAPS}/${id}/logs/rsync.log.gz"

# --- le code reste au manifeste -----------------------------------------
assert_contains "WARNING_CODES=24" "$(cat -- "${DATASNAPS}/${id}/manifest.env")" "code au manifeste"

printf 'avertissement détaillé : ok\n'
