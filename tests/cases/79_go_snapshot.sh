#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : `backup --go-snapshot` ouvre le snapshot écrit à la fin du run.
#
# Deux situations, deux réponses distinctes :
#   - sans terminal (minuteur), rien ne s'ouvre et ce n'est PAS une erreur :
#     une ligne le dit, le code de sortie reste celui du run ;
#   - avec un terminal, la session s'ouvre DANS le snapshot — vérifié par le
#     `pwd` du shell invité, pas par le message du programme.
#
# Le transport ssh passe par une commande envoyée en UN argument (ssh recolle
# les siens avec des espaces) ; le `&&` livré nu ouvrait le shell hors de
# l'élévation. Forme vérifiée ici avec un faux ssh, sans réseau.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

mkdir -p "${HOME_SRC}/alice"
printf 'bonjour\n' >"${HOME_SRC}/alice/note.txt"
bsng config set DATA_PATHS "alice" >/dev/null 2>&1

# --- 1. sans terminal : une ligne, pas d'erreur ----------------------------
run_capture bsng backup --only system --go-snapshot
assert_eq "0" "${RC}" "un run sans terminal rend le code du run"
assert_contains "no terminal (--go-snapshot ignored)" "${OUTPUT}" \
	"le refus d'ouvrir une session est annoncé"
assert_contains "snapshot not opened" "${OUTPUT}" "la ligne dit ce qui n'a pas eu lieu"

# --- 2. avec terminal : la session s'ouvre dans le snapshot ---------------
# `script` fournit un pseudo-terminal ; la session reçoit `pwd` puis `exit`.
# Les commandes sont envoyées après une attente : le shell ne lit pas avant
# d'être ouvert, et un `printf` immédiat arrive avant lui — le runner avalait le
# premier caractère (« wd: command not found », ce qui rendait le cas rouge
# pour une raison qui n'a rien à voir avec ce qu'il éprouve). Deux envois, pour
# qu'un caractère perdu au tout début ne suffise pas à faire échouer le cas.
out=$({
	sleep 2
	printf 'pwd\n'
	sleep 2
	printf 'pwd\n'
	sleep 2
	printf 'exit\n'
} | script -qec \
	"${BSNG_BIN} --no-color --config ${CONF} backup --only system --go-snapshot" \
	/dev/null 2>&1 | tr -d '\r') || true

snap_id=$(latest_id system)
expected="${DEST}/${HOST_SAFE}/snapshots/system/${snap_id}"
assert_contains "snapshot opened" "${out}" "la session est annoncée"
assert_contains "${expected}" "${out}" "le chemin annoncé est celui du snapshot"
# Le pwd du shell invité : la même ligne, mais elle vient du shell, pas de nous.
# L'écho du pseudo-terminal n'est pas le même partout : selon le système, `pwd`
# sort seul sur sa ligne, ou collé derrière le prompt (« $ /chemin »). Ce qu'on
# éprouve est la valeur rendue par le shell, pas la mise en page du prompt —
# d'où le retrait d'un éventuel « $ » (ou « # » pour root) en tête de ligne.
# Le prompt dépend du shell ET du système (« $ », « bash-5.2$ », « # » en
# root) : on retire tout préfixe qui se termine par « $ » ou « # » avant de
# comparer. Ce qu'on éprouve est la valeur rendue par `pwd` dans le shell, pas
# la mise en page du prompt.
n=$(printf '%s\n' "${out}" | sed -E 's/^[^[:space:]]*[$#][[:space:]]+//' | grep -c -x -F -- "${expected}" || true)
if ((n < 1)); then
	# Dire ce que le shell a réellement rendu : sans cela, un échec ici ne
	# laisse que « expected 1, got 0 » et oblige à deviner l'écho du terminal.
	{
		printf 'sortie du shell (8 dernières lignes) :\n'
		printf '%s\n' "${out}" | tail -8 | sed 's/^/    | /'
	} >&2
fi
# Au moins une ligne : deux envois de `pwd` (voir plus haut), donc le compte
# peut valoir 2 sans que rien ne soit faux.
assert_eq 1 "$(((n >= 1) ? 1 : 0))" "le shell s'ouvre DANS le snapshot (pwd)"

# --- 3. la commande ssh tient en un seul argument -------------------------
# Un faux ssh imprime ses arguments, un par ligne.
stub="${TS}/stub"
mkdir -p "${stub}"
cat >"${stub}/ssh" <<'EOS'
#!/bin/sh
for a in "$@"; do printf 'ARG[%s]\n' "$a"; done
EOS
chmod +x "${stub}/ssh"
lib_dir="${BSNG_ROOT:-$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}/lib"
# La sonde tourne sous un pseudo-terminal : dest_shell_in refuse d'ouvrir une
# session sans terminal de contrôle (c'est ce qui laissait l'utilisateur devant
# la bannière du serveur, sans main). `script` en fournit un.
probe="${TS}/probe.sh"
cat >"${probe}" <<'EOS'
#!/usr/bin/env bash
source "$1/util.sh"; source "$1/ui.sh"; source "$1/core.sh"
source "$1/config.sh"; source "$1/dest.sh"
declare -gA CFG=([DEST_TRANSPORT]=ssh [SSH_HOST]=backup@nas [SSH_OPTS]="-i /cle" [SSH_PATH]=/srv/backups/desktop)
DEST_RAW=/srv/backups/ordi
dest_shell_in "$2/snapshots/system/2026-01-01T00-00-00+0100"
EOS
chmod +x "${probe}"
out=$(PATH="${stub}:${PATH}" script -qec "${probe} '${lib_dir}' '${DEST}/${HOST_SAFE}'" /dev/null 2>&1 | tr -d '\r')
assert_contains "ARG[--]" "${out}" "un faux ssh reçoit les arguments"
last=$(printf '%s\n' "${out}" | grep -a '^ARG\[' | tail -1)
last=${last#ARG[}
last=${last%]}
# L'ordre est le point : on s'élève d'abord, on change de répertoire ensuite.
# Les arbres sont en 2700 root — le compte ssh ne peut pas y entrer, donc un cd
# placé avant l'élévation échoue et aucune session ne s'ouvre.
assert_contains "sudo -v && exec sudo -n sh -c 'cd " "${last}" \
	"le mot de passe est validé avant, puis le shell démarre sans le redemander"
assert_contains "&& exec " "${last}" "le shell remplace la commande une fois entré"
# `-o BatchMode=yes` interdit à ssh toute question — y compris celle du mot de
# passe sudo. La seule invocation interactive qui marche dans ce projet
# (`server-setup`) ne le met pas : on ne le remet pas ici.
if printf '%s\n' "${out}" | grep -qa 'BatchMode=yes'; then
	fail "BatchMode=yes sur la session interactive : ssh ne pourrait pas demander le mot de passe"
fi
assert_contains "-t" "${out}" "le pseudo-terminal est demandé"
# Un « && » nu arriverait en argument séparé : c'est ce qui cassait la session.
if printf '%s\n' "${out}" | grep -qa '^ARG\[&&\]$'; then
	fail "le « && » est un argument séparé : ssh le ferait interpréter hors de l'élévation"
fi

printf 'go-snapshot : session dans le snapshot, ssh en un argument : ok\n'
