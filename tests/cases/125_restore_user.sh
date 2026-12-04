#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : la restauration en mode --user.
#
# Un compte restaure ses DONNÉES, dans une cible qu'il peut écrire. Il ne
# restaure pas une machine : --part system, --part all et --in-place sont
# refusés, la cible ne peut pas être le dépôt, et les fichiers restaurés lui
# appartiennent — il ne peut pas les donner à root, et le bilan doit le dire
# plutôt que de laisser croire à une fidélité de propriétaires.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

home=${TS}/home/alice
mkdir -p -- "${home}/docs" "${home}/.cache"
printf 'v1\n' >"${home}/notes.txt"
printf 'doc\n' >"${home}/docs/a.txt"
printf 'cache\n' >"${home}/.cache/junk.bin"

export BSNG_TEST_HOME=${home}
export XDG_CONFIG_HOME=${TS}/xdg
center=${XDG_CONFIG_HOME}/backupsystemNG
dest=${TS}/repo
mkdir -p -- "${dest}"

ub() { "${BSNG_BIN}" --no-color --user "$@"; }

run_capture ub init --destination "${dest}" --transport local
assert_eq "0" "${RC}" "init --user — ${OUTPUT}"
CONF=${center}/backupsystemNG.conf
export CONF

run_capture ub backup
assert_eq "0" "${RC}" "backup --user — ${OUTPUT}"

# La donnée change après la sauvegarde : c'est ce que la restauration doit
# ramener, sinon elle ne prouve rien.
printf 'v2\n' >"${home}/notes.txt"
rm -f -- "${home}/docs/a.txt"

target=${TS}/restore
mkdir -p -- "${target}"
run_capture ub restore --part data --to "${target}"
assert_eq "0" "${RC}" "restore --user réussit — ${OUTPUT}"
assert_eq "v1" "$(cat -- "${target}/notes.txt")" "le fichier revient à son contenu sauvegardé"
assert_exists "${target}/docs/a.txt"
assert_contains "$(id -un)" "${OUTPUT}" "le bilan dit à qui les fichiers appartiendront"
assert_eq "$(id -u)" "$(stat -c '%u' -- "${target}/notes.txt")" "les fichiers restaurés appartiennent au compte"
case ${OUTPUT} in
*"CIFS target"*) fail "un run --user annonce une cible CIFS : ${OUTPUT}" ;;
*) ;;
esac

# La restauration d'un fichier nommé (--only) passe par le même chemin.
rm -f -- "${target}/docs/a.txt"
run_capture ub restore --part data --only docs/a.txt --to "${target}"
assert_eq "0" "${RC}" "restore --only en --user — ${OUTPUT}"
assert_exists "${target}/docs/a.txt"

# --- les refus --------------------------------------------------------------
# Le système n'est pas du ressort du compte.
run_capture ub restore --part system --to "${target}"
assert_eq "2" "${RC}" "--part system en --user : erreur d'usage"
assert_contains "--part system needs root" "${OUTPUT}" "le refus nomme le privilège"

run_capture ub restore --part all --to "${target}"
assert_eq "2" "${RC}" "--part all en --user : erreur d'usage"
assert_contains "use --part data" "${OUTPUT}" "le refus indique la sortie"

# Écraser l'arbre enregistré n'est pas une restauration, c'est un écrasement.
run_capture ub restore --part data --in-place
assert_eq "2" "${RC}" "--in-place en --user : erreur d'usage"
assert_contains "give --to" "${OUTPUT}" "le refus indique quoi faire"

# Restaurer dans le dépôt écraserait les snapshots qu'on lit.
run_capture ub restore --part data --to "${dest}/omarchy-mac-v2"
assert_eq "4" "${RC}" "cible dans le dépôt : refus de préflight"
assert_contains "inside the repository" "${OUTPUT}" "le refus nomme la raison"

# Une cible en lecture seule échouerait fichier par fichier : elle est refusée.
ro=${TS}/readonly
mkdir -p -- "${ro}"
chmod 500 -- "${ro}"
run_capture ub restore --part data --to "${ro}"
chmod 700 -- "${ro}"
assert_eq "4" "${RC}" "cible non inscriptible : refus de préflight"
assert_contains "not writable" "${OUTPUT}" "le refus dit qui ne peut pas écrire"

ok "mode --user : restauration des données, propriétaires assumés, refus du système"
