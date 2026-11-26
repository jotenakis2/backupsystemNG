#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : verrou du dépôt en transport ssh.
#
# En ssh, le verrou est un répertoire créé sur le serveur : il ne se relâche pas
# à la mort du processus, contrairement à un flock. Sa reprise est donc une
# décision, pas une déduction :
#   - détenteur de CETTE machine et pid disparu  -> reprise automatique (prouvé) ;
#   - tout le reste                              -> refus, avec --break-lock.
# Et le message doit dire QUAND ce drapeau sert, sinon il ne sert à rien.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

fake=${TS}/bin
mkdir -p -- "${fake}"
# Faux serveur : bsng-lock y crée réellement le répertoire, bsng-rmtree le
# supprime. Le reste (rsync, ssh) se comporte comme dans les autres cas.
cat >"${fake}/ssh" <<'FAKE'
#!/usr/bin/env bash
while (($#)); do
	case $1 in
	# rsync décompose « user@hôte » en « -l user hôte » : sans ce cas, l'hôte
	# serait pris pour la commande distante.
	-o | -i | -l) shift 2 ;;
	-*) shift ;;
	*) shift; break ;;
	esac
done
[[ ${1:-} == -- ]] && shift
if [[ $* == *bsng-lock* ]]; then
	while [[ ${1:-} != *bsng-lock* ]]; do shift; done
	shift
	action=$1
	shift
	[[ ${action} == acquire ]] || exit 2
	mkdir -p -- "$1/.backupsystem" 2>/dev/null || true
	# mêmes codes que bsng-lock : 0 pris, 3 déjà tenu, 1 autre échec
	if mkdir -- "$1/.backupsystem/lock" 2>/dev/null; then
		exit 0
	fi
	[ -d "$1/.backupsystem/lock" ] && exit 3
	exit 1
fi
if [[ $* == *bsng-rmtree* ]]; then
	while [[ ${1:-} != *bsng-rmtree* ]]; do shift; done
	shift
	exec rm -rf -- "$1"
fi
if [[ $* == *rsync*--version* ]]; then
	printf 'rsync  version 3.4.1\n'
	exit 0
fi
cmd=$*
cmd=${cmd#sudo }
exec sh -c "$cmd"
FAKE
chmod +x -- "${fake}/ssh"
export PATH="${fake}:${PATH}"

bsng config set SSH_HOST "olivier@nas.test" >/dev/null
# En ssh, la seule racine est celle du serveur : SSH_PATH doit exister AVANT de
# basculer le transport, sinon `config set` refuse la configuration transitoire.
# Le faux ssh exécute les commandes LOCALEMENT : le chemin « serveur » est donc
# celui du bac à sable, sinon le verrou est cherché dans un /data inexistant.
bsng config set SSH_PATH "${DEST}" >/dev/null
bsng config set DEST_TRANSPORT ssh >/dev/null

lock=${DEST}/.backupsystem/lock

# --- 1. verrou tenu par un AUTRE hôte : refus, et le message explique -------
mkdir -p -- "${lock}"
printf 'pid=4242 host=autre-machine started=2026-11-21T02:00:00Z\n' >"${lock}/owner"
run_capture bsng backup --only data
assert_eq "8" "${RC}" "verrou d'un autre hôte => code 8"
assert_contains "autre-machine" "${OUTPUT}" "le message nomme l'hôte détenteur"
assert_contains "pid 4242" "${OUTPUT}" "le message nomme le pid"
assert_contains "--break-lock" "${OUTPUT}" "le message dit comment lever le verrou"
assert_contains "run killed" "${OUTPUT}" "le message dit dans quel cas l'utiliser"
assert_exists "${lock}" "le verrou n'a pas été levé tout seul"

# --- 2. --break-lock le lève, et le dit ------------------------------------
run_capture bsng backup --only data --break-lock
assert_eq "0" "${RC}" "avec --break-lock : ${OUTPUT}"
assert_contains "force-released" "${OUTPUT}" "--break-lock se signale"
assert_missing "${lock}" "le verrou est relâché en fin de run"

# --- 3. détenteur de CETTE machine, pid disparu : reprise automatique ------
mkdir -p -- "${lock}"
printf 'pid=999999 host=%s started=2026-11-21T02:00:00Z\n' "$(uname -n)" >"${lock}/owner"
run_capture bsng backup --only data
assert_eq "0" "${RC}" "pid disparu sur cette machine : reprise (${OUTPUT})"
assert_contains "stale lock" "${OUTPUT}" "la reprise est annoncée"
assert_missing "${lock}" "verrou relâché en fin de run"

# --- 4. détenteur de cette machine, pid VIVANT : refus ---------------------
sleep 300 &
vivant=$!
mkdir -p -- "${lock}"
printf 'pid=%s host=%s started=2026-11-21T02:00:00Z\n' "${vivant}" "$(uname -n)" >"${lock}/owner"
run_capture bsng backup --only data
kill "${vivant}" 2>/dev/null || true
wait "${vivant}" 2>/dev/null || true
assert_eq "8" "${RC}" "pid vivant : refus, rien à reprendre"
rm -rf -- "${lock}"

exit 0
