#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Un dépôt NFS refuse security.capability : rsync perd les capacités en chemin.
# La sauvegarde les relève dans meta/capabilities.txt, la restauration doit les
# reposer sur l'arborescence restaurée — en préfixant par le dossier de
# restauration, puisque le relevé contient des chemins absolus.
sandbox_init

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup de référence"
id=$(latest_id)
snap=${SYSSNAPS}/${id}

# relevé synthétique : les binaires du bac à sable ne portent pas de capacités
mkdir -p "${snap}/meta"
printf '/usr/bin/tool cap_dac_read_search,cap_perfmon=ep\n/usr/bin/fantome cap_net_raw=ep\n' \
	>"${snap}/meta/capabilities.txt"

# faux setcap : l'utilisateur de test n'a pas CAP_SETFCAP, mais on veut vérifier
# quels couples (capacités, chemin) sont demandés
mkdir -p "${TS}/fakebin"
cat >"${TS}/fakebin/setcap" <<'EOS'
#!/usr/bin/env bash
printf '%s\t%s\n' "$1" "$2" >>"${SETCAP_LOG:?}"
EOS
chmod +x "${TS}/fakebin/setcap"
SETCAP_LOG=${TS}/setcap.log

# --- restauration : capacités reposées sur la cible préfixée ----------------
PATH="${TS}/fakebin:${PATH}" SETCAP_LOG="${SETCAP_LOG}" \
	run_capture bsng restore --part system --to "${TS}/restore" --mkdir
assert_eq "0" "${RC}" "restauration"
assert_exists "${TS}/restore/usr/bin/tool"
assert_exists "${SETCAP_LOG}"
appels=$(cat "${SETCAP_LOG}")
assert_contains "${TS}/restore/usr/bin/tool" "${appels}" "chemin préfixé par le dossier de restauration"
assert_contains "cap_dac_read_search,cap_perfmon=ep" "${appels}" "capacités relevées rejouées"
if [[ ${appels} == *fantome* ]]; then
	fail "un binaire absent de la restauration ne doit pas recevoir de capacités"
fi
# Le compte n'est PAS à l'écran : il n'est que dans le journal (voir plus bas).
if [[ ${OUTPUT} == *"1 binary reapplied"* ]]; then
	fail "le compte des capacités s'affiche encore à l'écran"
fi
# …et dans le JOURNAL : il ne le portait pas, si bien que la seule trace d'une
# restauration de capacités était son absence. Un `ui_kv` n'écrit pas au log.
if grep -qs "capabilities: 1 binary reapplied" "${DEST}/.backupsystem/logs"/restore-*.log; then
	ok "le compte des capacités est au journal"
else
	fail "le journal ne dit rien des capacités réappliquées"
fi
# et il n'est plus dit une seconde fois au milieu du run
if [[ ${OUTPUT} == *"file capabilities reapplied"* ]]; then
	fail "le compte des capacités est annoncé deux fois (bloc de fin + ligne INFO)"
fi
# Deux colonnes, comme tout le reste du run : l'étiquette « capabilities », puis
# le fait. Un fichier manquant reste signalé pour une restauration d'ARBRE.
assert_contains "not reapplied: 1 missing file from the restore" "${OUTPUT}" "fichier manquant signalé"
assert_contains "INFO    capabilities" "${OUTPUT}" "le fichier manquant tient dans la grille à deux colonnes"

# --- --no-capabilities : aucune tentative ---------------------------------
: >"${SETCAP_LOG}"
PATH="${TS}/fakebin:${PATH}" SETCAP_LOG="${SETCAP_LOG}" \
	run_capture bsng restore --part system --to "${TS}/restore2" --mkdir --no-capabilities
assert_eq "0" "${RC}" "restauration --no-capabilities"
assert_eq "" "$(cat "${SETCAP_LOG}")" "--no-capabilities ne doit rien reposer"

# --- dry-run : annonce sans appel -----------------------------------------
set +e
OUTPUT=$(
	PATH="${TS}/fakebin:${PATH}" SETCAP_LOG="${SETCAP_LOG}" \
		"${BSNG_BIN}" --no-color --config "${CONF}" restore --part system --to "${TS}/restore3" --mkdir --dry-run 2>&1
)
RC=$?
set -e
assert_eq "0" "${RC}" "restauration en simulation"
assert_contains "reapplying file capabilities (2 recorded entries)" "${OUTPUT}" "simulation de la repose"
assert_eq "" "$(cat "${SETCAP_LOG}")" "aucun setcap en simulation"

# --- sans relevé : silence ------------------------------------------------
rm -f -- "${snap}/meta/capabilities.txt"
PATH="${TS}/fakebin:${PATH}" SETCAP_LOG="${SETCAP_LOG}" \
	run_capture bsng restore --part system --to "${TS}/restore4" --mkdir
assert_eq "0" "${RC}" "restauration sans relevé"
assert_eq "" "$(cat "${SETCAP_LOG}")" "sans capabilities.txt, rien n'est reposé"

printf 'restauration des capacités : ok\n'
