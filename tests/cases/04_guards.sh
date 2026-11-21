#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- destination non initialisée -----------------------------------------
mkdir -p -- "${TS}/vide"
bsng config set DESTINATION "${TS}/vide" >/dev/null
run_capture bsng backup --only full
assert_eq "4" "${RC}" "destination non initialisée => code 4"
assert_contains "non initialisée" "${OUTPUT}" "message explicite"
bsng config set DESTINATION "${DEST}" >/dev/null

# --- source absente : rien ne doit être supprimé -------------------------
run_capture bsng backup --only full
assert_eq "0" "${RC}" "backup de référence"
ref_id=$(latest_id)

bsng config set SOURCES "${TS}/inexistant" >/dev/null
run_capture bsng backup --only specific
assert_eq "4" "${RC}" "source absente => code 4"
assert_contains "dossier source absent" "${OUTPUT}" "message source absente"
assert_exists "${SNAPS}/${ref_id}/full/etc/motd"
assert_eq "${ref_id}" "$(latest_id)" "latest ne doit pas bouger"
bsng config set SOURCES "${HOME_SRC}" >/dev/null

# --- espace libre insuffisant --------------------------------------------
bsng config set MIN_FREE "9000T" >/dev/null
run_capture bsng backup --only full
assert_eq "4" "${RC}" "espace insuffisant => code 4"
assert_contains "espace libre insuffisant" "${OUTPUT}" "message espace"
bsng config set MIN_FREE "1M" >/dev/null

# --- verrou ---------------------------------------------------------------
mkdir -p -- "${DEST}/.backupsystem"
(
	exec 9>"${DEST}/.backupsystem/lock"
	flock 9
	sleep 4
) &
holder=$!
sleep 0.3
run_capture bsng backup --only full
assert_eq "8" "${RC}" "verrou occupé => code 8"
kill "${holder}" 2>/dev/null || true
wait "${holder}" 2>/dev/null || true

# --- empreinte du système de fichiers ------------------------------------
IDENTITY="${DEST}/.backupsystem/identity.json"
cp -a -- "${IDENTITY}" "${TS}/identity.bak"
fs_uuid=$(sed -n 's/.*"fs_uuid": "\(.*\)".*/\1/p' "${IDENTITY}")

if [[ -n ${fs_uuid} ]]; then
	sed -i 's/"fs_uuid": "[^"]*"/"fs_uuid": "deadbeef-0000"/' "${IDENTITY}"
	run_capture bsng backup --only full
	assert_eq "4" "${RC}" "empreinte fs modifiée => code 4"
	assert_contains "système de fichiers" "${OUTPUT}" "message système de fichiers"
	assert_contains "--reinit" "${OUTPUT}" "message de remise à zéro"
else
	# systèmes de fichiers sans uuid (tmpfs, NFS/CIFS, exFAT) : device + montage
	sed -i 's/"device": "[^"]*"/"device": "faux-device"/' "${IDENTITY}"
	run_capture bsng backup --only full
	assert_eq "4" "${RC}" "device modifié => code 4"
	assert_contains "système de fichiers" "${OUTPUT}" "message système de fichiers"
fi
cp -a -- "${TS}/identity.bak" "${IDENTITY}"

# --- init --reinit réenregistre l'empreinte ------------------------------
sed -i 's/"device": "[^"]*"/"device": "faux-device"/;s/"fs_uuid": "[^"]*"/"fs_uuid": "deadbeef-0000"/' "${IDENTITY}"
run_capture bsng init --reinit
assert_eq "0" "${RC}" "init --reinit"
run_capture bsng backup --only full
assert_eq "0" "${RC}" "backup après reinit"

# --- transport mountpoint : un dossier non monté est refusé --------------
# Le bac à sable n'est pas un point de montage : c'est exactement ce que ce
# mode doit refuser, avant d'écrire quoi que ce soit sur le disque racine.
target=$(findmnt -n -o TARGET -T "${TS}" 2>/dev/null) || target=""
if [[ ${target} == "/" ]]; then
	mkdir -p -- "${TS}/pas-un-montage"
	run_capture "${BSNG_BIN}" --no-color init --config-dir "${TS}/etc2" \
		--destination "${TS}/pas-un-montage" --yes
	assert_eq "4" "${RC}" "mountpoint sans montage => code 4"
	assert_contains "n'est pas un point de montage" "${OUTPUT}" "message explicite"
	# Le même dossier, déclaré local, passe : c'est le choix explicite.
	run_capture "${BSNG_BIN}" --no-color init --config-dir "${TS}/etc3" \
		--destination "${TS}/pas-un-montage" --transport local --yes
	assert_eq "0" "${RC}" "même dossier accepté en transport local"
fi

# --- chevauchement destination/source ------------------------------------
bsng config set SOURCES "${DEST}" >/dev/null
run_capture bsng backup --only specific
assert_eq "4" "${RC}" "destination dans la source => code 4"
assert_contains "récursion" "${OUTPUT}" "message récursion"

printf 'garde-fous : ok\n'
