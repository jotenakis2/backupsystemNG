#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : contrat de verify.
#
# verify = INTÉGRITÉ : il compare le snapshot à ses empreintes. Sans empreintes
# il refuse — un repli silencieux sur la lisibilité donnait un « vérifié » qui ne
# parlait pas de la même chose. --health est le contrôle léger (structure +
# lisibilité) et le dit dans son rapport. --checksums a disparu : c'était un
# doublon du comportement par défaut.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- snapshot sans empreintes : verify refuse, --health accepte -----------
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup sans empreintes"
id=$(latest_id)
assert_missing "${SYSSNAPS}/${id}/checksums.sha256"
assert_contains "CHECKSUMS=no" "$(cat "${SYSSNAPS}/${id}/manifest.env")" "manifeste sans empreintes"

run_capture bsng verify --part system
assert_eq "4" "${RC}" "verify sans empreintes => code 4"
assert_contains "has no checksums" "${OUTPUT}" "le refus nomme la cause"
assert_contains "--health" "${OUTPUT}" "le refus nomme le mode léger"
assert_contains "backup --checksums" "${OUTPUT}" "le refus nomme le remède"

run_capture bsng verify --part system --health
assert_eq "0" "${RC}" "verify --health : structure + lisibilité"
assert_contains "readability" "${OUTPUT}" "le rapport dit ce qui a été contrôlé"

# --- --checksums n'est plus accepté par verify ----------------------------
run_capture bsng verify --part system --checksums
assert_eq "2" "${RC}" "verify --checksums => usage (2)"
assert_contains "default behaviour" "${OUTPUT}" "le message explique où est passé le drapeau"

# --- backup avec empreintes : verify les utilise par défaut ---------------
sleep 1
run_capture bsng backup --only system,data --checksums
assert_eq "0" "${RC}" "backup avec empreintes"
id=$(latest_id)
assert_exists "${SYSSNAPS}/${id}/checksums.sha256"
assert_contains "CHECKSUMS=full" "$(cat "${SYSSNAPS}/${id}/manifest.env")" "manifeste dit full"
# Deux arbres = deux relevés : la ligne doit dire DE QUEL arbre elle parle,
# sinon deux « SHA-256 checksums » identiques se lisent comme un doublon.
assert_contains "SHA-256 checksums (system)" "${OUTPUT}" "le relevé nomme la partie system"
assert_contains "SHA-256 checksums (data)" "${OUTPUT}" "le relevé nomme la partie data"

run_capture bsng verify --part system
assert_eq "0" "${RC}" "verify complet, sans aucun drapeau"
assert_contains "SHA-256" "${OUTPUT}" "le rapport parle d'empreintes"

# --- --health reste possible sur un snapshot qui a des empreintes ---------
run_capture bsng verify --part system --health
assert_eq "0" "${RC}" "verify --health sur snapshot avec empreintes"
assert_contains "readability" "${OUTPUT}" "le mode léger s'annonce"

# --- partie annoncée mais absente ----------------------------------------
rm -rf -- "${DATASNAPS}/${id}/data"
run_capture bsng verify --part data
assert_eq "10" "${RC}" "partie absente => code 10"
assert_contains "part announced but missing" "${OUTPUT}" "message structure"

# --- corruption de contenu ------------------------------------------------
sleep 1
run_capture bsng backup --only system --checksums
assert_eq "0" "${RC}" "backup de contrôle"
id=$(latest_id)
printf 'corrompu\n' >>"${SYSSNAPS}/${id}/system/etc/motd"
run_capture bsng verify --part system
assert_eq "10" "${RC}" "contenu corrompu => code 10"
assert_contains "FAILED" "${OUTPUT}" "fichier en échec nommé"

# --- sortie JSON ----------------------------------------------------------
run_capture bsng verify --part system --json
assert_eq "10" "${RC}" "json en échec"
assert_contains '"ok":false' "${OUTPUT}" "drapeau ok"
assert_contains '"failed":1' "${OUTPUT}" "compteur d'échecs"
assert_contains '"mode":"checksums-full"' "${OUTPUT}" "le mode est dans le JSON"

# --- échantillonnage : --sample borne les empreintes contrôlées -----------
run_capture bsng verify --part system --sample 1
if [[ ${RC} != 0 && ${RC} != 10 ]]; then
	fail "verify --sample 1 : code inattendu ${RC}"
fi

# --- CHECKSUMS=random : échantillon enregistré, couverture partielle ------
sleep 1
bsng config set CHECKSUMS random >/dev/null
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup avec CHECKSUMS=random"
id=$(latest_id)
assert_exists "${SYSSNAPS}/${id}/checksums.sha256"
assert_contains "CHECKSUMS=random" "$(cat "${SYSSNAPS}/${id}/manifest.env")" "manifeste dit random"
run_capture bsng verify --part system
assert_eq "0" "${RC}" "verify sur un échantillon enregistré"
# un échantillon n'est pas « presque complet » : le volume couvert et sa part
# doivent être annoncés
assert_contains "%" "${OUTPUT}" "la part couverte est chiffrée"
assert_contains " of " "${OUTPUT}" "le volume couvert et le total sont donnés"

# --- valeur invalide refusée ---------------------------------------------
run_capture bsng config set CHECKSUMS parfois
if [[ ${RC} == 0 ]]; then
	fail "CHECKSUMS invalide accepté"
fi
assert_contains "false, random or full" "${OUTPUT}" "la valeur attendue est nommée"
bsng config set CHECKSUMS false >/dev/null

# --- snapshot inexistant -------------------------------------------------
run_capture bsng verify --snapshot 1999-01-01T00-00-00Z
assert_eq "4" "${RC}" "snapshot inexistant => code 4"

printf 'verify : ok\n'
