#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : avec --progress, la bannière du serveur ne traverse pas l'écran.
#
# La progression de rsync sort sur la sortie STANDARD ; la bannière de pam_motd
# arrive sur la sortie d'ERREUR du canal ssh, avant que rsync ne démarre — rsync
# ne peut donc pas la filtrer (ce n'est pas un de ses messages, et
# --stderr=errors ne la concerne pas, vérifié). Le « tee » du mode --progress
# fusionnait les deux : le paragraphe de loi s'affichait au milieu de la
# progression d'une restauration.
#
# Contrat : l'écran reçoit la progression, le journal reçoit tout (progression
# comprise, et la bannière y reste inoffensive).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

# Un pty est nécessaire : run_cmd ne prend ce chemin que si la sortie est un
# terminal.
cat >"${TS}/prog.sh" <<'SCRIPT'
#!/usr/bin/env bash
set -uo pipefail
source "${BSNG_ROOT}/lib/util.sh"
source "${BSNG_ROOT}/lib/ui.sh"
source "${BSNG_ROOT}/lib/core.sh"
OPT_PROGRESS=1
log="${TS_DIR}/run.log"
: >"${log}"
simulate() {
	printf 'PROGRESS 42%%\n'
	printf '######## MOTD du serveur ########\n' >&2
	printf 'You are entering into a secured area!\n' >&2
	return 0
}
run_cmd "${log}" "restore de demonstration" simulate
# Marqueur : tout ce qui suit est la REPRODUCTION du journal, pas la console.
echo "END_CONSOLE"
echo "LOG_START"
cat -- "${log}"
echo "LOG_END"
SCRIPT
chmod +x -- "${TS}/prog.sh"

set +e
console=$(TS_DIR="${TS}" BSNG_ROOT="${BSNG_ROOT}" script -qec "bash '${TS}/prog.sh'" /dev/null 2>&1)
set -e

# Ce que l'utilisateur a vu : tout ce qui précède le marqueur.
on_screen=${console%%END_CONSOLE*}
case ${on_screen} in
*"PROGRESS 42%"*) ok "la progression atteint l'écran" ;;
*) fail "la progression n'est pas affichée : ${on_screen}" ;;
esac
if [[ ${on_screen} == *"MOTD du serveur"* ]] || [[ ${on_screen} == *"secured area"* ]]; then
	fail "la bannière du serveur est passée à l'écran : ${on_screen}"
fi
ok "aucune bannière sur l'écran"

# Le journal, lui, garde tout : c'est la trace du run.
in_log=${console#*LOG_START}
in_log=${in_log%%LOG_END*}
case ${in_log} in
*"PROGRESS 42%"*) ok "la progression est journalisée" ;;
*) fail "la progression manque au journal : ${in_log}" ;;
esac
case ${in_log} in
*"secured area"*) ok "la bannière reste dans le journal (trace du run)" ;;
*) : ;;
esac

printf 'progress sans bannière : ok\n'
