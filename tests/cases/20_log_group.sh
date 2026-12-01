#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : LOG_GROUP rend les journaux lisibles par un groupe.
#
# Sans la clé, rien ne change (600, propriétaire du run). Avec la clé, le
# journal du run et sa copie dans le snapshot passent en 640 avec le groupe
# demandé, et le répertoire des journaux en 2750 (setgid) pour que les fichiers
# créés ensuite héritent du groupe.
#
# Le groupe choisi est un groupe secondaire de l'utilisateur qui fait tourner les
# tests : un chgrp vers un groupe dont on n'est pas membre échouerait, et un
# groupe système rendrait le cas infaisable sans root.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Écrit une clé directement dans le fichier : depuis que `config set` valide la
# valeur avant de l'écrire, il refuse ce que ces cas veulent tester (le refus au
# moment du run, sur un fichier déjà cassé).
conf_put() {
	local key=$1 value=$2
	KEY="${key}" VAL="${value}" awk '
		BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"]; done = 0 }
		$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; done = 1; next }
		{ print }
		END { if (!done) printf "%s=\"%s\"\n", k, v }
	' "${CONF}" >"${CONF}.tmp" && mv -f -- "${CONF}.tmp" "${CONF}"
}

# groupe secondaire si possible, sinon le groupe principal
group=$(id -Gn | tr ' ' '\n' | sed -n '2p')
[[ -n ${group} ]] || group=$(id -gn)

LOG_DIR="${DEST}/.backupsystem/logs"

# --- 1. sans clé : comportement d'origine ------------------------------------
"${BSNG_BIN}" --no-color --config "${CONF}" backup --only data >/dev/null
# Les journaux vivent dans l'arbre de leur partie, plus au niveau du dépôt.
plain=${SNAPS}/data/$(latest_id data)/logs/backup.log
assert_exists "${plain}"
assert_eq "600" "$(stat -c %a "${plain}")" "journal sans LOG_GROUP : mode 600 attendu"

# --- 2. groupe inconnu : refusé en root, toléré hors root ---------------------
# Un compte ordinaire ne peut pas créer de groupe : refuser ne lui donne aucun
# remède, et le refus frappait toute configuration minimale sur une machine où
# `init` n'a pas tourné (c'était la cause des cas rouges en CI). En root, la
# validation refuse toujours.
conf_put LOG_GROUP "groupe-inexistant-xyz" >/dev/null
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" config check
if ((EUID == 0)); then
	assert_eq "3" "${RC}" "groupe inconnu : code 3 attendu en root"
	assert_contains "unknown group" "${OUTPUT}" "groupe inconnu : message attendu"
else
	assert_eq "0" "${RC}" "hors root, un groupe inconnu ne rend pas la configuration invalide : ${OUTPUT}"
fi

# --- 3. groupe valide : journaux partagés ------------------------------------
"${BSNG_BIN}" --no-color --config "${CONF}" config set LOG_GROUP "${group}" >/dev/null
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" config check
assert_eq "0" "${RC}" "configuration valide attendue : ${OUTPUT}"

sleep 1   # identifiant de snapshot distinct (précision à la seconde)
"${BSNG_BIN}" --no-color --config "${CONF}" backup --only data >/dev/null

newlog=${SNAPS}/data/$(latest_id data)/logs/backup.log
[[ ${newlog} != "${plain}" ]] || fail "second backup : aucun journal neuf"
assert_eq "640" "$(stat -c %a "${newlog}")" "journal avec LOG_GROUP : mode 640 attendu"
assert_eq "${group}" "$(stat -c %G "${newlog}")" "journal avec LOG_GROUP : groupe attendu"
# la traversée compte autant que le fichier : .backupsystem en 700 root
# bloquait la lecture même avec logs/ en 2750
assert_eq "2750" "$(stat -c %a "${DEST}/.backupsystem")" ".backupsystem : 2750 attendu (traversée)"
assert_eq "${group}" "$(stat -c %G "${DEST}/.backupsystem")" ".backupsystem : groupe attendu"
assert_eq "2750" "$(stat -c %a "${LOG_DIR}")" "répertoire des journaux : 2750 attendu"
assert_eq "${group}" "$(stat -c %G "${LOG_DIR}")" "répertoire des journaux : groupe attendu"

# Les fichiers VOLATILS du run (progression, compteur, sortie brute) vivent dans
# ${TMPDIR}/backupsystem-test : le groupe doit pouvoir les LISTER, pas seulement
# traverser le répertoire. 2710 rendait le répertoire opaque — les noms portent
# l'identifiant du run, que personne ne devine de l'extérieur.
RUN_DIR="${TMPDIR:-/tmp}/backupsystem-test"
assert_eq "2750" "$(stat -c %a "${RUN_DIR}" 2>/dev/null)" "répertoire volatil : 2750 attendu (le groupe liste)"
assert_eq "${group}" "$(stat -c %G "${RUN_DIR}" 2>/dev/null)" "répertoire volatil : groupe attendu"
vol=$(find "${RUN_DIR}" -maxdepth 1 -type f -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-)
[[ -n ${vol} ]] || fail "aucun fichier volatil à contrôler dans ${RUN_DIR}"
assert_eq "640" "$(stat -c %a "${vol}")" "fichier volatil ${vol##*/} : 640 attendu"
assert_eq "${group}" "$(stat -c %G "${vol}")" "fichier volatil ${vol##*/} : groupe attendu"

snap=$(find "${DEST}" -mindepth 4 -maxdepth 4 -type d -path '*/snapshots/data/*' -printf '%T@ %p/\n' | sort -rn | head -1 | cut -d' ' -f2-)
assert_eq "2750" "$(stat -c %a "${snap}")" "dossier du snapshot : 2750 attendu (traversée)"
copy="${snap}logs/backup.log"
assert_exists "${copy}"
assert_eq "640" "$(stat -c %a "${copy}")" "copie dans le snapshot : mode 640 attendu"
assert_eq "${group}" "$(stat -c %G "${copy}")" "copie dans le snapshot : groupe attendu"

# les manifestes portent l'état du run : ils sont partagés comme les journaux,
# sinon lire un snapshot exige sudo alors que son journal est lisible
for m in manifest.env manifest.json; do
	assert_exists "${snap}${m}"
	assert_eq "640" "$(stat -c %a "${snap}${m}")" "${m} : mode 640 attendu"
	assert_eq "${group}" "$(stat -c %G "${snap}${m}")" "${m} : groupe attendu"
done

# --- 4. retour à vide : les journaux suivants redeviennent privés -------------
"${BSNG_BIN}" --no-color --config "${CONF}" config set LOG_GROUP "" >/dev/null
sleep 1
"${BSNG_BIN}" --no-color --config "${CONF}" backup --only data >/dev/null
privatelog=${SNAPS}/data/$(latest_id data)/logs/backup.log
assert_eq "600" "$(stat -c %a "${privatelog}")" "LOG_GROUP vidé : mode 600 attendu"
