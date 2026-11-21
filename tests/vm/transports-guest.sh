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
: >"$LOG"

mark() { printf 'MARKER:%s\n' "$*" >/dev/console; }
note() { printf -- '--- %s\n' "$*" >>"$LOG"; }

# expect <attendu> <nom> <commande...> : succès ET code exact
expect() {
    local want=$1 name=${2//-/_}
    name=${name^^}
    shift 2
    note "${name} :: attendu ${want} :: $*"
    local before after rc
    before=$(wc -l <"$LOG")
    "$@" >>"$LOG" 2>&1
    rc=$?
    after=$(wc -l <"$LOG")
    mark "${name}_RC=${rc}"
    if [[ $rc == "$want" ]]; then
        mark "${name}=ok"
    else
        mark "${name}=ko(attendu ${want}, obtenu ${rc})"
        sed -n "$((before + 1)),${after}p" "$LOG" | tail -8 | sed 's/^/MARKER:OUT /' >/dev/console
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
    before=$(wc -l <"$LOG")
    "$@" >>"$LOG" 2>&1
    rc=$?
    after=$(wc -l <"$LOG")
    mark "${name}_RC=${rc}"
    if ((rc != 0)); then
        mark "${name}=ok"
    else
        mark "${name}=ko(refus attendu, code 0)"
        sed -n "$((before + 1)),${after}p" "$LOG" | tail -8 | sed 's/^/MARKER:OUT /' >/dev/console
    fi
    return 0
}

count_snapshots() { # count_snapshots <fichier-de-config>
    "$BS" --config "$1" list --json 2>/dev/null | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    s = d.get("snapshots", d if isinstance(d, list) else [])
    print(len(s))
except Exception:
    print("erreur")'
}

# ------------------------------------------------------------------ préparatifs

prepare_source() {
    rm -rf "$SRC"
    mkdir -p "$SRC/sub" "$SRC/other"
    printf 'contenu stable\n' >"$SRC/sub/a.txt"
    printf 'autre\n' >"$SRC/other/b.txt"
    dd if=/dev/urandom of="$SRC/sub/rand.bin" bs=1k count=64 status=none
    chmod 4755 "$SRC/sub/a.txt"
    ln -sf a.txt "$SRC/sub/lien"
    ln -f "$SRC/sub/a.txt" "$SRC/sub/dur"
    mkdir -p "$SRC/sub/sous-dossier"
    printf 'profond\n' >"$SRC/sub/sous-dossier/c.txt"
    mark "SOURCE_FILES=$(find "$SRC" | wc -l)"
}

# destination montée pour de vrai : boucle ext4, donc un point de montage au sens
# de findmnt — ce qu'exige le transport mountpoint.
prepare_mount() {
    mkdir -p /srv
    rm -f /srv/mount.img
    dd if=/dev/zero of=/srv/mount.img bs=1M count=384 status=none
    mkfs.ext4 -q -F /srv/mount.img
    mkdir -p /srv/mount
    mount -o loop /srv/mount.img /srv/mount
    mark "MOUNT_READY=$(findmnt -n -o TARGET -T /srv/mount 2>/dev/null)"
}

# serveur ssh sur cette même machine : l'invité est client ET serveur, ce qui
# exerce le vrai chemin (ssh, sudo rsync, assistants root, verrou mkdir).
prepare_ssh() {
    export DEBIAN_FRONTEND=noninteractive
    apt-get -qq update >>"$LOG" 2>&1
    apt-get -qq install -y openssh-server sudo rsync e2fsprogs >>"$LOG" 2>&1
    id olivier >/dev/null 2>&1 || useradd -m -s /bin/bash olivier
    mkdir -p /root/.ssh /home/olivier/.ssh
    [[ -f /root/.ssh/id_ed25519 ]] || ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519
    cp -f /root/.ssh/id_ed25519.pub /home/olivier/.ssh/authorized_keys
    chown -R olivier:olivier /home/olivier/.ssh
    chmod 700 /home/olivier/.ssh
    chmod 600 /home/olivier/.ssh/authorized_keys
    # AUCUNE règle générale : l'accès root du serveur doit venir uniquement de
    # prepare-nas.sh (rsync + les deux assistants). Une règle « ALL » masquerait
    # un sudoers incomplet, qui est précisément ce qu'on veut éprouver.
    systemctl enable --now ssh >>"$LOG" 2>&1
    # le script de préparation du NAS, celui que l'utilisateur lance pour de vrai
    SUDO_USER=olivier BSNG_RM_ROOT=/srv/ssh-repo \
        bash /root/backupsystemNG/share/nas/prepare-nas.sh --apply >>"$LOG" 2>&1
    mark "NAS_PREP_RC=$?"
    expect 0 ssh_reachable ssh -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null olivier@127.0.0.1 true
}

# ------------------------------------------------------------------- scénarios

scenario() { # scenario <nom> <transport> <destination>
    local name=${1//-/_}
    name=${name^^}
    local transport=$2 dest=$3
    local cfg="/root/bs-${1}.conf"
    rm -f "$cfg"
    mkdir -p "$dest"

    expect 0 "${name}_INIT" "$BS" --config "$cfg" init \
        --destination "$dest" --transport "$transport" --yes
    expect 0 "${name}_FULLSRC" "$BS" --config "$cfg" config set FULL_SOURCE "$SRC"
    expect 0 "${name}_SOURCES" "$BS" --config "$cfg" config set SOURCES "$SRC/sub $SRC/other"
    expect 0 "${name}_MINFREE" "$BS" --config "$cfg" config set MIN_FREE 80M

    if [[ $transport == ssh ]]; then
        # serveur = cette machine ; SSH_PATH désigne le dépôt dans SA vue
        expect 0 "${name}_HOST" "$BS" --config "$cfg" config set SSH_HOST olivier@127.0.0.1
        expect 0 "${name}_PATH" "$BS" --config "$cfg" config set SSH_PATH "$dest"
        expect 0 "${name}_RSYNC" "$BS" --config "$cfg" config set SSH_RSYNC_PATH "sudo /usr/bin/rsync"
        expect 0 "${name}_TRANSP" "$BS" --config "$cfg" config set DEST_TRANSPORT ssh
    fi

    expect 0 "${name}_CHECK" "$BS" --config "$cfg" config check
    expect 0 "${name}_B1" "$BS" --config "$cfg" backup --only full,specific,meta --yes
    sleep 1
    expect 0 "${name}_B2" "$BS" --config "$cfg" backup --only specific --yes
    mark "${name}_SNAPSHOTS=$(count_snapshots "$cfg")"

    expect 0 "${name}_LIST" "$BS" --config "$cfg" list
    expect 0 "${name}_JSON" "$BS" --config "$cfg" list --json
    expect 0 "${name}_LATEST" "$BS" --config "$cfg" list --snapshot latest
    expect 0 "${name}_VERIFY" "$BS" --config "$cfg" verify --snapshot latest --sample 40

    rm -rf "/tmp/r-${name}"
    expect 0 "${name}_RESTORE" "$BS" --config "$cfg" restore \
        --snapshot latest --part specific --source "$SRC/sub" --to "/tmp/r-${name}" --mkdir
    if cmp -s "$SRC/sub/a.txt" "/tmp/r-${name}/srv/src/sub/a.txt" 2>/dev/null ||
        cmp -s "$SRC/sub/a.txt" "/tmp/r-${name}/a.txt" 2>/dev/null; then
        mark "${name}_RESTORE_CMP=ok"
    else
        mark "${name}_RESTORE_CMP=ko"
        find "/tmp/r-${name}" -maxdepth 3 -printf 'MARKER:RESTTREE %p\n' >/dev/console 2>/dev/null
    fi
    rm -rf "/tmp/r-${name}"

    expect 0 "${name}_PRUNE" "$BS" --config "$cfg" prune --keep-last 1 --yes
    mark "${name}_AFTER_PRUNE=$(count_snapshots "$cfg")"
    expect 0 "${name}_LOGS" "$BS" --config "$cfg" delete logs --yes
    expect 0 "${name}_DOCTOR" "$BS" --config "$cfg" doctor
}

# ------------------------------------------------------------------------ main

mark "PHASE1_START"
prepare_source

# 1. transport local : n'importe quel chemin
scenario local local /srv/dest-local

# 2. transport mountpoint : refus sur un chemin non monté, succès sur un volume
expect_fail mountpoint_refus "$BS" --config /root/bs-refus.conf init \
    --destination /srv/pas-monte --transport mountpoint --yes
prepare_mount
scenario mountpoint mountpoint /srv/mount

# 3. transport ssh : rien de monté côté client
prepare_ssh
rm -rf /srv/ssh-repo
mkdir -p /srv/ssh-repo
scenario ssh local /srv/ssh-repo

mark "TRANSPORTS_DONE"
sync
poweroff
exit 0
