# Restoring this snapshot

`@@SNAPSHOT@@` — host `@@HOST@@`, parts `@@PARTS@@`, status `@@STATUS@@`.
Written by `@@TOOL@@` @@VERSION@@; recorded on @@RECORDED@@.

<!-- system-only -->
This directory holds the `@@PARTS@@` tree. A run without `--only` writes both
trees and leaves one snapshot per family, under the same identifier — the other
one is in `snapshots/<other family>/@@SNAPSHOT@@/`.
<!-- /system-only -->
<!-- user-only -->
This directory holds the `data` tree, and nothing else: the snapshot comes from
an account repository (`backupsystem --user`), which never saves a machine.
<!-- /user-only -->

There are two ways, and the first one needs nothing but `rsync`. Both are
allowed to fail loudly: a restore is never a one-shot, invisible operation.

Français : [`RESTORE-fr.md`](RESTORE-fr.md).

<!-- system-only -->
## Start here

Three questions, in this order — the answers decide which sections you read.

1. **What am I restoring?** Files only (a document, an account, a service's
   data) → section 2 with `--part data`, or section 1 with `./data/`. A whole
   machine → read in order, and do not skip section 0.
2. **Does the storage exist yet?** If the machine ran on LVM, LUKS or a RAID
   array and the disks are new or wiped, the volumes must be recreated *before*
   anything is written: section 0.
3. **Where is this snapshot?** On a local disk, nothing to do. On an SSH host or
   a NAS, mount it (or `sshfs`) for the plain-rsync route; `backupsystem
   restore` speaks the transport itself if the destination is configured on the
   machine you are working from.

## What is in this directory

    system/   or data/   the files themselves — an ordinary tree, no format of ours
    meta/                what was collected about the machine, see below
    meta/lvm/            volume groups, PVs, LVs and the VG file — only when the system ran on LVM
    logs/                the journal of the run that wrote this snapshot
    manifest.env|json    status, parts, size, file count, checksums
    run-config.env       the settings that produced this snapshot
    RESTORE.md           this file

Nothing is compressed, nothing is in an archive, no tool is needed to read a
file: `cat`, `rsync`, `diff` work directly. The snapshots of one family share
their unchanged files through hard links (`--link-dest`), so copying a file out
of any one of them is enough.

What `meta/` carries, and what each part is for:

    os-release.txt        which distribution this was
    fstab.txt crypttab.txt  what the machine intended to mount
    mounts.txt            what it actually mounted, with the options in force
    disks.txt storage.txt   lsblk: partitions, filesystems, and whether a
                          mountpoint sat on a partition, LVM, LUKS or a RAID set
    raid/                 array definitions (mdadm --scan), per-array geometry, mdadm.conf
    capabilities.txt      file capabilities (the ones that break binaries when lost)
    selinux/              mode, and the local semanage rules
    packages/             pacman/dpkg/rpm lists, plus per-account tool surveys
    cron/                 the system crontab and the users' own
    systemd/              enabled services, running services, timer units
    shell/                PATH and fpath as each account sees them
    root-files.list       what sat at the top of /
    processes.list        what was running
    summary.env           counts, sizes, warnings raised during the run

## 0. Rebuild the storage first, if the machine did not use plain partitions

A file-level backup never sees the volumes: the group, the physical volumes and
the logical volumes are the storage *underneath* the files. Nothing can be
restored onto them until they exist again — which is why this section comes
first, and applies to both routes.

### LVM

The snapshot carries what is needed to recreate the group, provided the machine
had LVM and the tools were installed when it was taken:

    meta/lvm/vgs.txt   name, uuid, size, free, extent size, PV and LV counts
    meta/lvm/pvs.txt   device, uuid, group, size, free, pe_start
    meta/lvm/lvs.txt   every LV: name, uuid, size, attributes, segment type
    meta/lvm/backup/   the VG metadata file, in the format vgcfgrestore reads
                       (the same file also sits in system/etc/lvm/backup/)

The **PV UUID** is the part that decides success: `vgcfgrestore` refuses a group
whose physical volumes do not carry the UUIDs recorded in that file. On disks
that are not the old ones, take the UUID from `meta/lvm/pvs.txt` and hand LVM the
same metadata file it will read afterwards:

    pvcreate --uuid <pv_uuid from pvs.txt> --restorefile meta/lvm/backup/<vg>.conf /dev/sdX
    vgcfgrestore <vg>            # defaults to the copy in /etc/lvm/backup/
    vgchange -ay

The group, its extent size and every LV come back with the same names **and the
same UUIDs**, so the `UUID=` lines already in `/etc/fstab` and `root=` stay valid.
Recreating the volumes by hand (`vgcreate`/`lvcreate`) works too, but allocates
new UUIDs: then step 1 of *Before you boot* is mandatory, and the sizes have to be
read from `lvs.txt`.

### LUKS

The header is not in the backup. `cryptsetup luksFormat` generates a new UUID;
`--uuid <the one in meta/crypttab.txt>` imposes the old one, which keeps
`etc/crypttab` and `root=` valid without editing them. Keyslots are gone: the
passphrase or key file is the only way in, and it was never in the snapshot.

### RAID

The snapshot carries the array's *definition*, not its superblocks — those live
on the disks. With `mdadm` installed, the metadata part gains:

    meta/raid/arrays.txt      the exact line `mdadm --detail --scan` printed:
                              array name, metadata version, UUID, member devices
    meta/raid/detail-mdX.txt  geometry of each array: level, member count, chunk
                              size, state — what `--scan` does not print at all
    meta/raid/mdadm.conf      the machine's own mdadm configuration, when it had one

Same disks, superblocks intact: `mdadm --assemble --scan` finds everything by
itself, `mdadm.conf` included. Member disks new or wiped: the definition still
tells you *what* to rebuild, but an assembly has nothing to identify, so the array
has to be created with the same level, member count and chunk size.

Recreating allocates a new array UUID, so an `/etc/fstab` line naming the array by
UUID needs the new one (`blkid`); a line naming `/dev/md0` needs nothing. The
files themselves do not care which member is which — the RAID level does.

## 1. Without backupsystemNG — plain rsync

Run as root, from a directory holding this snapshot. This is the path to use on
a rescue system, where the tool is not installed.

### The system tree

    rsync -aHAX --numeric-ids -n ./system/ /mnt/restore-system/   # -n first: it prints what it would do
    rsync -aHAX --numeric-ids    ./system/ /mnt/restore-system/

`-H` keeps hard links (the sharing with the other snapshots of this family),
`-A` and `-X` carry POSIX ACLs and extended attributes — without them, file
capabilities and SELinux labels of the source are lost, and a few binaries stop
working on a hardened system. `--numeric-ids` matters when the target's user
database differs from the source's.

Never point it at the `/` of a system you are running: mount the target
somewhere else and write there.

### The data tree

`data/` holds one directory per data path, relative to `DATA_ROOT`
(`@@DATA_ROOT@@`, recorded in `meta/root.conf` and `run-config.env`). Restore it
onto the same root, or into that root under a system you have already restored:

    rsync -aHAX --numeric-ids ./data/ @@DATA_ROOT@@/
    rsync -aHAX --numeric-ids ./data/ /mnt/restore-system@@DATA_ROOT@@/

Do the system **first**, then the data — never the other way round: restoring
data into a machine that does not start leaves you guessing which of the two is
broken. Between the two, the tree has to be *made* bootable: writing the files
is not enough, and booting before the checks in *Before you boot* below is how a
recovery turns into a second incident.

## 2. With backupsystemNG installed

Same order, and the tool handles the layout, the fstab and the directory
creation. Each command reads ONE tree, and both trees of a run share this
identifier — so `--part` is not optional here.

    # the system, into a directory of its own
    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part system --to /mnt/restore-system --mkdir

    # make it bootable and prove it starts (Before you boot below),
    # ONLY THEN put the data back inside that root:
    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part data   --to /mnt/restore-system

That second command does **not** write the data flat into `/mnt/restore-system`.
The target is recognised as a restored system root (it has `etc/` and `usr/`),
so the data is laid back at its absolute path there:

    /mnt/restore-system@@DATA_ROOT@@/…

On a target that is not a system root, `--to` stays literal and the trees land
at the top of the directory you named. To keep the data apart — an image to
copy elsewhere, or a single account to hand back — omit `--to` and it goes to
`RESTORE_DIR_DATA` (`/mnt/restore-data` by default):

    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part data

A single file or directory, from either tree — the path is relative to that
tree's root (`/` for system, `@@DATA_ROOT@@` for data) and the tree is
recreated under `--to`:

    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part system --only etc/ssh/sshd_config --to /mnt/restore-system
    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part data   --only mbanjieu/Documents --to /mnt/restore-data

`--layout=smart` refuses rather than flatten when a partition of the original
fstab is missing, `--layout-map=/boot=/dev/sdb1` imposes one, `--chroot` enters
the result. A restore into `/` itself is possible and destructive: use
`--dry-run` first.

**The tool does not make the tree bootable.** It rewrites the destination's
`fstab` when a partition was recreated (the original is kept as
`fstab.avant-restauration`), and it warns you about the rest — but `root=` in
the bootloader, the initramfs and `lvm.conf` are not its business. Do *Before
you boot* below before the first start.

## Before you boot — both ways

This is the part that turns a tree into a machine, and neither route does it for
you. Inside the restored root (`sudo backupsystem chroot --to R`, or `chroot R`
after bind-mounting `/proc /sys /dev`):

1. **`/etc/fstab`** — every entry must name a partition that exists *on this
   machine*, by the right key. Compare each `UUID=`/`LABEL=` with `blkid`; drop
   the lines you did not restore; check that each mountpoint is a directory that
   exists and is empty before mounting on it. A UUID that changed is the
   classic failure: the tree boots to an emergency shell. (`/boot` and
   `/boot/efi` on their own partitions, and `/home`, `/var` folded or not, are
   exactly what a file-level backup flattens — this is where you undo that.)
2. **The bootloader** — GRUB's core image or systemd-boot's binary lives in the
   EFI partition, which is *not* in the file backup, and its NVRAM entry belongs
   to the firmware. Reinstall it (`grub-install`/`bootctl install`), regenerate
   its configuration (`grub-mkconfig -o /boot/grub/grub.cfg`), and make sure the
   kernel line's `root=` names the new root — not the old disk.
3. **The initramfs** — if the root moved to another medium (a partition → LVM,
   a new LUKS container, a different RAID set), the initramfs must be rebuilt
   (`mkinitcpio -P`, `dracut -f`) because it embeds the modules and the hook
   order that open that medium.
4. **Encryption** — the LUKS *header* is not in the backup (this is a file-level
   tool, not a block-level one). A recreated container has a new UUID: report it
   in `etc/crypttab` and in `root=`, then rebuild the initramfs.
5. **SELinux** — on a labelled system, relabel the tree (`restorecon -R /`) once
   it is in place; the tool only does it when `SELINUX_RELABEL` was set at
   backup time.
6. **Then** boot. Keep the old `fstab` and the old loader entries until the new
   machine has started twice.

If all of this sounds like too much for the emergency you are in, the honest
fallback is to boot a live system, restore nothing but the data
(`/mnt/restore-data`), and reinstall the system from its package list
(`meta/packages/`) — the same snapshot carries it.

## Checklist

Tick these before you call it done — each one has already broken a restore
somewhere.

    [ ] volumes recreated and active (LVM/LUKS/RAID) — section 0
    [ ] system tree written, then data, in that order
    [ ] fstab: every UUID/LABEL exists here (blkid), no line for a partition you skipped
    [ ] bootloader reinstalled, its config regenerated, root= names the new root
    [ ] initramfs rebuilt if the root moved
    [ ] crypttab updated if a container was recreated
    [ ] ownership and permissions: `ls -l /etc/shadow`, `getcap -r /usr/bin 2>/dev/null`
    [ ] the machine booted twice before the old fstab and loader entries were removed
<!-- /system-only -->

<!-- user-only -->
## Start here

There is no machine to rebuild: this snapshot holds the `data` tree of an
account repository, and nothing else. No storage layout, no bootloader, no
package list of a machine, and no ownership to hand back — the files belong to
the account that wrote them. Two questions decide the rest.

1. **Whole tree, or one path?** Whole tree → section 2 (`--part data`) or
   section 1 (`./data/`). One document, one directory → section 2 with
   `--only`, which keeps the path under `DATA_ROOT`.
2. **Where does it go?** A directory the account can write, *outside* the
   repository — restoring into it would overwrite the snapshots being read.

## What is in this directory

    data/                the files themselves — an ordinary tree, no format of ours
    meta/root.conf       the DATA_ROOT this run used, as configured
    meta/summary.env     counts, sizes, warnings raised during the run
    meta/cron/           the account's own crontab
    meta/packages/       per-account tool surveys (mise, npm, cargo…)
    logs/                the journal of the run, its exclusions and the rsync log
    manifest.env|json    status, parts, size, file count, checksums
    run-config.env       the settings that produced this snapshot
    checksums.sha256     only when the run computed checksums
    RESTORE.md           this file

`data/` holds one directory per entry of `DATA_PATHS`, relative to `DATA_ROOT`
(`@@DATA_ROOT@@`, recorded in `meta/root.conf` and `run-config.env`). Nothing is
compressed, nothing is in an archive: `cat`, `rsync` and `diff` work directly,
and the snapshots of one family share their unchanged files through hard links
(`--link-dest`), so copying a file out of any one of them is enough.

## 1. Without the tool — plain rsync

    rsync -aHAX --no-owner --no-group -n ./data/ DIR/   # -n first: it prints what it would do
    rsync -aHAX --no-owner --no-group    ./data/ DIR/

`--no-owner --no-group` are not optional here: the account cannot give a file to
someone else, and asking rsync to try fails the whole copy. `-H` keeps hard
links, `-A` and `-X` carry ACLs and extended attributes, which the account can
reapply on files it owns.

## 2. With the tool

    backupsystem --user restore --part data --to DIR
    backupsystem --user restore --part data --only Documents/contract.pdf --to DIR

The tool checks the target (writable by the account, outside the repository),
recreates the paths under `DATA_ROOT`, and prints what it wrote. Three refusals
are deliberate: `--part system`, `--part all` and `--in-place` — there is no
machine to restore, and overwriting the recorded tree is not a restore.

## Checklist

    [ ] the target is writable by the account, and is NOT the repository
    [ ] `rsync -n` (or `--dry-run`) read it before it wrote
    [ ] a file you know compares: `diff -r --brief ./data/<path> DIR/<path>`
    [ ] the old copy stays until the restored one opens twice
<!-- /user-only -->

## What neither way does

- **No filesystem is created, formatted or resized** — the partitions and their
  filesystems are yours.
- **Nothing is verified for you** in the plain-rsync route. If
  `CHECKSUMS=@@CHECKSUMS@@` in the manifest says `full` or `random`,
  `sha256sum -c checksums.sha256` (inside the tree) tells you what survived.
<!-- system-only -->
- **Nothing is made bootable** — see *Before you boot* above: fstab, UUIDs, the
  bootloader and the initramfs are decisions about *this* machine.
- **No LUKS header, no key, no RAID superblock** — those live below the files
  and were never copied. What the snapshot does carry is their *description*:
  `meta/lvm/`, `meta/raid/`, and the crypttab that names the containers.
<!-- /system-only -->
<!-- user-only -->
- **Ownership is not transferred** — the restored files belong to the account
  that runs the restore. A `--user` run cannot hand them to root, and it says so
  instead of hiding it.
- **No machine is described here** — no fstab, no bootloader, no package list:
  an account repository saves the home, not the system that hosts it.
<!-- /user-only -->

A snapshot of another schema generation (see `manifest.env`) is refused by
`restore`, `verify` and `archive` — deliberately: an older tree is read by the
tools that wrote it, not by guesswork.

## Verify before you trust it

<!-- system-only -->
    sudo backupsystem verify --snapshot @@SNAPSHOT@@    # with the tool
    diff -r --brief ./system/etc /mnt/restore-system/etc   # by hand, on the parts you care about
<!-- /system-only -->
<!-- user-only -->
    backupsystem --user verify --snapshot @@SNAPSHOT@@   # with the tool
    diff -r --brief ./data/ DIR/                        # by hand, on the part you restored
<!-- /user-only -->

## This snapshot

    snapshot     @@SNAPSHOT@@
    host         @@HOST@@
    parts        @@PARTS@@
    status       @@STATUS@@
    size         @@SIZE@@
    files        @@FILES@@
    checksums    @@CHECKSUMS@@
    recorded     @@RECORDED@@

The settings that produced it — excluded paths, rsync arguments, retention,
minimum free space — are in `run-config.env`, next to this file.
<!-- system-only -->
The live configuration of the machine that took it is not in a snapshot of the
data tree; it is in the system tree, at `system/etc/backupsystemNG/`.
<!-- /system-only -->
<!-- user-only -->
The live configuration of the account — `~/.config/backupsystemNG/` — is
recorded in `run-config.env` when it sits inside a saved path; it is not
otherwise in the snapshot.
<!-- /user-only -->
