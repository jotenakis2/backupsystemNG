#!/bin/bash
# Sonde ciblée : que produit 'backup --only system,data' ?
BS=/usr/local/bin/backupsystem
DEST=/srv/backups
mark() { printf 'MARKER:%s\n' "$*" > /dev/console; }
run() { local n=$1; shift; "$@" >/tmp/x 2>&1; local rc=$?; mark "${n}_RC=${rc}"; tail -8 /tmp/x | sed 's/^/MARKER:OUT /' > /dev/console; }

mark "COMBO_START"
mkdir -p "${DEST}"
run init "${BS}" init --destination "${DEST}" --transport local --yes
run set_paths "${BS}" config set DATA_ROOT /srv
run set_paths2 "${BS}" config set DATA_PATHS "."
run set_free "${BS}" config set MIN_FREE 200M
run backup_combo "${BS}" backup --only system,data --yes

mark "LISTE_JSON"
"${BS}" list --json 2>/dev/null | head -40 | sed 's/^/MARKER:JSON /' > /dev/console
mark "CONTENUS"
for d in "${DEST}"/bs-test/snapshots/*/; do
    printf 'MARKER:SNAP %s -> %s\n' "$(basename "${d}")" \
        "$(find "${d}" -maxdepth 1 -mindepth 1 -printf '%f ')" > /dev/console
done
mark "COMBO_END"
sync
systemctl poweroff
