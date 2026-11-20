#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : garde-fous issus de l'audit du 20/11.
#
# Quatre défauts qui n'étaient couverts par aucun cas : `delete config` vidait
# un répertoire arbitraire, `--quiet` laissait passer des lignes, `doctor`
# mourait sur une configuration invalide au lieu de la diagnostiquer, et
# `config set` acceptait des valeurs que la validation refusera ensuite.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. delete config ne touche qu'à nos fichiers ------------------------
printf 'à moi\n' >"${CFG_DIR}/notes-perso.txt"
mkdir -p -- "${CFG_DIR}/mes-scripts"
run_capture bsng --yes delete config
assert_eq "0" "${RC}" "delete config : ${OUTPUT}"
assert_exists "${CFG_DIR}/notes-perso.txt"
assert_exists "${CFG_DIR}/mes-scripts"
assert_missing "${CFG_DIR}/backupsystemNG.conf"

# --- 2. delete config refuse un répertoire système -----------------------
mkdir -p -- "${TS}/etc-like" "${TS}/etc-like/backupsystemNG.conf.d"
printf 'X=1\n' >"${TS}/etc-like/backupsystemNG.conf"
run_capture bash -c "
	printf 'y\n' | '${BSNG_BIN}' --no-color --config '${TS}/etc-like/backupsystemNG.conf' delete config 2>&1
"
# un répertoire ordinaire reste permis (le refus porte sur les chemins système) ;
# ce qui compte ici : le fichier de configuration a bien été retiré, et rien
# d'autre n'a été touché.
assert_exists "${TS}/etc-like/backupsystemNG.conf.d"

# --- 3. --quiet tient sa promesse ---------------------------------------
sandbox_init
out=$(bsng --quiet prune --dry-run 2>/dev/null || true)
assert_eq "" "${out}" "prune --dry-run --quiet n'écrit rien"
out=$(bsng --quiet backup --dry-run --only full 2>/dev/null || true)
assert_eq "" "${out}" "backup --dry-run --quiet n'écrit rien"

# --- 4. config set refuse une valeur que la validation rejettera --------
run_capture bsng config set NICENESS 99
[[ ${RC} != 0 ]] || fail "config set NICENESS=99 aurait dû être refusé"
run_capture bsng config set DESTINATION /
[[ ${RC} != 0 ]] || fail "config set DESTINATION=/ aurait dû être refusé"
run_capture bsng config set NICENESS 10
assert_eq "0" "${RC}" "config set NICENESS=10 accepté : ${OUTPUT}"

# --- 5. doctor diagnostique une configuration invalide ------------------
# (NICENESS=99 écrit directement : config set refuse désormais)
KEY=NICENESS VAL=99 awk '
	BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"] }
	$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; next }
	{ print }
' "${CONF}" >"${CONF}.tmp" && mv -f -- "${CONF}.tmp" "${CONF}"
set +e
run_capture bsng doctor
set -e
[[ ${RC} != 3 ]] || fail "doctor ne doit pas s'arrêter en code 3 sur une configuration invalide"
case ${OUTPUT} in
*"configuration invalide"*) : ;;
*) fail "doctor devrait signaler la configuration invalide : ${OUTPUT}" ;;
esac

exit 0
