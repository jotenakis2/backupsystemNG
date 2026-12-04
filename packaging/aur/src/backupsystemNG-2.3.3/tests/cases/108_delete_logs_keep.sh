#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 108 — delete logs --keep N : une rotation, pas une suppression totale.
#
# Constaté : l'aide annonçait « logs  the logs (rotation: --keep N) » alors
# qu'aucun bras du parseur ne lisait `--keep`. L'option était donc une promesse
# sans code, et la phrase ne disait pas ce que les autres cibles, elles,
# emportaient ('store' : les snapshots aussi ? 'config' : quels fichiers
# restent ?). Ce cas verrouille les deux : la rotation fait ce qu'elle dit, et
# l'aide nomme `--keep N` comme une option, pas dans une parenthèse.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Les journaux de dépôt vivent dans <destination>/.backupsystem/logs, et ne se
# remplissent que par exception (run échoué, restauration) : un dépôt qui n'a
# connu que des succès le laisse vide — d'où des journaux fabriqués ici.
logs="${DEST}/.backupsystem/logs"
mkdir -p "${logs}"
for i in 1 2 3 4 5; do
	printf 'run %s\n' "${i}" >"${logs}/2026-11-2${i}T10-00-00+0100.log"
done
assert_eq "5" "$(find "${logs}" -mindepth 1 -maxdepth 1 | wc -l)" "cinq journaux au départ"

# --- 1. la simulation ne supprime rien et dit ce qu'elle ferait -------------
run_capture bsng delete logs --keep 2 --dry-run --yes
assert_eq "0" "${RC}" "simulation : ${OUTPUT}"
assert_eq "5" "$(find "${logs}" -mindepth 1 -maxdepth 1 | wc -l)" "la simulation ne supprime rien"
assert_contains "keep the 2 most recent" "${OUTPUT}" "la simulation annonce la rotation"

# --- 2. la rotation garde les N plus récents -------------------------------
run_capture bsng delete logs --keep 2 --yes
assert_eq "0" "${RC}" "rotation : ${OUTPUT}"
assert_eq "2" "$(find "${logs}" -mindepth 1 -maxdepth 1 | wc -l)" "deux journaux gardés"
assert_exists "${logs}/2026-11-25T10-00-00+0100.log"
assert_exists "${logs}/2026-11-24T10-00-00+0100.log"
[[ ! -e ${logs}/2026-11-21T10-00-00+0100.log ]] ||
	fail "le plus ancien aurait dû partir : $(ls -- "${logs}")"
assert_contains "3 deleted, 2 kept" "${OUTPUT}" "le bilan dit ce qui est parti"

# --- 3. --keep au-delà du nombre présent ne touche à rien -------------------
run_capture bsng delete logs --keep 9 --yes
assert_eq "0" "${RC}" "rotation sans objet : ${OUTPUT}"
assert_eq "2" "$(find "${logs}" -mindepth 1 -maxdepth 1 | wc -l)" "rien n'est parti"
assert_contains "nothing to rotate" "${OUTPUT}" "la commande dit pourquoi elle ne fait rien"

# --- 4. --keep 0 vide, comme l'absence d'option ----------------------------
run_capture bsng delete logs --keep 0 --yes
assert_eq "0" "${RC}" "rotation à zéro : ${OUTPUT}"
assert_eq "0" "$(find "${logs}" -mindepth 1 -maxdepth 1 | wc -l)" "--keep 0 supprime tout"
# Un répertoire VIDE et un répertoire ABSENT donnent la même réponse ci-dessus :
# --keep 0 doit vider, pas effacer le dossier où les runs suivants écrivent.
[[ -d ${logs} ]] || fail "--keep 0 a supprimé le répertoire au lieu de le vider"

# --- 5. --keep refuse ce qui n'est pas un nombre, et les autres cibles ------
run_capture bsng delete logs --keep abc --yes
assert_eq "2" "${RC}" "un compte non numérique sort en usage : ${OUTPUT}"
assert_contains "--keep wants a number" "${OUTPUT}" "le refus dit ce qu'il attend"

run_capture bsng delete backups all --keep 2 --yes
assert_eq "2" "${RC}" "hors 'logs', --keep est refusé : ${OUTPUT}"
assert_contains "only applies to 'delete logs'" "${OUTPUT}" "le refus nomme la cible"

# --- 6. l'aide présente --keep comme une OPTION ---------------------------
# C'est la confusion d'origine : l'option n'existait que dans une parenthèse de
# la ligne « logs », et le paragraphe d'introduction ne disait pas ce que
# chaque cible emporte.
run_capture "${BSNG_BIN}" --no-color delete help
assert_eq "0" "${RC}" "aide de delete : ${OUTPUT}"
assert_contains "--keep N" "${OUTPUT}" "l'aide nomme l'option"
assert_contains "keep the N most recent" "${OUTPUT}" "l'aide dit ce que l'option fait"
assert_contains "exclude-system.txt" "${OUTPUT}" "l'aide dit ce que 'config' laisse en place"
assert_contains "'store' plus 'config'" "${OUTPUT}" "l'aide définit 'all' par rapport aux autres cibles"
if grep -q 'the repository word' <<<"${OUTPUT}"; then
	fail "l'aide parle encore du « repository word » au lieu de dire « type the repository name »"
fi

printf 'delete logs --keep : ok\n'
