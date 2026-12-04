#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : transport ssh en mode --user.
#
# Le mode supprime toute élévation côté serveur. Ce qui doit donc être vrai :
#
#   1. le rsync distant est `rsync`, jamais `sudo rsync` ;
#   2. les trois assistants sont poussés dans ~/.local/bin du compte, empreintes
#      comparées — poussés quand ils manquent ou diffèrent, laissés tranquilles
#      quand ils sont à jour ;
#   3. chaque appel porte la RACINE AUTORISÉE par la variable d'environnement de
#      l'outil (BSNG_VERIFY_ROOT / BSNG_RMTREE_ROOT / BSNG_LOCK_ROOT), puisque
#      /etc/bsng-rmtree.root n'existe pas pour un compte ;
#   4. aucun appel ne contient `sudo`.
#
# Le transfert réel n'est pas rejoué ici : un faux ssh ne parle pas le protocole
# rsync. Le mécanisme, lui, est exactement celui que le vrai serveur exécute.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

fake=${TS}/fakebin
remote_home=${TS}/remote-home
mkdir -p -- "${fake}" "${remote_home}"

# Faux ssh : jette les options, l'hôte et le `--`, puis exécute la commande
# distante en local avec un HOME de « serveur ». L'entrée standard passe
# (nécessaire à `cat > fichier`).
cat >"${fake}/ssh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_SSH_LOG:-/dev/null}"
while (($#)); do
	case $1 in
	-o | -i) shift 2 ;;
	-*) shift ;;
	*) shift; break ;;
	esac
done
[[ ${1:-} == -- ]] && shift
exec env HOME="${FAKE_REMOTE_HOME:?}" sh -c "$*"
FAKE
chmod +x -- "${fake}/ssh"

export FAKE_SSH_LOG=${TS}/ssh.log
export FAKE_REMOTE_HOME=${remote_home}
export PATH="${fake}:${PATH}"
: >"${FAKE_SSH_LOG}"

# Les fonctions du transport, dans une session qui les connaît : ce qui est
# vérifié est le code appelé par le produit, pas une réécriture.
run_dest() {
	bash -c '
		set -Eeuo pipefail
		lib=$1 conf=$2
		for m in util core ui config dest repo; do source "${lib}/${m}.sh"; done
		BSNG_CONFIG_FILE="${conf}" ctx_load
		OPT_USER=1
		CFG[DEST_TRANSPORT]=ssh
		CFG[SSH_PATH]=/srv/compte/repo
		CFG[SSH_HOST]=compte@serveur.test
		shift 2
		"$@"
	' _ "${BSNG_ROOT}/lib" "${CONF}" "$@"
}

# --- 1. le rsync distant, sans sudo ----------------------------------------
assert_eq "rsync" "$(run_dest dest_rsync_path)" "le transport --user n'élève pas rsync"

# --- 2. la ligne d'appel de chaque assistant -------------------------------
lock=$(run_dest dest_helper_cmd bsng-lock acquire /srv/compte/repo)
assert_contains 'BSNG_LOCK_ROOT=/srv/compte/repo' "${lock}" "le verrou reçoit sa racine"
# shellcheck disable=SC2016 # $HOME est littéral DANS la ligne distante, exprès
assert_contains '"$HOME/.local/bin/bsng-lock"' "${lock}" "le verrou est appelé par chemin absolu"
case ${lock} in
*sudo*) fail "le verrou passe encore par sudo : ${lock}" ;;
*) ;;
esac

verify=$(run_dest dest_helper_cmd bsng-verify record /srv/compte/repo/x)
assert_contains 'BSNG_VERIFY_ROOT=/srv/compte/repo' "${verify}" "les empreintes reçoivent leur racine"

rmtree=$(run_dest dest_helper_cmd bsng-rmtree /srv/compte/repo/x)
assert_contains 'BSNG_RMTREE_ROOT=/srv/compte/repo' "${rmtree}" "la suppression reçoit sa racine"
# Un chemin avec espace doit arriver protégé, sinon le shell du serveur le
# couperait en deux.
spaced=$(run_dest dest_helper_cmd bsng-rmtree "/srv/compte/mon depot/x")
# `printf %q` protège l'espace par une barre oblique inverse : le shell du
# serveur reçoit UN argument, ce qui est le point.
assert_contains 'mon\ depot/x' "${spaced}" "un chemin avec espace reste un argument"

# --- 3. la poussée dans ~/.local/bin ---------------------------------------
run_dest dest_helpers_push
for name in bsng-verify bsng-rmtree bsng-lock; do
	assert_exists "${remote_home}/.local/bin/${name}"
	assert_eq "700" "$(stat -c '%a' "${remote_home}/.local/bin/${name}")" "${name} est exécutable (700)"
done
# Poussé depuis la livraison, pas fabriqué : l'empreinte doit être celle de
# share/nas.
for name in bsng-verify bsng-rmtree bsng-lock; do
	assert_eq "$(sha256sum "${BSNG_ROOT}/share/nas/${name}.sh" | awk '{print $1}')" \
		"$(sha256sum "${remote_home}/.local/bin/${name}" | awk '{print $1}')" \
		"${name} poussé à l'identique"
done

# Deuxième passage : rien à faire, donc aucune écriture. Le journal des commandes
# ne doit plus contenir de `cat >`.
: >"${FAKE_SSH_LOG}"
run_dest dest_helpers_push
if grep -q 'cat > ' "${FAKE_SSH_LOG}"; then
	fail "un second passage réécrit les assistants pour rien : $(cat -- "${FAKE_SSH_LOG}")"
fi

# Un assistant modifié côté client est remplacé : c'est ce qui empêche une copie
# périmée de dériver en silence sur le serveur.
printf '# version locale différente\n' >>"${remote_home}/.local/bin/bsng-verify"
local_sum=$(sha256sum "${BSNG_ROOT}/share/nas/bsng-verify.sh" | awk '{print $1}')
remote_sum=$(sha256sum "${remote_home}/.local/bin/bsng-verify" | awk '{print $1}')
[[ ${local_sum} != "${remote_sum}" ]] || fail "le test n'a pas réussi à diverger les empreintes"
run_dest dest_helpers_push
assert_eq "${local_sum}" "$(sha256sum "${remote_home}/.local/bin/bsng-verify" | awk '{print $1}')" \
	"une copie périmée est remplacée"

# --- 4. aucun sudo nulle part ---------------------------------------------
if grep -q 'sudo' "${FAKE_SSH_LOG}"; then
	fail "une commande distante porte encore sudo : $(grep sudo "${FAKE_SSH_LOG}")"
fi

ok "transport ssh en --user : rsync nu, assistants poussés et comparés, racine passée par l'appelant"
