#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
# shellcheck source=../../lib/util.sh
source "${BSNG_ROOT}/lib/util.sh"

# Un init refusé ne doit pas détruire la configuration en place.
# Constaté en VM : `init --destination /` sortait en code 3 après avoir écrit
# DESTINATION="/", et chaque appel suivant échouait en EX_CONFIG.
sandbox_init

avant=$(grep '^DESTINATION=' "${CONF}")

# la garde doit parler : on rend le bac à sable « normal » pour cet appel
BSNG_ALLOW_LOCAL=0
run_capture bsng init --destination / --yes
assert_eq "3" "${RC}" "racine refusée => code 3"
assert_contains "configuration inchangée" "${OUTPUT}" "message explicite"

apres=$(grep '^DESTINATION=' "${CONF}")
assert_eq "${avant}" "${apres}" "la configuration n'a pas bougé"

run_capture bsng doctor
assert_eq "0" "${RC}" "doctor reste vert après le refus"

# Un système de fichiers virtuel n'est pas un disque.
if [[ -d /dev ]]; then
	run_capture bsng init --destination /dev --yes
	assert_eq "3" "${RC}" "devtmpfs refusé => code 3"
	assert_contains "système de fichiers virtuel" "${OUTPUT}" "message explicite"
	assert_eq "${avant}" "$(grep '^DESTINATION=' "${CONF}")" "configuration toujours intacte"
fi

BSNG_ALLOW_LOCAL=1

# Une destination valide doit, elle, être enregistrée.
autre=${TS}/dest2
mkdir -p -- "${autre}"
run_capture bsng init --destination "${autre}" --yes
assert_eq "0" "${RC}" "destination valide acceptée"
assert_contains "${autre}" "$(grep '^DESTINATION=' "${CONF}")" "nouvelle destination écrite"
