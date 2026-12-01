#!/bin/bash
# Corps invité : les TROIS transports de destination (local, mountpoint, ssh),
# chacun avec la même campagne — init, backup ×2, list, verify, restore, prune,
# delete logs — plus les refus qui comptent.
#
# Un seul démarrage : pas de PHASE1_END (l'hôte ne relance pas), et l'invité
# s'éteint lui-même.
#
# Marqueurs : MARKER:<NOM>_RC=<code> pour chaque commande, MARKER:<NOM>=ok|ko pour
# chaque assertion, MARKER:<NOM>_SNAPSHOTS=<n> pour les décomptes. Noms en
# MAJUSCULES sans tiret : l'hôte filtre sur [A-Z0-9_].

BS=/usr/local/bin/backupsystem
LOG=/root/bs.log
SRC=/srv/src
: >"${LOG}"

mark() { printf 'MARKER:%s\n' "$*" >/dev/console; }
# Un arrêt silencieux coûte une campagne entière à deviner où le script s'est
# tu : on marque toujours la ligne et le code de sortie.
BSNG_GUEST_DONE=0
trap 'rc=$?; ((BSNG_GUEST_DONE)) || mark "ABORT_LINE=${LINENO} RC=${rc}"' EXIT
note() { printf -- '--- %s\n' "$*" >>"${LOG}"; }

# expect <attendu> <nom> <commande...> : succès ET code exact
expect() {
    local want=$1 name=${2//-/_}
    name=${name^^}
    shift 2
    note "${name} :: attendu ${want} :: $*"
    local before after rc
    before=$(wc -l <"${LOG}")
    "$@" >>"${LOG}" 2>&1
    rc=$?
    after=$(wc -l <"${LOG}")
    mark "${name}_RC=${rc}"
    if [[ ${rc} == "${want}" ]]; then
        mark "${name}=ok"
    else
        mark "${name}=ko(attendu ${want}, obtenu ${rc})"
        sed -n "$((before + 1)),${after}p" "${LOG}" | tail -8 | sed 's/^/MARKER:OUT /' >/dev/console
    fi
    return 0
}

# expect_fail <nom> <commande...> : échec attendu, code non nul
expect_fail() {
    local name=${1//-/_}
    name=${name^^}
    shift
    note "${name} :: échec attendu :: $*"
    local before after rc
    before=$(wc -l <"${LOG}")
    "$@" >>"${LOG}" 2>&1
    rc=$?
    after=$(wc -l <"${LOG}")
    mark "${name}_RC=${rc}"
    if ((rc != 0)); then
        mark "${name}=ok"
    else
        mark "${name}=ko(refus attendu, code 0)"
        sed -n "$((before + 1)),${after}p" "${LOG}" | tail -8 | sed 's/^/MARKER:OUT /' >/dev/console
    fi
    return 0
}

count_snapshots() { # count_snapshots <fichier-de-config>
    "${BS}" --config "$1" list --json 2>/dev/null | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    s = d.get("snapshots", d if isinstance(d, list) else [])
    print(len(s))
except Exception:
    print("erreur")'
}

# Identifiant du snapshot le plus récent (tri lexicographique = chronologique).
latest_id() {
    "${BS}" --config "$1" list --json 2>/dev/null | python3 -c 'import json,sys
try:
    s = json.load(sys.stdin).get("snapshots", [])
    print(sorted(x["id"] for x in s)[-1] if s else "")
except Exception:
    print("")'
}

# Exécute une commande et remonte sa ligne « contrôle » en marqueur : c'est là
# que verify annonce le volume couvert.
run_capture_mark() {
    local m=$1
    shift
    local out line
    out=$("$@" 2>&1)
    line=$(printf '%s\n' "${out}" | sed -n 's/.*contrôle *//p' | head -1)
    mark "${m}=${line:-?}"
}

# ------------------------------------------------------------------ préparatifs

prepare_source() {
    rm -rf "${SRC}"
    mkdir -p "${SRC}/sub" "${SRC}/other"
    printf 'contenu stable\n' >"${SRC}/sub/a.txt"
    printf 'autre\n' >"${SRC}/other/b.txt"
    dd if=/dev/urandom of="${SRC}/sub/rand.bin" bs=1k count=64 status=none
    chmod 4755 "${SRC}/sub/a.txt"
    ln -sf a.txt "${SRC}/sub/lien"
    ln -f "${SRC}/sub/a.txt" "${SRC}/sub/dur"
    mkdir -p "${SRC}/sub/sous-dossier"
    printf 'profond\n' >"${SRC}/sub/sous-dossier/c.txt"
    mark "SOURCE_FILES=$(find "${SRC}" | wc -l)"
}

# destination montée pour de vrai : boucle ext4, donc un point de montage au sens
# de findmnt — ce qu'exige le transport mountpoint.
prepare_fakeroot() {
    mkdir -p /srv/fakeroot/etc /srv/fakeroot/usr/bin /srv/fakeroot/var/log
    printf 'faux systeme\n' >/srv/fakeroot/etc/motd
    printf 'idonness\n' >/srv/fakeroot/etc/hostname
    dd if=/dev/urandom of=/srv/fakeroot/usr/bin/gros bs=1M count=8 status=none
    dd if=/dev/urandom of=/srv/fakeroot/var/log/journal bs=1M count=4 status=none
}

prepare_mount() {
    mkdir -p /srv
    rm -f /srv/mount.img
    dd if=/dev/zero of=/srv/mount.img bs=1M count=3072 status=none
    mkfs.ext4 -q -F /srv/mount.img
    mkdir -p /srv/mount
    mount -o loop /srv/mount.img /srv/mount
    # Une racine système FACTICE et petite : ce scénario éprouve le TRANSPORT,
    # pas la capacité du disque du harnais. Copier deux fois le système entier
    # dans une image de boucle la remplissait (rsync 11), et l'échec ne disait
    # rien de l'outil. L'échappatoire est celle prévue pour les tests.
    prepare_fakeroot
    mark "MOUNT_READY=$(findmnt -n -o TARGET -T /srv/mount 2>/dev/null)"
}

# serveur ssh sur cette même machine : l'invité est client ET serveur, ce qui
# exerce le vrai chemin (ssh, sudo rsync, assistants root, verrou mkdir).
prepare_ssh() {
    export DEBIAN_FRONTEND=noninteractive
    # Debian ou Fedora : la campagne est la même, seul le gestionnaire change.
    if command -v apt-get >/dev/null; then
        apt-get -qq update >>"${LOG}" 2>&1
        DEBIAN_FRONTEND=noninteractive apt-get -qq install -y \
            openssh-server sudo rsync e2fsprogs >>"${LOG}" 2>&1
    elif command -v dnf >/dev/null; then
        dnf -q install -y openssh-server sudo rsync e2fsprogs >>"${LOG}" 2>&1 ||
            dnf -q install -y openssh-server sudo rsync >>"${LOG}" 2>&1
    else
        zypper --non-interactive install --no-recommends \
            openssh-server sudo rsync e2fsprogs >>"${LOG}" 2>&1 ||
            zypper --non-interactive install --no-recommends \
                openssh-server sudo rsync >>"${LOG}" 2>&1
    fi
    id alice >/dev/null 2>&1 || useradd -m -s /bin/bash alice
    mkdir -p /root/.ssh /home/alice/.ssh
    [[ -f /root/.ssh/id_ed25519 ]] || ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519
    cp -f /root/.ssh/id_ed25519.pub /home/alice/.ssh/authorized_keys
    chown -R alice:alice /home/alice/.ssh
    chmod 700 /home/alice/.ssh
    chmod 600 /home/alice/.ssh/authorized_keys
    # AUCUNE règle générale : l'accès root du serveur doit venir uniquement de
    # prepare-nas.sh (rsync + les deux assistants). Une règle « ALL » masquerait
    # un sudoers incomplet, qui est précisément ce qu'on veut éprouver.
    # Debian nomme l'unité « ssh », Fedora « sshd »
    systemctl enable --now sshd >>"${LOG}" 2>&1 || systemctl enable --now ssh >>"${LOG}" 2>&1
    # le script de préparation du NAS, celui que l'utilisateur lance pour de vrai
    SUDO_USER=alice BSNG_RM_ROOT=/srv/ssh-repo \
        bash /root/backupsystemNG/share/nas/prepare-nas.sh --apply >>"${LOG}" 2>&1
    mark "NAS_PREP_RC=$?"
    expect 0 ssh_reachable ssh -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null alice@127.0.0.1 true
}

# ------------------------------------------------------------------- scénarios

scenario() { # scenario <nom> <transport> <destination>
    local name=${1//-/_}
    name=${name^^}
    local transport=$2 dest=$3
    local cfg="/root/bs-${1}.conf"
    # Le transport montage travaille sur une image de boucle : on lui donne une
    # racine système factice. Les transports local et ssh sauvegardent la vraie,
    # qui est le cas réaliste.
    # Le transport montage et le transport local éprouvent le TRANSPORT ; seule
    # la passe ssh sauvegarde le vrai système, pour la vraisemblance (volume,
    # attributs, sockets). Copier trois fois un système Debian sous TCG coûtait
    # plus que la limite de temps de la campagne — et une campagne tuée se
    # terminait « rc=0 », donc verte en apparence.
    if [[ ${transport} == mountpoint || ${transport} == local ]]; then
        export BSNG_TESTING=1 BSNG_SYSTEM_SOURCE=/srv/fakeroot
    else
        unset BSNG_TESTING BSNG_SYSTEM_SOURCE
    fi
    rm -f "${cfg}"
    mkdir -p "${dest}"

    expect 0 "${name}_INIT" "${BS}" --config "${cfg}" init \
        --destination "${dest}" --transport "${transport}" --yes
    # DATA_PATHS ne porte que des entrées RELATIVES à DATA_ROOT.
    expect 0 "${name}_DROOT" "${BS}" --config "${cfg}" config set DATA_ROOT "${SRC}"
    expect 0 "${name}_DATA" "${BS}" --config "${cfg}" config set DATA_PATHS "sub other"
    expect 0 "${name}_MINFREE" "${BS}" --config "${cfg}" config set MIN_FREE 80M

    if [[ ${transport} == ssh ]]; then
        # serveur = cette machine ; SSH_PATH désigne le dépôt dans SA vue
        expect 0 "${name}_HOST" "${BS}" --config "${cfg}" config set SSH_HOST alice@127.0.0.1
        expect 0 "${name}_PATH" "${BS}" --config "${cfg}" config set SSH_PATH "${dest}"
        expect 0 "${name}_RSYNC" "${BS}" --config "${cfg}" config set SSH_RSYNC_PATH "sudo /usr/bin/rsync"
        expect 0 "${name}_TRANSP" "${BS}" --config "${cfg}" config set DEST_TRANSPORT ssh
    fi

    expect 0 "${name}_CHECK" "${BS}" --config "${cfg}" config check
    expect 0 "${name}_B1" "${BS}" --config "${cfg}" backup --only system,data --yes
    sleep 1
    expect 0 "${name}_B2" "${BS}" --config "${cfg}" backup --only data --yes
    mark "${name}_SNAPSHOTS=$(count_snapshots "${cfg}")"

    expect 0 "${name}_LIST" "${BS}" --config "${cfg}" list
    expect 0 "${name}_JSON" "${BS}" --config "${cfg}" list --json
    expect 0 "${name}_LATEST" "${BS}" --config "${cfg}" list --snapshot latest

    rm -rf "/tmp/r-${name}"
    expect 0 "${name}_RESTORE" "${BS}" --config "${cfg}" restore \
        --snapshot latest --part data --source "${SRC}/sub" --to "/tmp/r-${name}" --mkdir
    if cmp -s "${SRC}/sub/a.txt" "/tmp/r-${name}/a.txt" 2>/dev/null; then
        mark "${name}_RESTORE_CMP=ok"
    else
        mark "${name}_RESTORE_CMP=ko"
        find "/tmp/r-${name}" -maxdepth 3 -printf 'MARKER:RESTTREE %p\n' >/dev/console 2>/dev/null
    fi
    rm -rf "/tmp/r-${name}"

    # --- verify : intégrité par défaut, refus sans empreintes -----------------
    # CHECKSUMS reste false dans cette phase : verify doit REFUSER (4), pas se
    # rabattre sur la lisibilité.
    expect 4 "${name}_VERIFY_SANS" "${BS}" --config "${cfg}" verify --snapshot latest
    expect 0 "${name}_HEALTH" "${BS}" --config "${cfg}" verify --snapshot latest --health

    # --- CHECKSUMS=random borné par le budget ---------------------------------
    expect 0 "${name}_CKR" "${BS}" --config "${cfg}" config set CHECKSUMS random
    expect 0 "${name}_BUDGET" "${BS}" --config "${cfg}" config set CHECKSUM_SAMPLE 1M
    sleep 1
    expect 0 "${name}_B3" "${BS}" --config "${cfg}" backup --only data --yes
    expect 0 "${name}_VERIFY_R" "${BS}" --config "${cfg}" verify --snapshot latest --part data
    mark "${name}_ECHANTILLON=$(wc -l <"${dest}/$(hostname -s)/snapshots/data/$(latest_id "${cfg}")/checksums.sha256" 2>/dev/null)"
    run_capture_mark "${name}_COUVERTURE" "${BS}" --config "${cfg}" verify --snapshot latest --part data

    # --- CHECKSUMS=full : contrôle complet, puis corruption détectée ----------
    expect 0 "${name}_CKF" "${BS}" --config "${cfg}" config set CHECKSUMS full
    sleep 1
    expect 0 "${name}_B4" "${BS}" --config "${cfg}" backup --only system,data --yes
    expect 0 "${name}_VERIFY_F" "${BS}" --config "${cfg}" verify --snapshot latest
    id=$(latest_id "${cfg}")
    fautif=$(find "${dest}/$(hostname -s)/snapshots/data/${id}/data" -type f 2>/dev/null | head -1)
    if [[ -n ${fautif} ]]; then
        printf 'corrompu\n' >>"${fautif}"
        expect 10 "${name}_VERIFY_CORROMPU" "${BS}" --config "${cfg}" verify --snapshot latest
    else
        mark "${name}_VERIFY_CORROMPU=ko(aucun fichier)"
    fi
    expect 0 "${name}_CKOFF" "${BS}" --config "${cfg}" config set CHECKSUMS false

    # --- chroot dans un système (busybox statique : il ne dépend de rien) -----
    # Prouve la chaîne complète : montage de /proc, entrée, commande, sortie,
    # démontage. Un shell dynamique copié ne démarrerait pas dans le chroot.
    if [[ -x /bin/sh ]]; then
        # Un shell dynamique suffit si on emmène ses bibliothèques : busybox
        # n'existe pas dans les dépôts Rocky/RHEL, et un paquet absent annulerait
        # toute l'installation du seed.
        tree="/tmp/mini-${name}"
        rm -rf "${tree}"
        mkdir -p "${tree}/bin" "${tree}/lib" "${tree}/lib64" "${tree}/etc"
        cp -f /bin/sh "${tree}/bin/sh"
        ldd /bin/sh 2>/dev/null | grep -oE '/[^ ]+' | while read -r lib; do
            mkdir -p "${tree}$(dirname "${lib}")"
            cp -f "${lib}" "${tree}${lib}" 2>/dev/null || true
        done
        # lire /proc/self/mounts depuis l'intérieur PROUVE que /proc a été monté
        printf 'read l </proc/self/mounts && echo CHROOT_INSIDE\n' |
            expect 0 "${name}_CHROOT" "${BS}" chroot --to "${tree}" --shell /bin/sh
        if mountpoint -q "${tree}/proc" 2>/dev/null; then
            mark "${name}_CHROOT_UMOUNT=ko"
        else
            mark "${name}_CHROOT_UMOUNT=ok"
        fi
        rm -rf "${tree}"
    else
        mark "${name}_CHROOT=ko(/bin/sh absent)"
    fi

    expect 0 "${name}_PRUNE" "${BS}" --config "${cfg}" prune --keep-system-last 1 --yes
    mark "${name}_AFTER_PRUNE=$(count_snapshots "${cfg}")"
    expect 0 "${name}_LOGS" "${BS}" --config "${cfg}" delete logs --yes
    expect 0 "${name}_DOCTOR" "${BS}" --config "${cfg}" doctor
}

# ------------------------------------------------------------------------ main

mark "PHASE1_START"
prepare_source
prepare_fakeroot

# 1. transport local : n'importe quel chemin
scenario local local /srv/dest-local

# 2. transport mountpoint : refus sur un chemin non monté, succès sur un volume
expect_fail mountpoint_refus "${BS}" --config /root/bs-refus.conf init \
    --destination /srv/pas-monte --transport mountpoint --yes
prepare_mount
scenario mountpoint mountpoint /srv/mount

# 3. transport ssh : rien de monté côté client
prepare_ssh
rm -rf /srv/ssh-repo
mkdir -p /srv/ssh-repo
scenario ssh local /srv/ssh-repo

BSNG_GUEST_DONE=1
mark "TRANSPORTS_DONE"
sync
poweroff
exit 0
