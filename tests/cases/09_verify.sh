#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- un snapshot sans empreintes se vérifie par lecture ------------------
run_capture bsng backup --only full,specific
assert_eq "0" "${RC}" "backup sans empreintes"
id=$(latest_id)
assert_missing "${SNAPS}/${id}/checksums.sha256"

run_capture bsng verify
assert_eq "0" "${RC}" "verify par échantillon"
assert_contains "échantillon" "${OUTPUT}" "mode lecture"

# --- --checksums sans empreintes : refus explicite ----------------------
run_capture bsng verify --checksums
assert_eq "4" "${RC}" "pas d'empreintes => code 4"
assert_contains "n'a pas d'empreintes" "${OUTPUT}" "message d'empreintes absentes"

# --- backup avec empreintes ---------------------------------------------
sleep 1
run_capture bsng backup --only full,specific --checksums
assert_eq "0" "${RC}" "backup avec empreintes"
id=$(latest_id)
assert_exists "${SNAPS}/${id}/checksums.sha256"
assert_contains "CHECKSUMS=yes" "$(cat "${SNAPS}/${id}/manifest.env")" "manifeste cohérent"

run_capture bsng verify --checksums
assert_eq "0" "${RC}" "verify complet"
assert_contains "empreinte" "${OUTPUT}" "mode empreintes"

# --- partie annoncée mais absente ---------------------------------------
rm -rf -- "${SNAPS}/${id}/specific"
run_capture bsng verify
assert_eq "10" "${RC}" "partie absente => code 10"
assert_contains "partie annoncée mais absente" "${OUTPUT}" "message structure"

# --- corruption de contenu ----------------------------------------------
run_capture bsng backup --only full --checksums
assert_eq "0" "${RC}" "backup de contrôle"
id=$(latest_id)
printf 'corrompu\n' >>"${SNAPS}/${id}/full/etc/motd"
run_capture bsng verify --checksums
assert_eq "10" "${RC}" "contenu corrompu => code 10"
assert_contains "FAILED" "${OUTPUT}" "fichier en échec nommé"

# --- sortie JSON ---------------------------------------------------------
run_capture bsng verify --checksums --json
assert_eq "10" "${RC}" "json en échec"
assert_contains '"ok":false' "${OUTPUT}" "drapeau ok"
assert_contains '"failed":1' "${OUTPUT}" "compteur d'échecs"

# --- échantillonnage -----------------------------------------------------
run_capture bsng verify --checksums --sample 1
if [[ ${RC} != 0 && ${RC} != 10 ]]; then
	fail "verify --sample 1 : code inattendu ${RC}"
fi

# --- snapshot inexistant -------------------------------------------------
run_capture bsng verify --snapshot 1999-01-01T00-00-00Z
assert_eq "4" "${RC}" "snapshot inexistant => code 4"

printf 'verify : ok\n'
