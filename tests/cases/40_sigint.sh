#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : Ctrl+C (SIGINT) interrompt proprement.
#
# Constaté : le run mourait sur place. Aucun message, la ligne d'avancement
# restait à moitié dessinée, et le dossier du snapshot en cours subsistait sans
# manifeste — le run suivant le supprimait en silence (« snapshot interrompu
# supprimé »), avec la même allure qu'un crash.
#
# Attendu : code 9 (annulé), un message, le snapshot en cours supprimé, le
# verrou libéré, et aucun courriel d'alerte (une interruption n'est pas un
# échec).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Faux rsync : il dort, ce qui laisse le temps d'interrompre le run pendant le
# transfert. Il ne reçoit pas le signal (on l'envoie au seul processus bsng) et
# n'écrit rien, donc la suppression du dossier ne court aucun risque.
mkdir -p -- "${TS}/bin"
cat >"${TS}/bin/rsync" <<'FAKE'
#!/bin/sh
sleep 30
exit 0
FAKE
chmod +x -- "${TS}/bin/rsync"
export PATH="${TS}/bin:${PATH}"

# Un travail lancé en arrière-plan par un shell non interactif démarre avec
# SIGINT ignoré, et POSIX interdit alors de le rattraper : « env
# --default-signal=INT » remet la disposition par défaut avant l'exécution,
# comme le fait un vrai Ctrl+C depuis un terminal.
env --default-signal=INT "${BSNG_BIN}" --no-color --config "${CONF}" \
	backup --only specific >"${TS}/out" 2>&1 &
pid=$!

# Attendre que le snapshot en cours existe (donc que le transfert a commencé).
for _ in {1..200}; do
	[[ -n $(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null) ]] && break
	sleep 0.05
done
kill -INT "${pid}"

set +e
wait "${pid}"
rc=$?
set -e

out=$(cat -- "${TS}/out")
assert_eq "9" "${rc}" "Ctrl+C => code 9 (annulé) : ${out}"
assert_contains "run interrompu" "${out}" "message d'interruption"
assert_contains "SIGINT" "${out}" "signal nommé"
assert_contains "snapshot incomplet supprimé" "${out}" "suppression annoncée"

# Plus de dossier de snapshot : le run suivant n'aura pas à le nettoyer.
n=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
assert_eq "0" "${n}" "snapshot en cours supprimé"
# Un run interrompu ne devient pas « latest ».
[[ -L ${REPO}/latest ]] && fail "latest ne doit pas être posé par un run interrompu"

# Le verrou est libéré (aucun autre run ne doit se croire doublé).
if ! flock -n "${DEST}/.backupsystem/lock" true; then
	fail "verrou encore tenu après interruption"
fi

printf 'interruption : ok\n'
