# Design v3 — two families, schema 3

Status: **implemented** (2026-11-22/23). Local gate 62 cases; VM campaigns green
and complete on Debian 13, Fedora 45 and Rocky 10 (86 assertions each, mount,
ssh and ssh-with-sudo transports). Not yet done: a real restore that boots — that
one needs hardware, not emulation.

## 1. The model

A snapshot is **one family at one instant**, not "a run".

- `system` — `/` minus the data trees, plus its metadata. Bootable machine.
- `data` — the data trees only (default `/home`), plus its own metadata.

Why the split: the two families have different sizes, rhythms and stakes. The
system is tens of gigabytes and rarely worth a daily copy; data is hundreds of
megabytes and worth copying often. One retention policy cannot serve both, and
two policies require the snapshot itself to belong to a family.

A run without `--only` writes **both** families: two snapshots, same instant.

`meta` is no longer a part. It is mandatory, and attached to the family it
describes: the system metadata describes the machine, the data metadata
describes the user trees. A data snapshot with an empty metadata is legitimate
(nothing to record); a missing metadata is a defect.

## 2. Repository layout (schema 3)

```
<destination>/<host>/
├── .backupsystem/            identity.json, lock, logs/
├── snapshots/
│   ├── system/
│   │   ├── <id>/
│   │   │   ├── system/       the file tree (rsync target)
│   │   │   ├── meta/         fstab, mounts, storage, btrfs/, packages, capabilities, selinux, crypttab, cron
│   │   │   ├── logs/
│   │   │   └── manifest.env, manifest.json
│   │   └── latest -> <id>
│   └── data/
│       ├── <id>/
│       │   ├── data/<path>/  one subtree per entry of DATA_PATHS
│       │   ├── meta/         summary.env + per-user inventory (timers, flatpak --user, npm/cargo/pip, mise…)
│       │   ├── logs/
│       │   └── manifest.env, manifest.json
│       └── latest -> <id>
```

`SCHEMA=3` is written in every manifest and **read** on every snapshot open: a
snapshot of another schema is refused, naming both numbers and the remedy. This
check does not exist today (only the destination identity is checked).

## 3. Parts and profiles

`--only system` / `--only data`; omit `--only` for both. `--only all` is a usage
error naming its replacement (omit the flag).

- The system part **systematically excludes `/home` plus every entry of
  `DATA_PATHS`**. The exclusion set is therefore the union of the two, and no
  tree is ever copied twice: `/home` is never in `system`, and a data path
  outside `/home` is not either.
- **Uncovered trees warning**: before writing, compare what exists with what the
  data family covers. Anything excluded from `system` and covered by no
  `DATA_PATHS` entry is named, one line per run, never fatal:
  `[WARN] /home/user2, /home/shared: backed up by neither the system part (which
  excludes /home and DATA_PATHS) nor the data part (which covers /home/user1)`.
  With `--only system`, the warning is stronger, because `DATA_PATHS` entries are
  excluded too: `/home and /srv/profiles are not saved at all by this run`.
  Silenced by `WARN_UNCOVERED_HOME=false`.
- `DATA_PATHS="/"` is refused; an entry equal to `/home` is redundant but
  harmless.
- `meta` per family, with a collection summary:
  `meta/summary.env` carrying counters (`USER_TIMERS=0`, `FLATPAK_USER=0`, …) and
  `COLLECTED=ok|partial|failed`. A zero is information; a missing file is a
  defect.
- **Load-time vs disk-time validation.** The configuration file is checked for
  what it *says*: `DATA_ROOT` absolute and not `/`, `DATA_PATHS` entries
  relative, no `..`, no nesting, not empty. What it *points at* — the root and
  the entries existing, an entry resolving outside the root through a symlink —
  is checked when the data family is written or read. Otherwise an unplugged
  volume would make `list`, `verify` and `prune` fail, i.e. deny access to the
  backups because a *source* is missing.
- `DATA_PATHS=""` is refused: an empty list is not "no data", it is a
  configuration left unfinished. `.` means the whole root; `BACKUP_DATA=false`
  means no data family. The message names both.
- Data metadata is read **from the filesystem**, never through a live session:
  `~/.config/systemd/user/*.timer`, `~/.local/share/flatpak/app/*`, version files
  of mise/nvm/rbenv. No `systemctl --user`, which needs an open session and a
  bus that a 4 a.m. backup does not have.

## 4. Configuration keys

Removed: `FULL_SOURCE` (locked to `/`), `BACKUP_METADATA` (meta is mandatory),
`KEEP_LAST`/`KEEP_DAILY`/`KEEP_WEEKLY`/`KEEP_MONTHLY` (per-family now).

Renamed:

| old | new | default |
|---|---|---|
| `SOURCES` | `DATA_PATHS` | `"."` (relative to `DATA_ROOT`) |
| `EXCLUDE_FULL` | `EXCLUDE_SYSTEM` | `/etc/backupsystemNG/exclude-system.txt` |
| `EXCLUDE_SPECIFIC` | `EXCLUDE_DATA` | `/etc/backupsystemNG/exclude-data.txt` |
| `RSYNC_ARGS_FULL` | `RSYNC_ARGS_SYSTEM` | `"-HXS"` |
| `RSYNC_ARGS_SPECIFIC` | `RSYNC_ARGS_DATA` | `"-H"` |
| `BACKUP_FULL` | `BACKUP_SYSTEM` | `"true"` |
| `RESTORE_DIR_ROOT` | `RESTORE_DIR_SYSTEM` | `/mnt/restore-system` |
| `RESTORE_DIR_SPECIFIC` | `RESTORE_DIR_DATA` | `/mnt/restore-data` |

New:

| key | default | meaning |
|---|---|---|
| `BACKUP_DATA` | `"true"` | symmetry with `BACKUP_SYSTEM` |
| `KEEP_SYSTEM_LAST` | `"2"` | system is big and rare |
| `KEEP_SYSTEM_DAILY` | `"0"` | no daily system copy |
| `KEEP_SYSTEM_WEEKLY` | `"4"` | |
| `KEEP_SYSTEM_MONTHLY` | `"6"` | |
| `KEEP_DATA_LAST` | `"3"` | |
| `KEEP_DATA_DAILY` | `"7"` | |
| `KEEP_DATA_WEEKLY` | `"4"` | |
| `KEEP_DATA_MONTHLY` | `"6"` | |
| `HOST_LABEL` | short hostname (`hostname -s`) | repository directory name under `<destination>/` |
| `WARN_UNCOVERED_HOME` | `"true"` | name accounts saved by nobody |
| `SCHEDULE_SYSTEM_CALENDAR` | `"Sun *-*-* 03:00:00"` | weekly |
| `SCHEDULE_DATA_CALENDAR` | `"*-*-* 02:00:00"` | daily, one hour before |
| `PRUNE_SYSTEM_CALENDAR` | `"Mon *-*-* 04:00:00"` | |
| `PRUNE_DATA_CALENDAR` | `"*-*-* 04:30:00"` | |

Unchanged: `DESTINATION`, `DEST_TRANSPORT`, `SSH_HOST`, `SSH_RSYNC_PATH`,
`SSH_PATH`, `SSH_OPTS`, `MIN_FREE`, `EXCLUDE_BUILD_DIRS`, `EXCLUDE_SIZES`,
`EXCLUDE_DU_TIMEOUT`, `CHECKSUMS`, `CHECKSUM_SAMPLE`, `ATTR_FAILURES_FATAL`,
`CAP_ROOTS`, `NICENESS`, `IONICE_ARGS`, `ARCHIVE_DIR`, `RCLONE_REMOTE`,
`SELINUX_RELABEL`, `EMAIL`, `MAIL_COMMAND`, `UMASK`, `UI_TAG_STYLE`, `LOG_GROUP`.

### Host label

Default: the short hostname (`hostname -s`). It names the repository directory
`<destination>/<HOST_LABEL>/` and nothing else.

It must be configurable, because one machine can need **two configurations** —
for instance `DATA_ROOT=/home` and `DATA_ROOT=/srv` — and without a distinct
label both would write into the same repository. Validation: a single path
component (`[A-Za-z0-9._-]{1,64}`, no `/`, no space, not `.` or `..`).

`identity.json` belongs to the **destination**, not to the repository: two labels
share it, so it records the label of the first `init` and a run under another
label is *warned*, never refused — refusing would make the second configuration
impossible, which is the very case the key exists for.

The label is part of the destination identity recorded at `init`
(`identity.json`), together with `DATA_ROOT`. Changing either after init is
refused by `config set` — a repository is bound to one (label, data root) pair.
Renaming deliberately means `mv <dest>/<old> <dest>/<new>` and `init --reinit`,
or a new repository.

The lock keeps using the **real hostname** for liveness ("holder on THIS machine,
pid gone"), never the label: mixing the two would let a live lock from another
machine look dead, and open the door to two writers.

Second configuration recipe (no new mechanism): `HOST_LABEL="<host>-srv"`,
`DATA_ROOT="/srv"`, `DATA_PATHS="."`, and `BACKUP_SYSTEM=false` so the system is
not copied twice on the same disk.

## 5. Behaviour changes

- `latest` exists per tree: `restore --part data --snapshot latest` takes the
  last data snapshot, whatever system snapshots happened since.
- Retention is per family: `prune` works inside one tree and never sees the
  other. It keeps the lock (`--only`-less prune means two prunes, one per tree).
- `list` gains a family column, or is filtered by `--family system|data`.
- `verify` is per snapshot; `--health` accepts a 200-byte `meta/` (empty is a
  fact).
- `restore` of `data` into an already restored system is legitimate: the
  non-empty-target refusal gets an explicit exception when the target contains a
  restored system and the restore is a data part.
- `--only all` refused; a snapshot with `SCHEMA != 3` refused on open.
- Scheduling produces two pairs of units (backup + prune) per family.

## 6. Commit plan (gate green after each)

1. **Schema plumbing** — `SCHEMA=3` written, read on open, refusal naming both
   numbers. No visible change otherwise. Tests: open a 2-schema snapshot → 4.
2. **Two trees** — repository layout, `meta` per family, `summary.env`, empty
   meta allowed. Tests: layout on disk, empty data meta valid, missing meta
   flagged.
3. **Rename** — parts and keys, `--only system|data`, `--only all` refused,
   `DATA_PATHS`, per-family restore dirs. Tests: every renamed key reachable,
   old names rejected with a migration hint.
4. **/home + DATA_PATHS exclusion, and warnings** — the system part excludes
   the union of `/home` and `DATA_PATHS`; uncovered-tree warning;
   `--only system` stronger warning. Tests: `DATA_PATHS=/home/user1` → warns
   about `/home/user2`; `DATA_PATHS=/srv/profiles` → `/srv/profiles` is in no
   system tree; `--only system` → warns that both are unsaved.
5. **Retention and latest per family** — per-family keys, `latest` per tree.
   Tests: 3 data + 2 system snapshots, prune each tree, latest lands right.
6. **Scheduling** — two timers per family, calendars from config.
   Tests: unit contents, no cross-family `--only`.
7. **Restore** — non-empty target exception for data-into-system, schema refusal
   surfaced in the restore path, docs.

Each step keeps the suite green; the VM campaigns (Debian, Fedora, Rocky) rerun
on the guest harness updated to the new vocabulary at step 3 and step 7.

## 7. Tests to write (beyond the ones above)

- data snapshot with a bare account: zeros in `summary.env`, snapshot valid.
- `COLLECTED=partial` when a user tree is unreadable.
- uncovered-account warning lines, one per account, once per run.
- `--only system` on a machine where `/home` is a separate mount.
- `latest` per family with interleaved runs.
- retention: system tree untouched by a data prune and vice versa.
- `restore --part data` into a restored system (exception), and into an unrelated
  non-empty directory (still refused).
- schema refusal on `list`, `verify`, `restore`, `prune`.
- `--only all` usage error naming the replacement.

## 8. Out of scope for v3

- Automatic subvolume creation on a fresh disk (the "restore to disk" project).
- Any compatibility layer for schema-2 snapshots: they are refused, and the
  owner deletes them.
- Named data sets (`--set browsers`): the default list lives in
  `exclude-data.txt` and `DATA_PATHS`.
- Two data roots in one snapshot: one configuration per root, distinguished by
  `HOST_LABEL`, with `BACKUP_SYSTEM=false` on the secondary one.

## 9. Step 3 inventory (rename), measured

Counts taken from the tree at `a48e518` (before step 2 landed); they only serve
to size the work and to catch a forgotten corner.

| token | lib/ | share/ | tests/ |
|---|---|---|---|
| `full` | 147 | 22 | 245 |
| `specific` | 109 | 15 | 132 |
| `--only` | 13 | 6 | 128 |
| `SOURCES` / `SOURCE` | 42 | 12 | 86 |
| `EXCLUDE_FULL` | 22 | 2 | 2 |
| `EXCLUDE_SPECIFIC` | 18 | 2 | 1 |
| `KEEP_LAST` | 11 | 3 | 3 |

Order of the rename, so the gate can stay green between commits:

1. **Configuration** — `SOURCES`→`DATA_PATHS`, `EXCLUDE_FULL`→`EXCLUDE_SYSTEM`,
   `EXCLUDE_SPECIFIC`→`EXCLUDE_DATA`, `RSYNC_ARGS_*`, `BACKUP_FULL`→`BACKUP_SYSTEM`,
   `RESTORE_DIR_*`, `KEEP_*`→`KEEP_SYSTEM_*`/`KEEP_DATA_*`. Old names in a config
   file are refused with a message naming the replacement (deprecated-key
   mechanism already exists and prints `deprecated key ignored` today).
2. **Parts** — `full`→`system`, `specific`→`data` in code paths, manifests,
   directory names, messages. `--only all` becomes a usage error naming the
   replacement.
3. **Documentation** — template, man page, both READMEs, `--help`, bash and zsh
   completions.
4. **Tests** — mass rename of fixtures and assertions, one commit, gate green.

Two traps learned the hard way:

- A message test that greps for a part name must be updated in the same commit as
  the code, or the suite goes red for a reason unrelated to the change.
- `--part` is also the read-side selector between the two trees (step 2): renaming
  its values means the tree lookup changes too, not just the label.
