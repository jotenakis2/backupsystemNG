#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 148 — `list` dit où il lit : transport et destination.
#
# Le tableau ne nommait ni le transport ni le dépôt lu : deux configurations —
# ou deux transports — produisaient la même sortie. Deux lignes [INFO] ouvrent
# maintenant le bloc, avant le compte et le tableau, et restent absentes de
# --json (document seul) et de --quiet (une conclusion).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

bsng backup --only system >/dev/null 2>&1

# 1. Sortie texte : les deux lignes sont là, avant le compte et le tableau.
run_capture bsng list
assert_eq "0" "${RC}" "list sur dépôt local"
plain=${OUTPUT}
dest_line=$(printf '%s\n' "${plain}" | grep -F 'destination' | head -n1 || true)
assert_contains "${DEST}" "${dest_line}" "la ligne destination nomme le dépôt lu"
t_line=$(printf '%s\n' "${plain}" | grep -F 'transport (local)' | head -n1 || true)
assert_contains "transport (local)" "${t_line}" "la ligne transport nomme le mode déclaré"
nt=$(printf '%s\n' "${plain}" | grep -nF 'transport (local)' | head -n1 | cut -d: -f1)
nd=$(printf '%s\n' "${plain}" | grep -nF 'destination' | head -n1 | cut -d: -f1)
nc=$(printf '%s\n' "${plain}" | grep -n 'snapshots  ' | head -n1 | cut -d: -f1)
nh=$(printf '%s\n' "${plain}" | grep -n '^NUM ' | head -n1 | cut -d: -f1)
if [[ -n ${nt} && -n ${nd} && -n ${nc} && -n ${nh} ]] && ((nt < nd && nd < nc && nc < nh)); then
	ok "transport, destination, compte puis tableau"
else
	fail "ordre inattendu : transport ${nt:-?}, destination ${nd:-?}, compte ${nc:-?}, en-tête ${nh:-?}"
fi

# 2. --json : document seul, aucune ligne d'information.
set +e
json_out=$(bsng list --json 2>"${TS}/err")
rc=$?
set -e
assert_eq "0" "${rc}" "list --json"
printf '%s' "${json_out}" | jq -e . >/dev/null || fail "list --json n'est pas du JSON valide"
case ${json_out} in
*transport* | *destination*) fail "list --json porte du texte d'information : ${json_out}" ;;
*) ;;
esac
ok "list --json reste un document seul"

# 3. --quiet : une seule conclusion, sans les lignes d'information.
run_capture bsng list --quiet
assert_eq "0" "${RC}" "list --quiet"
case ${OUTPUT} in
*"transport (local)"* | *destination*) fail "list --quiet parle encore du dépôt : ${OUTPUT}" ;;
*) ;;
esac
assert_contains "list: " "${OUTPUT}" "la conclusion --quiet reste seule"
ok "list --quiet garde sa ligne unique"

# 4. Branche ssh de la cible du transport : l'hôte, jamais le chemin du dépôt.
ssh_target=$(bash -c '
	set -Eeuo pipefail
	lib=$1
	for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
	CFG[DEST_TRANSPORT]=ssh
	CFG[SSH_HOST]=backup@nas.test
	dest_transport_target
' _ "${BSNG_ROOT}/lib")
assert_eq "backup@nas.test" "${ssh_target}" "en ssh la cible du transport est l'hôte"

printf 'list : transport et destination en tête\n'
