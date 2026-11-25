#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : le compte de fichiers écrits se lit quel que soit le séparateur de
# milliers, et une sauvegarde des deux familles n'écrit RIEN sur l'erreur.
#
# Constaté sur un run réel (system + data, un snapshot précédent) :
#   cmd_backup.sh: ligne 205: 082 : valeur trop grande pour la base
#   cmd_backup.sh: ligne 2840: system : variable sans liaison
#   [WARN] logs not copied to the repository
#
# Le premier : rsync sépare les milliers selon la LOCALE (« 1,082 » en anglais,
# « 1.082 » en français) ; le motif ne retenait que chiffres et virgules et
# s'arrêtait au point, donc « 082 » — que bash relisait en OCTAL.
# Le second : une table `local -A` lue depuis une autre fonction ; un tableau
# absent redevient indexé, et le crochet devient une expression arithmétique.
#
# Attendu : 1082 dans les trois notations, stderr vide, journaux livrés.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. le séparateur de milliers suit la locale de rsync -------------------
# Ces trois lignes viennent du même rsync, dans trois locales différentes. La
# fonction vit dans lib/core.sh et les cas tournent hors du binaire : on la
# charge dans un sous-shell, comme le fait le cas 21.
# Répertoire des bibliothèques : le cas tourne hors du binaire.
lib_dir="${BSNG_ROOT:-$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}/lib"
log="${TS}/rsync-stats.log"
for sep in "1,082" "1.082" "1 082"; do
	printf 'Number of regular files transferred: %s\n' "${sep}" >"${log}"
	got=$(bash -c '
		source "$1/util.sh"
		source "$1/ui.sh"
		source "$1/core.sh"
		rsync_stats_files_written "$2" 0
	' _ "${lib_dir}" "${log}" 2>/dev/null) || got="aucun"
	assert_eq "1082" "${got}" "compte lu avec le séparateur « ${sep} »"
done
# un journal sans statistiques ne rend rien : c'est le repli de l'appelant
printf 'sent 12 bytes\n' >"${log}"
got=$(bash -c '
	source "$1/util.sh"
	source "$1/ui.sh"
	source "$1/core.sh"
	rsync_stats_files_written "$2" 0
' _ "${lib_dir}" "${log}" 2>/dev/null) || got="aucun"
assert_eq "aucun" "${got}" "journal sans statistiques : pas de compte inventé"

# --- 2. une sauvegarde des deux familles, un snapshot précédent ------------
mkdir -p "${HOME_SRC}/alice" "${HOME_SRC}/bob"
i=1
while (( i <= 90 )); do
	printf 'v1-%s\n' "${i}" >"${HOME_SRC}/alice/f${i}.txt"
	i=$(( i + 1 ))
done
bsng config set DATA_PATHS "alice bob" >/dev/null 2>&1
bsng backup >/dev/null 2>&1

# Second run : un snapshot de référence existe, les deux familles écrivent.
i=1
while (( i <= 40 )); do
	printf 'v2-%s\n' "${i}" >"${HOME_SRC}/alice/f${i}.txt"
	i=$(( i + 1 ))
done

# stdout et stderr SÉPARÉS : `run_capture` les fusionne (2>&1), et c'est
# exactement ce qui masquait l'erreur bash — elle partait dans stdout, où
# aucune assertion ne la cherchait.
set +e
bsng backup >"${TS}/out" 2>"${TS}/err"
rc=$?
set -e
OUTPUT=$(cat -- "${TS}/out")

assert_eq "0" "${rc}" "la sauvegarde aboutit"
assert_eq "" "$(cat -- "${TS}/err")" "stderr vide sur une sauvegarde des deux familles"
assert_contains "files written" "${OUTPUT}" "le bilan compte les fichiers écrits"

# --- 3. les journaux sont livrés dans les DEUX arbres ----------------------
snaps="${DEST}/omarchy-mac-v2/snapshots"
for fam in system data; do
	id=$(basename "$(readlink -f "${snaps}/${fam}/latest")")
	assert_exists "${snaps}/${fam}/${id}/logs/changes.txt.gz"
	assert_exists "${snaps}/${fam}/${id}/logs/rsync.log.gz"
done

printf 'compte lu en toute locale, sortie d erreur propre : ok\n'
