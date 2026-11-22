#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- rsync code 23 -> success_warnings, conservé par la rétention --------
FAKEBIN="${TS}/fakebin"
mkdir -p -- "${FAKEBIN}"
real_rsync=$(command -v rsync)
cat >"${FAKEBIN}/rsync" <<EOF
#!/usr/bin/env bash
# shellcheck shell=bash
"${real_rsync}" "\$@"
rc=\$?
if ((rc == 0)); then
	exit 23
fi
exit "\${rc}"
EOF
chmod +x -- "${FAKEBIN}/rsync"

run_capture env PATH="${FAKEBIN}:${PATH}" "${BSNG_BIN}" --no-color --config "${CONF}" backup --only system
assert_eq "0" "${RC}" "backup avec rsync 23"
idw=$(latest_id)
assert_eq "success_warnings" "$(sed -n 's/^STATUS=//p' "${SYSSNAPS}/${idw}/manifest.env")" "statut success_warnings"
assert_eq "1" "$(sed -n 's/^WARNINGS=//p' "${SYSSNAPS}/${idw}/manifest.env")" "WARNINGS=1"
assert_contains "23" "$(sed -n 's/^WARNING_CODES=//p' "${SYSSNAPS}/${idw}/manifest.env")" "WARNING_CODES contient 23"
assert_contains "success_warnings" "${OUTPUT}" "statut lisible affiché"

run_capture bsng list snapshots
assert_contains "success_warnings" "${OUTPUT}" "list affiche success_warnings"
assert_contains "23" "${OUTPUT}" "list affiche le code d'avertissement"

# conservé par la rétention
sleep 1
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" backup --only system
assert_eq "0" "${RC}" "backup sain de référence"
ids=$(latest_id)
run_capture bsng prune --keep-system-last 1 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --dry-run --yes
assert_eq "0" "${RC}" "prune dry-run"
assert_contains "${idw}" "${OUTPUT}" "snapshot en avertissement éligible au plan"
# le dernier (sain) est conservé, l'avertissement est dans les victimes selon politique -> ici keep-last 1 garde le dernier (ids), donc idw est supprimable : normal
run_capture bsng prune --keep-system-last 2 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --yes
assert_eq "0" "${RC}" "prune conserve les snapshots sains"
assert_exists "${SYSSNAPS}/${idw}" "snapshot success_warnings conservé"
assert_exists "${SYSSNAPS}/${ids}" "snapshot success conservé"

# --- snapshot failed jamais seul conservé ; plan vide -> refus ------------
rm -rf -- "${SNAPS}"
mkdir -p -- "${SYSSNAPS}"
mkdir -p -- "${SYSSNAPS}/2026-05-01T02-00-00Z/system"
printf 'SCHEMA=1\nSNAPSHOT_ID=2026-05-01T02-00-00Z\nSTATUS=failed\nPARTS=system\n' >"${SYSSNAPS}/2026-05-01T02-00-00Z/manifest.env"
mkdir -p -- "${SYSSNAPS}/2026-05-02T02-00-00Z/system"
printf 'SCHEMA=1\nSNAPSHOT_ID=2026-05-02T02-00-00Z\nSTATUS=success\nPARTS=system\n' >"${SYSSNAPS}/2026-05-02T02-00-00Z/manifest.env"
ln -sfn -- "2026-05-02T02-00-00Z" "${SYSSNAPS}/latest"

run_capture bsng prune --keep-system-last 1 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --yes
assert_eq "0" "${RC}" "prune avec snapshot failed"
assert_exists "${SYSSNAPS}/2026-05-02T02-00-00Z" "snapshot sain conservé"
assert_missing "${SYSSNAPS}/2026-05-01T02-00-00Z" "snapshot failed non conservé"

# plan vide / aucun sain conservé -> refus
rm -rf -- "${SNAPS}"
mkdir -p -- "${SYSSNAPS}"
mkdir -p -- "${SYSSNAPS}/2026-06-01T02-00-00Z/system"
printf 'SCHEMA=1\nSNAPSHOT_ID=2026-06-01T02-00-00Z\nSTATUS=failed\nPARTS=system\n' >"${SYSSNAPS}/2026-06-01T02-00-00Z/manifest.env"
ln -sfn -- "2026-06-01T02-00-00Z" "${SYSSNAPS}/latest"

run_capture bsng prune --keep-system-last 1 --keep-system-daily 0 --keep-system-weekly 0 --keep-system-monthly 0 --yes
assert_eq "4" "${RC}" "prune refusé sans snapshot sain"
assert_contains "no healthy snapshot" "${OUTPUT}" "message refus plan vide"
assert_exists "${SYSSNAPS}/2026-06-01T02-00-00Z" "snapshot failed non supprimé"

printf 'rétention/statut : ok\n'
