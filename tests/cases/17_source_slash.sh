#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck disable=SC2016 # les expressions sont évaluées par le bash enfant qui source util.sh
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- helper : exactement un slash final, la racine reste "/" --------------
run_capture bash -c 'source "${BSNG_ROOT}/lib/util.sh" && src_trailing_slash /'
assert_eq "/" "${OUTPUT}" "racine : pas de // (POSIX laisse // au système)"
run_capture bash -c 'source "${BSNG_ROOT}/lib/util.sh" && src_trailing_slash /home/httpd/'
assert_eq "/home/httpd/" "${OUTPUT}" "slashes finaux réduits à un"
run_capture bash -c 'source "${BSNG_ROOT}/lib/util.sh" && src_trailing_slash /srv/data'
assert_eq "/srv/data/" "${OUTPUT}" "slash final ajouté"

# --- bout en bout : journal rsync sans chemin doublé ----------------------
bsng config set FULL_SOURCE "${ROOT_SRC}/" >/dev/null
run_capture bsng backup --only full --dry-run
assert_eq "0" "${RC}" "backup --dry-run avec FULL_SOURCE terminé par un slash"

logf=$(find "${DEST}/.backupsystem/logs" -name '*.rsync.log' -print -quit)
[[ -f ${logf} ]] || fail "journal rsync absent"
if grep -q '//' "${logf}"; then
	fail "chemin doublé dans le journal rsync : $(grep '//' "${logf}" | head -1)"
fi
assert_contains "${ROOT_SRC}/ " "$(cat "${logf}")" "source terminée par un seul slash"

# -a est posé par le code : sans lui --delete refuse de démarrer. Le fichier de
# configuration ne porte que les options supplémentaires (-H par défaut).
argv=$(head -2 "${logf}" | tail -1)
assert_contains " -a " "${argv}" "-a posé par le code, pas par la configuration"
assert_contains "--delete" "${argv}" "--delete présent"
assert_contains " -H" "${argv}" "options supplémentaires appliquées"

# --- et le vrai transfert fonctionne toujours ----------------------------
bsng config set FULL_SOURCE "${ROOT_SRC}" >/dev/null
run_capture bsng backup --only full
assert_eq "0" "${RC}" "backup sans slash final"
id=$(latest_id)
assert_exists "${SYSSNAPS}/${id}/full/etc/motd"

printf 'slash des sources : ok\n'
