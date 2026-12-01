#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2016 # les scripts passés à bash -c développent leurs variables DANS l'enfant
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 103 — le verrou de la destination.
#
# `dest_check_overlap` refuse une configuration qui se copierait elle-même, mais
# il laisse passer la racine « / » : une sauvegarde système voit forcément le
# disque qui porte la destination, et c'est l'exclusion qui l'en écarte. Ce cas
# éprouve le motif lui-même, parce qu'un motif rsync se juge depuis la racine du
# transfert et que le piège est là :
#
#   - `/media/NAS/backup` n'écarte RIEN quand la racine est `/home/alice`
#     (motif ancré, il cherche ce chemin SOUS /home/alice) ;
#   - `/a` et `/ab` ne doivent pas se confondre (comparaison de préfixe brute) ;
#   - la destination étant un dossier, le motif doit finir par une barre.

excl_for() {
	local root=$1
	run_capture bash -c 'source "${BSNG_ROOT}/lib/dest.sh" && DEST_RAW=/srv/backup dest_self_exclusion "$1"' _ "${root}"
	printf '%s' "${OUTPUT}"
}

assert_eq "/srv/backup" "$(excl_for /)" "racine « / » : le chemin absolu est déjà relatif au transfert"
assert_eq "/backup/" "$(excl_for /srv)" "racine /srv : le motif est ancré sous la racine"
assert_eq "/backup/" "$(excl_for /srv/)" "une barre finale sur la racine ne change rien"
assert_eq "" "$(excl_for /srvx)" "préfixe trompeur (/srvx) : aucune exclusion"
assert_eq "" "$(excl_for /home/alice)" "destination hors de la racine : aucune exclusion"
assert_eq "" "$(excl_for /srv/backup)" "destination égale à la racine : refusée ailleurs, rien à exclure ici"

# Profondeur : c'est la racine qui est retirée, pas seulement le premier segment.
run_capture bash -c 'source "${BSNG_ROOT}/lib/dest.sh" && DEST_RAW=/a/b/c/dest dest_self_exclusion /a/b'
assert_eq "/c/dest/" "${OUTPUT}" "le motif garde le chemin relatif complet"

# --- le verrou ne bavarde pas quand il n'a rien à faire --------------------
run_capture bsng backup --only system
assert_eq "0" "${RC}" "sauvegarde système du bac à sable : ${OUTPUT}"
if [[ ${OUTPUT} == *"destination excluded"* ]]; then
	fail "la destination est hors de la racine : aucune ligne d'exclusion attendue"
fi

ok "le motif d'exclusion de la destination est ancré sur la racine du transfert"
