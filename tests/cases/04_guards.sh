#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- destination non initialisée -----------------------------------------
mkdir -p -- "${TS}/vide"
bsng config set DESTINATION "${TS}/vide" >/dev/null
run_capture bsng backup --only system
assert_eq "4" "${RC}" "destination non initialisée => code 4"
assert_contains "not initialized" "${OUTPUT}" "message explicite"
bsng config set DESTINATION "${DEST}" >/dev/null

# --- entrée de données absente : refus avant toute écriture --------------
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup de référence"
ref_id=$(latest_id)

# Le fichier est édité à la main : `config set` refuse déjà une entrée qui
# n'existe pas (code 2), mais une configuration arrivée par un autre chemin
# (copie, restauration) doit être refusée elle aussi — code 3, entrée nommée.
cp -- "${CONF}" "${TS}/conf.save"
printf 'DATA_PATHS="inexistant"\n' >>"${CONF}"
run_capture bsng backup --only data
cp -- "${TS}/conf.save" "${CONF}"
assert_eq "3" "${RC}" "entrée absente => code 3"
assert_contains "DATA_PATHS entry 'inexistant' does not exist" "${OUTPUT}" "message nommant l'entrée"
assert_exists "${SYSSNAPS}/${ref_id}/system/etc/motd"
assert_eq "${ref_id}" "$(latest_id)" "latest ne doit pas bouger"

# --- espace libre insuffisant --------------------------------------------
bsng config set MIN_FREE "9000T" >/dev/null
run_capture bsng backup --only system
assert_eq "4" "${RC}" "espace insuffisant => code 4"
assert_contains "insufficient free space" "${OUTPUT}" "message espace"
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
run_capture bsng backup --only system
assert_eq "8" "${RC}" "verrou occupé => code 8"
kill "${holder}" 2>/dev/null || true
wait "${holder}" 2>/dev/null || true

# --- empreinte du système de fichiers ------------------------------------
# Depuis 2.3.8, ce que le contrôle lit est la VUE de cette machine
# (views/<hôte>.json), pas l'empreinte unique de l'identité du dépôt.
IDENTITY="${DEST}/.backupsystem/identity.json"
VIEW=$(find "${DEST}/.backupsystem/views" -name '*.json' | head -1)
[[ -n ${VIEW} ]] || fail "aucune vue enregistrée pour cette machine"
cp -a -- "${VIEW}" "${TS}/vue.bak"
fs_uuid=$(sed -n 's/.*"fs_uuid": "\(.*\)".*/\1/p' "${VIEW}")

if [[ -n ${fs_uuid} ]]; then
	sed -i 's/"fs_uuid": "[^"]*"/"fs_uuid": "deadbeef-0000"/' "${VIEW}"
	run_capture bsng backup --only system
	assert_eq "4" "${RC}" "empreinte fs modifiée => code 4"
	assert_contains "wrong filesystem" "${OUTPUT}" "message système de fichiers"
	assert_contains "--reinit" "${OUTPUT}" "message de remise à zéro"
else
	# systèmes de fichiers sans uuid (tmpfs, NFS/CIFS, exFAT) : device + montage
	sed -i 's/"device": "[^"]*"/"device": "faux-device"/' "${VIEW}"
	run_capture bsng backup --only system
	assert_eq "4" "${RC}" "device modifié => code 4"
	assert_contains "wrong filesystem" "${OUTPUT}" "message système de fichiers"
fi
cp -a -- "${TS}/vue.bak" "${VIEW}"

# --- init --reinit réenregistre l'empreinte ------------------------------
sed -i 's/"device": "[^"]*"/"device": "faux-device"/;s/"fs_uuid": "[^"]*"/"fs_uuid": "deadbeef-0000"/' "${VIEW}"
sed -i 's/"device": "[^"]*"/"device": "faux-device"/' "${IDENTITY}"
run_capture bsng init --reinit
assert_eq "0" "${RC}" "init --reinit"
run_capture bsng backup --only system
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
	# Le message a changé avec le contrôle d'empreinte (findmnt) : il nomme
	# maintenant le chemin et la règle, au lieu de « is not a mount point ». Ce cas
	# ne s'exécute que là où le bac à sable est sur le disque racine — jamais sur
	# une machine dont /tmp est un tmpfs, d'où la dérive passée inaperçue.
	assert_contains "no volume is mounted at ${TS}/pas-un-montage" "${OUTPUT}" "message explicite, chemin nommé"
	assert_contains "DEST_TRANSPORT to local" "${OUTPUT}" "le remède est donné"
	# Le même dossier, déclaré local, passe : c'est le choix explicite.
	run_capture "${BSNG_BIN}" --no-color init --config-dir "${TS}/etc3" \
		--destination "${TS}/pas-un-montage" --transport local --yes
	assert_eq "0" "${RC}" "même dossier accepté en transport local"
fi

# --- chevauchement destination/source ------------------------------------
bsng config set DATA_ROOT "${DEST}" >/dev/null
bsng config set DATA_PATHS "." >/dev/null
run_capture bsng backup --only data
assert_eq "4" "${RC}" "destination dans la source => code 4"
assert_contains "recursion" "${OUTPUT}" "message récursion"

printf 'garde-fous : ok\n'
