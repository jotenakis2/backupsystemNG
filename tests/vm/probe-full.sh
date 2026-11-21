#!/bin/bash
# Sonde ciblée : la partie complète est-elle créée quand seul 'full' est demandé ?
BS=/usr/local/bin/backupsystem
DEST=/srv/backups
mark() { printf 'MARKER:%s\n' "$*" > /dev/console; }
run() { local n=$1; shift; "$@" >/tmp/x 2>&1; local rc=$?; mark "${n}_RC=${rc}"; tail -6 /tmp/x | sed 's/^/MARKER:OUT /' > /dev/console; }

mark "SIMPLE_START"
df -h / | tail -1 | sed 's/^/MARKER:DF /' > /dev/console
mkdir -p "$DEST"
run init "$BS" init --destination "$DEST" --transport local --yes
run set_full "$BS" config set FULL_SOURCE /
run set_free "$BS" config set MIN_FREE 200M
run backup_full "$BS" backup --only full --yes
SNAP=""
for d in "$DEST"/bs-test/snapshots/*; do
    if [[ -d $d ]]; then
        SNAP=$d
        break
    fi
done
mark "SNAP=${SNAP}"
printf 'MARKER:SNAP_CONTENT %s\n' "$(find "$SNAP" -maxdepth 1 -mindepth 1 -printf '%f ' 2>/dev/null)" > /dev/console
du -sh "${SNAP}" 2>/dev/null | sed 's/^/MARKER:SNAP_DU /' > /dev/console
df -h / | tail -1 | sed 's/^/MARKER:DF2 /' > /dev/console
run restore_full "$BS" restore --snapshot latest --part full --to /tmp/r-full --mkdir
run ls_restore ls /tmp/r-full
mark "SIMPLE_END"
sync
systemctl poweroff
