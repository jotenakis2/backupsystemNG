#!/bin/bash
# Corps invité : exerce toutes les fonctions de backupsystemNG, puis redémarre
# pour vérifier que la planification systemd survit.
# Marqueurs sur /dev/console : l'hôte les lit dans le journal série.

BS=/usr/local/bin/backupsystem
DEST=/srv/backups
LOG=/root/bs.log
PHASE_FILE=/root/bs-phase
: >"${LOG}"

mark() { printf 'MARKER:%s\n' "$*" > /dev/console; }
note() { printf -- '--- %s\n' "$*" >>"${LOG}"; }

run() { # run <nom> <commande...>
    local name=$1
    shift
    note "${name} :: $*"
    local before after rc
    before=$(wc -l <"${LOG}")
    "$@" >>"${LOG}" 2>&1
    rc=$?
    mark "${name}_RC=${rc}"
    if (( rc != 0 )); then
        after=$(wc -l <"${LOG}")
        note "sortie de ${name} (${before}->${after})"
        sed -n "$((before + 1)),${after}p" "${LOG}" | head -12 | sed 's/^/MARKER:OUT /' > /dev/console
    fi
    return 0
}

count_snapshots() {
    "${BS}" list --json 2>/dev/null | python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    s=d.get("snapshots", d if isinstance(d,list) else [])
    print(len(s))
except Exception:
    print("erreur")'
}

phase2() {
    mark "PHASE2_START"
    systemctl is-system-running >>"${LOG}" 2>&1
    note "unités planifiées"
    systemctl list-timers 'backupsystem*' --all --no-pager >>"${LOG}" 2>&1
    printf 'MARKER:TIMERS=%s\n' "$(systemctl list-timers 'backupsystem*' --all --no-pager 2>/dev/null | grep -c backupsystem)" > /dev/console
    find /etc/systemd/system -maxdepth 1 -mindepth 1 -iname '*backup*' \
        -printf 'MARKER:PHASE2_UNIT %f\n' > /dev/console
    printf 'MARKER:PHASE2_CONFDIR=%s\n' "$(find /etc/backupsystemNG -maxdepth 1 -mindepth 1 -printf '%f ' 2>&1)" > /dev/console
    printf 'MARKER:TIMER_ENABLED=%s\n' "$(systemctl is-enabled backupsystem-backup-system.timer 2>&1)" > /dev/console
    run doctor_after_reboot "${BS}" doctor
    run list_after_reboot "${BS}" list
    printf 'MARKER:SNAPSHOTS_AFTER_REBOOT=%s\n' "$(count_snapshots)" > /dev/console
    printf 'MARKER:FAILED_UNITS=%s\n' "$(systemctl list-units --state=failed --no-legend --no-pager 2>/dev/null | wc -l)" > /dev/console
    run delete_backups "${BS}" delete backups --yes
    printf 'MARKER:SNAPSHOTS_AFTER_DELETE=%s\n' "$(count_snapshots)" > /dev/console
    mark "DONE2"
    sync
    poweroff
    exit 0
}

if [[ -f ${PHASE_FILE} ]]; then
    phase2
fi

mark "PHASE1_START"

# Contenu de données réel, et SÉPARÉ de la destination : une destination située
# dans une source de données est refusée pour récursion (elle se copierait
# elle-même). DEST vit donc à côté de DATA_ROOT, pas dedans.
mkdir -p /srv/data/compte
printf 'notes\n' >/srv/data/compte/notes.txt

# 0. binaire, version, aide
run version "${BS}" version
run help "${BS}" help
printf 'MARKER:VERSION=%s\n' "$("${BS}" version 2>/dev/null | head -1)" > /dev/console

# 1. avant toute configuration : doctor doit signaler l'absence
run doctor_pre "${BS}" doctor

# 2. initialisation sur un dossier local assumé
mkdir -p "${DEST}"
run init "${BS}" init --destination "${DEST}" --transport local --yes

# 3. seconde initialisation sans --reinit : doit refuser
run init_again "${BS}" init --destination "${DEST}" --transport local --yes

# 4. configuration
run conf_path "${BS}" config path
run conf_check "${BS}" config check
run conf_set_paths "${BS}" config set DATA_ROOT /srv/data
run conf_paths "${BS}" config set DATA_PATHS "."
run conf_set_free "${BS}" config set MIN_FREE 500M
run conf_get "${BS}" config get DATA_PATHS
printf 'MARKER:CONF_GET_RAW=%s\n' "$("${BS}" config get DATA_PATHS 2>&1 | head -1)" > /dev/console
run conf_show "${BS}" config show
printf 'MARKER:CONF_GET=%s\n' "$("${BS}" config get DATA_PATHS 2>/dev/null)" > /dev/console

# 5. diagnostic après configuration
run doctor "${BS}" doctor
run doctor_json "${BS}" doctor --json

# 6. simulation puis sauvegarde réelle
run backup_dry "${BS}" backup --dry-run
run backup_both "${BS}" backup --only system,data --yes
sleep 1
run backup_two "${BS}" backup --only data --yes
sleep 1
run backup_three "${BS}" backup --only data --yes

# le snapshot qui porte réellement la partie system (PARTS=system)
SYSTEM_ID=$("${BS}" list --json 2>/dev/null | python3 -c 'import json,sys
try:
    for s in json.load(sys.stdin).get("snapshots", []):
        if "system" in str(s.get("parts", "")).split(","):
            print(s["id"]); break
except Exception: pass')
printf 'MARKER:SYSTEM_SNAPSHOT=%s\n' "${SYSTEM_ID}" > /dev/console

printf 'MARKER:SNAPSHOTS=%s\n' "$(count_snapshots)" > /dev/console

# 7. listes
run list "${BS}" list
run list_json "${BS}" list --json
run list_files "${BS}" list --snapshot latest

# 8. vérification
# --health : structure et lecture seule, sans empreinte → doit passer.
run verify_health "${BS}" verify --snapshot latest --health
# Sans empreintes enregistrées, `verify` REFUSE (4) en nommant les remèdes :
# c'est le contrat, pas une panne — et le marqueur le prouve à chaque campagne.
run verify_nochecksums "${BS}" verify --snapshot latest --sample 50

# 9. restauration
rm -rf /tmp/r-system /tmp/r-data
run restore_system "${BS}" restore --snapshot "${SYSTEM_ID:-latest}" --part system --to /tmp/r-system --mkdir
# La sortie d'arbre data se demande par sa racine : DATA_PATHS="." sur
# DATA_ROOT=/srv/data, donc l'entrée enregistrée est /srv/data (et /etc n'est
# pas dans les données — c'est la partie system qui le porte).
run restore_etc "${BS}" restore --snapshot latest --part data --source /srv/data --to /tmp/r-data --mkdir
if cmp -s /etc/hostname /tmp/r-system/etc/hostname 2>/dev/null; then
    printf 'MARKER:RESTORE_COMPARE=identique\n' > /dev/console
else
    printf 'MARKER:RESTORE_COMPARE=different\n' > /dev/console
fi

# les restaurations ont servi : on libère la place avant l'archive
rm -rf /tmp/r-system /tmp/r-data

# 10. archive + empreinte
mkdir -p /tmp/arch
# `latest` existe dans les deux arbres : l'arbre se demande maintenant
# explicitement (sans --part, la lecture est refusée en nommant les deux).
run archive "${BS}" archive --snapshot "${SYSTEM_ID:-latest}" --part system --output /tmp/arch
printf 'MARKER:ARCHIVE_FILES=%s\n' "$(find /tmp/arch -maxdepth 1 -mindepth 1 -printf '%f ' 2>/dev/null)" > /dev/console
if ( cd /tmp/arch && sha256sum -c ./*.sha256 ) >>"${LOG}" 2>&1; then
    printf 'MARKER:ARCHIVE_SHA=ok\n' > /dev/console
else
    printf 'MARKER:ARCHIVE_SHA=echec\n' > /dev/console
fi

# 11. verrou : une seconde sauvegarde pendant qu'il est tenu doit refuser
flock "${DEST}/.backupsystem/lock" sleep 30 &
LOCK_PID=$!
sleep 2
run backup_locked "${BS}" backup --only data --yes
kill "${LOCK_PID}" 2>/dev/null
wait "${LOCK_PID}" 2>/dev/null

# 12. rétention
run prune "${BS}" prune --keep-system-last 2 --yes
printf 'MARKER:SNAPSHOTS_AFTER_PRUNE=%s\n' "$(count_snapshots)" > /dev/console

# 13. suppressions non destructives (logs, dossiers de restauration)
run delete_logs "${BS}" delete logs --yes
run delete_restore "${BS}" delete restore --yes

# 13bis. envoi cloud sans rclone installé : échec attendu, code 7
ARCH=""
for f in /tmp/arch/*.tar.zst; do
    if [[ -f ${f} ]]; then
        ARCH=${f}
        break
    fi
done
if [[ -n ${ARCH} ]]; then
    run push_no_rclone "${BS}" push --archive "${ARCH}" --remote "Test:chemin"
fi

# 14. planification systemd (vraie, activée : le redémarrage doit la retrouver)
run schedule "${BS}" schedule install --daily 03:30
printf 'MARKER:UNITS=%s\n' "$(find /etc/systemd/system -maxdepth 1 -mindepth 1 -iname '*backup*' | wc -l)" > /dev/console
find /etc/systemd/system -maxdepth 1 -mindepth 1 -iname '*backup*' \
    -printf 'MARKER:UNITFILE %f\n' > /dev/console

# 15. garde-fou : destination dangereuse refusée
run guard_root "${BS}" init --destination / --yes
run guard_dev "${BS}" init --destination /dev --yes

# 16. TUI : interactif, non testable sans terminal
mark "TUI=non_teste"

mark "PHASE1_END"
sync
echo 2 >"${PHASE_FILE}"
systemctl reboot
