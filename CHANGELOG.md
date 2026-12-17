# Changelog

English | [Français](CHANGELOG-fr.md)

## 2.7.1 — 2026-12-17

- **`list` says which repository it read.** The snapshot table now opens with
  two `[INFO]` rows: the transport and its target (the mount point locally, the
  ssh host), then the destination path. Two repositories — or two transports —
  no longer produce the same table without saying it.
- **`push` in the interface offers encrypted archives.** The upload menu listed
  only `.tar.zst` files, so an archive encrypted with age (`.tar.zst.age`) — the
  one the command line prefers — never appeared in it. The menu now reads the
  same list as Show and Test: clear and encrypted, newest first.

## 2.7.0 — 2026-12-15

- **Archive menu in the interface: show, create, test.** The Archive entry now
  opens a menu with three actions instead of going straight to creation:
  *Show the archives* prints the archives of the output directory, *Create an
  archive* is the previous flow, and *Test an archive* decompresses the chosen
  one into `~/.cache/testbsng` to prove it restores (asking for the age private
  key when the archive is encrypted).
- **`list archives` and `archive --test FILE [--key FILE]`.** The CLI gained the
  two commands behind those screens: `list archives` shows the archive files of
  the output directory (size, date, encrypted or not, `--json` included), and
  `archive --test FILE` decompresses one into `~/.cache/testbsng` — emptied
  first — with `--key FILE` naming the age private key for a `.age` archive.

## 2.6.0 — 2026-12-15

- **Archive and push conclusions say where they went.** A `--quiet` run of
  `archive` or `push` now ends with the same context as `backup` and `prune`:
  the transport, the destination and the configuration file it read. Two runs
  against different repositories — or from different configuration files — no
  longer leave the same line in `journalctl`.
- **A successful run's desktop notification stays thirty seconds.** The "Open
  the interface" action carries the configuration file the run read and is
  only usable while the notification is shown; the success notification now
  stays up thirty seconds instead of eight. Failures still stay until
  dismissed.

## 2.5.1 — 2026-12-14

- **Run conclusions in the journal say where they went.** A `--quiet` run
  leaves a single line in `journalctl`; it now also names the transport, the
  destination and the configuration file it read. Two runs against different
  repositories — or from different configuration files — no longer produce the
  same line. Over `ssh`, the destination is written `host:path` so the server is
  not guessed from the path alone.
- **Creating a configuration file asks transport and checks the destination.**
  "New file…" in the interface now asks for the transport (`local`,
  `mountpoint`, `ssh`, as a list), then for the destination — for `ssh`, as
  `user@host:/path`. It tests it before any file is created: the directory must
  exist, a `mountpoint` must sit on a mounted volume, and over `ssh` the server
  must answer and see the directory. On failure the reason is displayed and no
  file is created; on success the chosen values are written into the seeded
  template before the editor opens. `config edit` accepts `--transport`,
  `--destination`, `--ssh-host` and `--ssh-path` for a new file only (refused on
  an existing one).
- **A notification click opens the interface.** Clicking the desktop
  notification of any run — successful or failed, local or `ssh`, backup, prune
  or archive — opens the interactive interface in a terminal, launched with the
  exact configuration file the run read, and with `--user` when the run was in
  account mode. The old click targets (log on failure, local snapshot) are
  gone: the interface shows the repository, including a remote one over `ssh`.
  The action still needs `notify-send`, `systemd-run` and a terminal emulator.

## 2.5.0 — 2026-12-12

- **A configuration file can be created from the interface.** The configuration
  screen only read: "Edit" targets the file in service, and "Load" refuses a
  path that does not exist. "New file…" asks for a name (a `.conf` suffix is
  added, so the file shows up in "Load"), seeds it from the shipped template,
  opens the editor and offers to load it for the session — no by default. A name
  that already exists is refused rather than silently turning into "Edit". In
  `--user` the seeded file is now the account's template: the machine's one
  carries `DATA_ROOT="/home"`, a `LOG_GROUP` and the system family, so it passed
  `config check` and only failed at the first `backup`.
- **A repository can be initialised from the interface.** The TUI had no `init`
  entry, and with no configuration file it stopped before the menu
  (`configuration file not found`) — the desktop launcher opened a terminal,
  printed that error and closed on a first run. A new "Initialize a repository"
  screen asks for the destination only: the transport is deduced from the path
  with the preflight's own rule (a mounted volume that is not the system disk ⇒
  `mountpoint`, otherwise `local`), and `init` then writes the configuration and
  the repository identity the interface was still missing. When the file is
  absent at startup the screen is offered before the menu; when it is present
  but invalid, the old refusal before taking over stands.
- **`config edit` accepts an editor command that carries arguments.** Omarchy
  ships `EDITOR="omarchy-launch-editor --inline"`; the whole value was looked up
  as one command name, so the command answered `editor not found:
  omarchy-launch-editor --inline` while that editor was installed. The program
  is now the first word of `$EDITOR` and the rest is handed to it, and a real
  refusal names only the command that is actually missing.
- **A failed run can be opened from its notification.** The desktop
  announcement now names the configuration file the run read — there are often
  several in the configuration directory — and the run log, and carries an
  action that opens that log in a terminal, at the end of the file where the
  verdict is (or with the desktop's default viewer when no emulator is found).
  A failed run also stays on screen until it is dismissed. The action is only
  offered when the log is on this machine and readable by the session's
  account: a log left on a server, or closed to that account, is named but not
  clickable, and `busctl`/`gdbus` cannot wait for an action — they announce
  without one. The click is waited for outside the run (`systemd-run --user`),
  because a systemd timer stops its whole cgroup.

## 2.3.8 — 2026-12-04

- **One view per machine, strictly checked.** A repository reached over `ssh`
  (the server answers `/dev/sdb1` and its UUID) and over NFS (the client answers
  `server:/export`, no UUID) is one repository seen from two places. The
  fingerprint is no longer stored once for the repository: the repository
  identity keeps what belongs to it (schema, uuid, creator), and each machine
  records its own view in `.backupsystem/views/<host>.json`.

  First visit from a machine: its view is recorded, and a warning names it. From
  then on the check is strict — a view that changes is a refusal, whatever the
  transport. This replaces the 2.3.7 transport tolerance, which let an export
  substituted at the same path go through.

  Migration is automatic: a repository created before the views keeps its
  fingerprint in `identity.json`, and the machine that created it copies it into
  its view on first contact — `identity.json` is never rewritten, so a 2.3.x
  binary can still read the destination.

## 2.4.0 — 2026-12-05

- **Sockets: copied as inert nodes, never archived, and counted once.** `rsync -a`
  includes `--specials`, so a socket is recreated inside the snapshot — an inert
  file nothing listens on, which can make a service fail to bind if it is restored
  over a live machine and the service does not unlink first. `tar` cannot store a
  socket: it skips it and used to write one line per socket into the journal. The
  run now ends with a single row — `sockets skipped (data) · 3 sockets · tar
  cannot archive them` — and the journal keeps its lines. No exclusion pattern can
  drop them (rsync filters names, never types); the README says so.

- **The archive screen no longer offers a server path.** In transport ssh the
  output field was pre-filled with `DESTINATION` — the repository path **as the
  server sees it**, which does not exist here — and even a local destination got
  the repository root, where a tarball has no business (the next snapshot would
  copy it back). The field proposes `ARCHIVE_DIR` and nothing else; when the
  transport is ssh the question says the directory is LOCAL and names the host;
  an empty answer is refused with the key to set. `archive help` and the manuals
  now say it too: the tarball is local, the snapshot is fetched over ssh first.
  And an output directory this account cannot write is refused **before** the
  first gesture, naming the directory, its owner and the account — measured on a
  root-owned `/mnt/archives`, where the run announced « creating archive », could
  not even open its log, and then failed on « cannot fetch snapshot », blaming
  the fetch for a permission problem.

- **`delete data REF` deletes that snapshot's part, not the whole tree.** The
  reference was ignored: `delete data 2026-…` answered « deleting part (data
  tree) data · from 2 snapshots » — the target's BULK meaning — and offered to
  empty that tree of every snapshot. With a reference (positional or
  `--snapshot`), `system` and `data` now mean that part of that snapshot, exactly
  `delete backups REF --part TREE`; without one they keep the bulk meaning. A
  positional reference on a target that takes none (`logs`, `restore`, `config`,
  `store`) is refused rather than silently dropped — the lesson `delete backups
  latest` had already taught. Both targets are in `delete help` and the manuals
  now, and `--dry-run` no longer ends on « part deleted » / « restore directories
  emptied » when it deleted nothing.

- **`delete` reports in two columns.** `INFO deleting snapshot … from the data
  tree` cut across the aligned block it sat in: every line of `delete` — and of
  `delete logs`, `restore`, `store`, `config` — now goes through the grid (short
  subject, then the fact), and `check.sh` freezes the remaining single-column
  debt file by file, in both directions, so it can only shrink.

- **The TUI can delete a snapshot.** The snapshot screen only listed: pruning was
  the sole way to free space, and pruning does not say « that one ». It now offers
  the repository's snapshots — newest first, one entry per snapshot even when both
  trees hold it — and deletes the chosen one after a single confirmation (the TUI
  asks, the CLI gets `--yes`, as for every destructive gesture there). Bulk
  deletion stays in the CLI, where the repository name has to be typed back.

- **Timers can be removed one by one.** `schedule remove` was all-or-nothing:
  every timer of the configuration went, and the only way to drop one was to
  empty its calendar and reinstall — which says nothing about the archive unit or
  the release check. `--timer NAME` (repeatable, short form `backup-data` or a
  unit name, with or without `.timer`) removes exactly those, `--dry-run` lists
  what would go, and a name this configuration does not own is refused with exit
  code 2 instead of guessed at. The TUI's scheduling screen lists the timers
  actually installed and lets you pick which ones go (`x` toggles, enter
  confirms); the whole-schedule removal stays one entry below.

- **The data tree records what the account's timers are.** `meta/` of the data
  part carried the accounts' crontabs and tool versions, never their systemd
  timers — so a `--user` snapshot, which is a home and gets restored on its own,
  could not say what wakes up at 02:05, although the units themselves are in the
  tree. The account's bus is now recorded there too
  (`meta/systemd/timers-user-<account>.list`, and `.units` with their contents),
  when that bus answers: only a live session has one, and the summary does not
  pretend to have seen what it could not ask.
- **The account's timers say so in their name.** Under `--user` the units ended
  up with the bare names (`backupsystem-backup-data.timer`) — the same as the
  machine's, in another manager, so neither `systemctl`, a journal nor a `ps`
  said which one you were looking at. They now end with `-user`, and `schedule
  install` / `schedule remove` clear the pre-rename names: an account planned by
  an earlier version would otherwise keep two timers for the same family, hence
  two backups, two locks and twice the space.
- **A `--user` snapshot carries the `USERDATA` tag.** Every snapshot of the mode
  gets it appended to its identifier (after any `--tag` you pass), so "this one
  comes from an account's repository" reads straight from `list`, from an archive
  or from the server side.
- **The stored rsync log keeps its lines, not its progress frames.** With
  `--info=progress2` the journal collected one carriage-return frame per update:
  1 032 919 frames, 79,7 MiB of text for 37 useful lines, 9,99 MiB once gzipped —
  per snapshot. Only the last frame of each line is stored (1 084 bytes for that
  same run); the live display still receives every frame.
- **The TUI header says its mode.** Two identical interfaces for two different
  repositories — the account's and the machine's — is how the wrong snapshot gets
  restored. The title carries `· --user` and the frame turns blue (39); the
  machine's mode keeps its pink (212). The menu's cursor takes the same colour
  (`_tui_accent`, one source for both): a pink menu under a blue frame would
  give the mode away twice, wrongly.
- **A `--user` snapshot carries its own manual.** The `RESTORE.md` written into
  every snapshot described restoring a whole machine — LVM/LUKS/RAID, fstab,
  bootloader — and merely warned that those sections did not apply to an account
  repository. The document is now rendered for its mode: a `--user` snapshot gets
  a complete manual of its own (data tree, `backupsystem --user restore`, target
  rules, checklist), and the machine sections are simply not written there.
- **The TUI runs in `--user`.** It demanded root and relaunched itself through
  `pkexec` — although every command it opens is available to the account. It is
  now a plain launcher in that mode: each command it runs carries `--user` and
  the account configuration, the backup and restore screens offer the data
  family alone, the scheduling screen asks for the account's data calendars
  only, and `push` (which leaves the home) is not listed.
- **The repository skeleton no longer needs to own its root.** In `--user` mode
  the skeleton was created by one rsync aimed at the repository root itself. When
  that root belongs to the server's administrator, rsync's attempt to set its
  permissions, owner or dates is refused (code 23) and the run stopped on
  `cannot create the repository skeleton` — while the directories had just been
  created. The skeleton is now written one first-level directory at a time,
  `--user` no longer asks for owner, group or dates, and rsync's own message is
  printed instead of a bare exit code.
- **`init` keeps the grid.** The « no local view of the destination in ssh »
  sentence cut across the two-column report it sat in; it is now a `local view
  (ssh)` row — `none: the repository lives on the server` — like every other
  fact of the initialisation.
- **A lock failure now says why.** `bsng-lock` reports the reason the system
  gives when it cannot create — or remove — the lock (`File exists` from a dead
  symlink, a read-only mount, a refused removal) instead of a bare `cannot
  create the lock`. And the client carries the helper's own `[ERROR] …` line
  into its fatal message: under `--quiet` (the systemd units) that row is never
  displayed, and a run stopped at preflight has no log file yet — so
  `remote lock failed (code 1)` was the only trace left anywhere.
- **One repository, several transports: the identity is the proof.** A repository
  initialised over `ssh` records the *server's* disk (`/dev/sdb1`, with its UUID);
  the same repository reached over NFS shows the client an export
  (`server:/export`, no UUID). The two views can never match, and re-running
  `init --reinit` only moves the problem to the other machine. When the current
  view is a network filesystem and the device differs, the check now warns —
  naming both views — instead of refusing: the identity read on that path is
  already the proof it is the same repository. A local disk with another
  fingerprint is still refused.

- **A network export may be mounted anywhere.** The repository identity records
  the filesystem it lives on, and for a filesystem without UUID (NFS, CIFS) that
  meant the device *and* the mount point. On a shared export the mount point is a
  client's own business: `/mnt/nas` on the laptop and `/media/NAS` on the second
  machine are the same export, and the second machine was refused on « wrong mount
  point … expected /mnt/nas, found /media/NAS » — a repository that only the
  machine which initialised it could write to. The device (the export) still has
  to match, and for a local filesystem the mount point is still checked: a disk
  found mounted elsewhere means we are looking at something else. `doctor` follows
  the same rule and says which export it recognised. An automount (systemd
  `.automount`, autofs) is a door, not a filesystem: it is now woken once and
  re-read before anything is refused on « virtual filesystem (autofs) », and
  only an automount that stays autofs after an access is refused — named as
  such, because that means the export does not answer.

- **`schedule` falls back to cron where systemd is absent.** The timers need a
  systemd; Devuan, part of Gentoo, Alpine and containers do not have one, and the
  tool ran there while nothing ever triggered it. `schedule install` now writes a
  managed block into the crontab the machine actually uses — `/etc/crontabs/root`
  (busybox crond), `/etc/cron.d/backupsystemNG` (Debian, Devuan, Gentoo) or
  `/var/spool/cron/crontabs/root` — and `remove`, `show` and `status` follow.
  `--backend systemd|cron|auto` overrides the choice; `auto` prefers what is
  *installed* over what is merely available, so a machine that has both stays
  where the run already lives. The calendar is translated, not approximated:
  `*-*-* 02:00:00`, `Sun *-*-* 03:00:00`, `Mon..Fri *-*-* 04:30:00`, `Mon,Wed`,
  `*:0/20` and the `daily`/`weekly`/`hourly`/`monthly` shorthands are accepted;
  anything else is refused by name with the calendar quoted, because a cron entry
  that fires at the wrong hour does not say so. systemd's randomized delay
  becomes a fixed per-host offset (cron cannot draw at run time), so a fleet does
  not hit the destination in the same second. Measured on Alpine 3.23 (musl,
  busybox): install, backup at full checksums, verify and the cron block.

- **`doctor` no longer claims a second disk is the system one.** The identity
  written by `init` carries a `kind` field, and that field was the transport
  copied verbatim: `DEST_TRANSPORT=local` gave `kind=local`, which `doctor` read
  as « backup on the same filesystem as / ». A destination on its own disk, simply
  declared `local` (a declaration that says only "I do not require a mounted
  volume"), therefore got a false warning — while the `filesystem` row just above
  compared UUIDs and told the truth. The relationship is now measured against the
  real filesystems: same disk → the warning, with device and mount point named;
  own disk → an `ok` row naming it. `kind` is no longer read.
- **A personal account can back up its own home without root.** `--user` is an
  explicit, closed mode: it runs only as the account, reads its configuration
  from `${XDG_CONFIG_HOME:-~/.config}/backupsystemNG` instead of `/etc`, writes
  only the data family (`--only data` is implied, `--only system` is a usage
  error), requires `DATA_ROOT` to be the calling account's home with every
  `DATA_PATHS` entry resolving inside it, and requires the repository to carry
  the mark `mode=user`. Each condition is checked before the first write and
  refused by name. `init`, `config`, `backup`, `list`, `verify`, `archive`,
  `delete`, `prune`, `restore` and `doctor` work in the mode; `schedule`,
  `chroot`, `server-setup`, `push` and `tui` still need root, because they write
  system units or drive privileged operations. A repository created this way is
  the account's for good — root never writes it, `--user` never opens a machine
  repository, and there is no conversion in either direction. Identity files gain
  `mode` and `owner_uid`, read as `system` when absent, so existing repositories
  are untouched.
- **Restore in `--user` mode.** The data family only: `--part system` and
  `--part all` are refused (the system tree, its mounts and the SELinux relabel
  are root's business), `--in-place` is refused, and the target must be writable
  by the account and outside the repository — restoring into it would overwrite
  the snapshots being read. Restored files belong to the account: a `--user` run
  cannot hand a file to root, and the transfer drops owner and group instead of
  reporting a fidelity it does not have.
- **The ssh transport works in `--user` mode.** The remote rsync runs as the
  ssh account (`rsync`, never `sudo rsync`), and the three helpers —
  `bsng-verify`, `bsng-rmtree`, `bsng-lock` — are pushed into the account's
  `~/.local/bin` at every run, by absolute path, with a hash comparison so a
  client `make install` cannot leave a stale copy behind. The allowed root comes
  from the caller (`BSNG_VERIFY_ROOT`, `BSNG_RMTREE_ROOT`, `BSNG_LOCK_ROOT`)
  instead of `/etc/bsng-rmtree.root`, which does not exist for an account. No
  sudoers rule, no `server-setup`, no NFS export: the only server-side
  permission is the account's write access to SSH_PATH. `doctor` checks that
  access and the helper hashes instead of looking for sudo rules.
- **`schedule` in `--user` mode.** The account's units go to
  `${XDG_CONFIG_HOME:-~/.config}/systemd/user` and are driven with
  `systemctl --user`: data timers only (a system unit in an account repository
  would just fail every night), each `ExecStart` carrying `--user` so the timer
  runs in the mode, and no ordering on system targets. `schedule status` reads
  the account's manager, so it no longer reports a system timer with the same
  name as if it were the account's. Running while logged out needs
  `loginctl enable-linger`, which the documentation states plainly.
- **The rest of the mode stops pretending.** `prune` without `--only` pruned a
  `system` family that an account repository does not have (and said "nothing to
  prune (system)"), `delete system` answered "no snapshot" for a tree the mode
  never writes, and `update --check` wrote its state under `/var/lib` where the
  account cannot write. Prune is data-only in this mode, `--only system` is a
  usage error, `delete system` is refused, and the version state lives in
  `${XDG_STATE_HOME:-~/.local/state}/backupsystemNG`.
- **The snapshot's own manual follows the mode.** `RESTORE.md` rendered for a
  `--user` repository says so at the top, describes the account restore
  (`--part data`, target, owners) and the bare `rsync` path that matches it,
  and no longer claims the snapshot has a system tree next to it. A system
  snapshot's manual is unchanged.

## 2.3.1 — 2026-12-04

- **`init` sets up an ssh repository in one command.** `--ssh-host` and
  `--ssh-path` write `SSH_HOST` and `SSH_PATH` during the same run, in the order
  the validation needs — destination, account, root, then transport — so
  `sudo backupsystem init --transport ssh --ssh-host backup@nas.lan --ssh-path
  /srv/backup` works on a machine that has no configuration yet. Until now the
  only way was a provisional local initialisation followed by three `config
  set`, and the manual described that detour as if a local mount were required
  with the ssh transport. It is not: nothing is mounted, `DESTINATION` is not
  consulted, and `init` writes the identity and the repository directories on
  the server through the ssh channel.

## 2.3.0 — 2026-12-03

- **A command that fails is no longer read as an empty answer.** `set -e`
  stops a script on error, but bash does not carry it into a command
  substitution: a probe that died halfway returned an empty string, and the
  caller took that for a reading. A package list cut between two files, a
  snapshot whose `latest` resolved to nothing, a crontab "that does not exist" —
  each could end up in a snapshot that looks complete. Subshells now inherit the
  errexit setting, so the failure stops the run and names its real cause instead
  of quietly producing an incomplete copy.

- **The TUI chooses its configuration file.** The configuration submenu gained a
  "Load" entry: it offers the default file, the other `.conf` files of the same
  directory, and a path typed in. The choice holds for the session — the header
  names the file in use, the following commands carry `--config`, and the
  interface language follows it. A file the check refuses never takes over: the
  diagnosis is shown and the file that worked stays loaded. The menu also
  redraws on a clean screen, so three round trips no longer leave the header
  off-screen.

- **The snapshot list reads the manifest, and says so while it reads.** On a
  repository reached over ssh, the table froze on its title for a minute: it
  asked a remote `du` for every snapshot and resolved `latest` once per row. It
  now runs the same listing as the CLI — size from the manifest, one `latest` per
  tree — behind a "reading snapshots from the repository" line, so the screen
  says what it is waiting for.

- **"Press Enter" answers again after a backup.** The prompt reads the terminal
  itself rather than standard input, which a finished run may have consumed, and
  the foreground is reclaimed when it belongs to a process group that is gone.
  A `gum` left over from a menu is reaped before the prompt, since it would
  otherwise read the keystroke in our place. The header also carries the same
  mark as a run title, with the same fallbacks when the terminal cannot draw it.

- **The help and the manuals put each verb's options under that verb.** The
  general help listed the verbs, then parked every option in one block at the
  end: to learn what `backup` takes, you had to run `backup help`, and nothing
  said so. Each verb now shows its own options, aligned and in a third colour.
  The manuals follow with one option per line and its sentence (67 options, both
  languages), the examples carry `sudo`, the `meta/` section says what that
  directory holds rather than what it is not, and SEE ALSO points to the programs
  the tool actually runs — rsync, tar, zstd, age, rclone, systemd.

## 2.2.1 — 2026-12-01

- **Restoring a single file no longer talks about layouts and bootloaders.** A
  path restore — `--only etc/ssh/sshd_config` — copies that one file under the
  target: nothing is mounted, so nothing can be flattened, and no bootable tree
  is produced, so no bootloader is missing. The tool nonetheless printed the
  whole filesystem table, asked "The restore will be FLAT: /home, /boot …
  become plain directories" with `no` as the default answer, then warned that
  "GRUB/systemd-boot" had not been restored. Both had no object and could only
  stop or discourage a restore that was already exact: a path restore now says
  where the file lands and goes straight to it. Restoring a whole tree still
  reports the layout, still warns before flattening, and still names the
  bootloader.

- **A deletion no longer reports success when the repository is unreachable.**
  `delete older-than`, `delete part` and `delete logs` asked the repository for
  its listing in a way that discarded the failure: on a dead link the list came
  back empty and the command answered "no snapshot older than 3d" or "nothing to
  rotate" with exit code 0. A script that chained on it believed the space had
  been reclaimed. The listing's status is now checked, and the refusal says that
  nothing was deleted.

- **Three silent fallbacks in a restore now speak.** When the mount options of
  an NFS target could not be read, the copy went ahead without `-X` — file
  capabilities and extended attributes stayed behind — and the restore was
  announced as faithful. When the free space could not be measured, "target,
  size and space ready" was printed anyway, and the shortage only showed up
  hours later inside the transfer. And a filesystem table that failed halfway
  produced a truncated list of mount points, so a restore rebuilt fewer
  filesystems than the original while announcing "the original layout". All
  three are reported instead of assumed.

- **A truncated file sample no longer passes for a complete one.** The random
  sample (`--sample`) and the checksum sample are built by walking files; when
  that walk failed partway, the shortened list stayed consistent with itself and
  `verify --checksums` passed on incomplete coverage. The walk's status is now
  checked: the sample mode warns that it may be shorter than asked, and the
  checksum run fails rather than certify a partial listing.

- **`prepare-nas.sh` no longer ends in failure after doing its job.** It read
  the server's address with `hostname -I`, an option some builds refuse (the
  GNU inetutils 2.8 shipped on Arch exits 64). Under `set -e` that code ended
  the script — after the useful sections, so the installation looked broken
  while the settings had been made. It falls back to the routing table, then
  says the address is unknown rather than printing an empty one.

## 2.2.0 — 2026-12-01

- **The "configuration file not found" message now names the command you can
  actually type.** On a system install `/etc/backupsystemNG` belongs to root, so
  the old hint — `(run 'backupsystem init')` — sent a first-time user to a
  `permission denied`, then to a second error that explained nothing. The hint
  now carries `sudo` when the configuration directory is not writable by the
  caller, and drops it when `--config-dir` points somewhere the user owns, so
  the advice is right in both situations instead of being right in one. A
  directory that exists but cannot be entered — `/etc/backupsystemNG` in 750 for
  a non-root caller — used to be reported as a missing file, sending the user to
  recreate a configuration that was already there: the message now names the
  directory and stops suggesting `init`. `config set` on a missing file gives
  the same hint instead of a bare path.
- **`make install` also installs `bsng`**, a relative symlink to
  `backupsystem`. The generated tools already carry that prefix
  (`bsng-mail`, the NAS scripts) and the documentation writes `bsng`, so the
  short name people actually type now works; a link rather than a second
  binary, so there is one version to keep. Both completions answer to it.
- **A snapshot now carries what it takes to rebuild an LVM volume group.** The
  storage survey said an entry lived on LVM; it did not say how the group was
  made, which is exactly what decides whether `vgcfgrestore` succeeds. When
  `vgs` reports groups, the metadata part gains `meta/lvm/vgs.txt`, `pvs.txt`
  and `lvs.txt` — uuids included — plus a copy of the VG metadata file, the same
  one already sitting in the system tree where nobody would think to look for
  it. `restore` names that directory when it exists, and RESTORE.md walks
  through `pvcreate --uuid … --restorefile`, `vgcfgrestore`, `vgchange -ay`:
  the PV UUID is the part that fails without a word otherwise. Nothing is
  written when `vgs` answers nothing, because an empty survey would read as "no
  LVM" instead of "nothing to describe".
- **The tool has a mark and a launcher.** `share/icons/backupsystemNG.svg`:
  two offset squares — the previous snapshot outlined, the one being written
  filled — the same idea the `⧉` in titles carries, with PNGs from 32 to 256 px
  so a panel does not have to scale. `backupsystemNG.desktop` opens the TUI:
  `Terminal=true` because a TUI without a TTY is a window that closes at once,
  and `sudo` because the configuration lives in `/etc` in 750. `make install`
  places both, `uninstall` takes them back.
- **Notifications and pages carry the mark.** The desktop notification now
  passes the icon name and the `desktop-entry` hint, so a failure announces
  itself as backupsystemNG instead of a generic bell — same for the two other
  D-Bus clients. The READMEs open on the logo rather than a bare `#`, and the
  two `notify-send`/`busctl`/`gdbus` paths are asserted in case 109 so the hint
  cannot quietly disappear.
- **RESTORE.md now starts with the three questions that decide the restore** —
  what am I restoring, does the storage exist yet, where is the snapshot — and
  puts the volume work first, because nothing can be written onto an LVM group
  that has not been recreated. LUKS and RAID get their own honest paragraphs
  (the array's UUID is *not* recorded; `mdadm --assemble --scan` or a manual
  rebuild from `meta/storage.txt`), `meta/` is described part by part, and the
  whole thing ends on a checklist of eight lines, each of which has already
  broken somebody's restore.
- **RAID arrays are described, not just detected.** When `mdadm` reports arrays,
  the metadata part gains `meta/raid/arrays.txt` — the exact line
  `mdadm --detail --scan` printed, the one `mdadm.conf` expects, array UUID
  included — plus the geometry of each array (level, member count, chunk size)
  and the machine's own `mdadm.conf`. `restore` names that directory when the
  storage stack shows an array. The superblocks stay on the disks, so new member
  disks still mean `mdadm --create`; RESTORE.md now says which of the two
  situations you are in, and what each one does to the fstab UUID.
- **A timer can now speak up on the desktop.** `NOTIFY` takes three values:
  `failure` (default) says nothing when a run succeeds and announces it when it
  fails; `always` announces successful runs too; `off` says nothing. This is a
  timer's problem, not a terminal's: a run that works teaches nothing, a run
  that fails in silence is found weeks later. The announcement is not a second
  report to maintain — its body is the run's conclusion line, the same text
  `--quiet` leaves in the journal.
- It is not distribution-specific because it does not talk to a desktop: it
  calls `org.freedesktop.Notifications` on the session bus, the same contract on
  every distribution and every desktop. Three clients, the first one found:
  `notify-send`, then `busctl` (shipped with systemd, which the timers already
  need), then `gdbus`.
- The part that is not automatic, and is therefore written down: a timer runs as
  **root**, in the system scope, with no session bus. The graphical session is
  located with `loginctl` (type wayland/x11, active, not remote) and addressed
  as its owner through `/run/user/<uid>/bus`. With no graphical session open,
  nothing is sent and nothing fails — there is nobody to tell.
- Nothing about it can fail a run: every send is bounded by `timeout`, and the
  exit status is already decided when the announcement happens. `doctor` says
  which of the three situations you are in (mode off, mode active with a client
  and a session, mode active with nothing to talk to).
- **Titles carry the product's mark, `⧉`** — two squares side by side: the two
  trees, `system` and `data`. It is printed only when the terminal can draw it:
  the glyph is not in every font (measured: five families on the author's
  machine, none of them the terminal's own), so where no font has it the
  terminal would draw an empty box at every title — a permanent defect, worse
  than no glyph. So: UTF-8 locale, a real terminal (not `dumb`, not `linux` —
  the kernel console has no font fallback), and a font that provides the
  character, asked of fontconfig (8 ms, once per run). No fontconfig, no glyph.
  The journal never carries it: decoration stays reserved to the screen.
- The send is hooked where each command already ends: the backup's exit trap,
  prune's and archive's. A dry run announces nothing, and neither does a run
  cancelled on purpose (code 9) — interrupting a run is not an incident.

## 2.1.2 — 2026-11-29

### The repository is created closed, and that is no longer a setting

`UMASK` was a configuration key, hence a promise: "backups may contain secrets".
Measured, it held only half — copied content keeps the modes of its source
(`rsync -p`), the ssh transport writes from the server, and 38 of 87 paths were
pinned by an explicit mode anyway. What it really governed — 49 paths — was the
worst place for doubt: the files of `meta/` (crontabs, shell environments,
package lists, `root-files.list`), `changes.txt.gz`, `exclusions.txt`, the lock,
the `snapshots/{system,data}` roots and the archive — a `tar` of the whole
system in 644 with `UMASK="0022"`.

- the mask becomes an invariant: every command now creates its files closed
  (umask 0077), unconditionally; no configuration can weaken it any more;
- the key disappears from the template, both READMEs and the completion;
  `config get UMASK` answers "unknown key";
- a pre-2.1.2 configuration that still carries the line is **read**, the value
  ignored, and the warning says what replaces it ("the repository is always
  created with umask 0077"): a timer that dies on its configuration no longer
  backs up, so the line is not refused. Like any warning it is silent under
  `--quiet` — it is `config check` or `doctor` that shows it;
- case 99: a run started under `umask 0000` produces a repository in 700/600
  anyway, the archive in 600, and an old `UMASK="0022"` line opens nothing.

### Restore roots carry the name of their part

The defaults had stayed on the old vocabulary: `RESTORE_DIR_SYSTEM` pointed at
`/mnt/restore-root` and `RESTORE_DIR_DATA` at `/mnt/restore-home`, whereas the
parts are called `system` and `data` everywhere else — paths, manifests,
messages, completions.

- defaults: `/mnt/restore-system` and `/mnt/restore-data`; the template now
  names them with a comment (the help of `config show` derives from it);
- a value written explicitly in a configuration is **not** touched: only the
  defaults change, and an already configured machine keeps its paths;
- both READMEs, `docs/design-v3.md` and cases 03, 12, 55, 56 follow.

### What the code believed about a snapshot's permissions

Two false beliefs, measured on a real repository:

- the tool forced `2700` on `<id>/system` and `<id>/data`. The copy that follows
  gives the root of each tree the mode of its **source** (`/` in 555, `/home` in
  755): that forced mode served no purpose, and would have been harmful had it
  taken effect — a `/` restored in 2700 instead of 555 is not usable. Removed,
  with the comment that announced it. The door of a snapshot is the `<id>`
  directory: 700, 2750 with `LOG_GROUP`.
- `meta/`: the system part came out in 2700 by accident (setgid inherited from
  a parent at 2750, ordinary `mkdir`) while the data part came out in 2750
  (written at delivery time) — so the log group could **list** the names of
  `root.conf`, `summary.env`, `cron`, `packages` on one side and not on the
  other. A last closing step, after delivery, closes both: 700, 2700 as soon as
  a group is declared.
- four comments that attributed the lock to the content ("the trees are in
  2700 root") now name `<id>`, which is the real lock.
- case 99: the content keeps the mode of its source, `<id>` and `logs/` move to
  2750 with `LOG_GROUP`, and both `meta/` to 2700.

### A snapshot carries its how-to and its configuration

A backup tree that says neither how to recover itself nor with which settings it
was taken is usable only by the machine that wrote it — that is, by the one that
has just died. Two files therefore arrive at the root of each snapshot, next to
the manifest:

- `RESTORE.md`, **rendered from the shipped template**
  (`share/templates/RESTORE.md`, installed by the Makefile): the path without
  the tool (`rsync -aHAX`, that of a rescue system) and the path with `restore`,
  the two sets of commands for the two trees, the order system → data, and a
  **Before you boot** section that insists on what remains to be done before the
  first boot — fstab and UUID (`blkid`), bootloader (reinstall, regenerate,
  `root=`), initramfs if the medium changes, LUKS header absent from the backup,
  SELinux relabelling. The template is the single source: the document cannot
  tell anything other than what `restore` does without the template changing
  too;
- `run-config.env`, the **resolved** configuration (defaults included) in a
  whitelist: `DATA_ROOT`, `DATA_PATHS`, exclusion patterns, `RSYNC_ARGS_*`,
  fingerprints, retentions, calendars are copied; `DESTINATION`, `SSH_*`,
  `EMAIL`, `RCLONE_REMOTE`, `AGE_KEY` go out as `<set>` — a record, not a
  configuration leak into every archive pushed to a cloud;
- the how-to exists **in both languages**, like the READMEs: `RESTORE.md` and
  `RESTORE-fr.md`, each pointing to the other, rendered from
  `share/templates/RESTORE.md` and `RESTORE-fr.md`;
- a write failure is a warning, never the failure of a snapshot;
- case 101: the three files are present in both trees, both templates are fully
  filled, and no sensitive value appears.

### All warnings move to the grid

A warning was written as a full-width sentence, without the label column that
aligns the rest of the block — "WARN setcap missing: file capabilities not
reapplied (…)" next to "WARN flattened restore …". The 51 warnings of
the code now use the same two-column form: a short subject in column 1, the fact
in column 2 (`WARN capabilities · setcap missing: not reapplied`). No behaviour change, no
exit code touched, and the sentences that the test cases exercise are kept word
for word in the value.

### `--only` also restores from the data tree

`--only` (one file, one directory) existed only for the system part: the guard
answered "the path is relative to the root of the system snapshot" and
`--part data` was refused — whereas recovering a file from a home is the most
common case, and the code's own comment already said that a
partial restore in data was legitimate. The named path is now relative to the
root of the tree being read (`/` for system, `DATA_ROOT` for data), the tree
structure is recreated under `--to`, and `--in-place` writes to the original
path (the root recorded in the snapshot, never that of today's configuration).

- case 100: file and directory in both trees, permissions kept, path absent =
  code 4, `..` refused, `--only` without `--part` refused naming the two trees,
  and a deleted file returns to its place through `--in-place`.

### The changelog exists in two languages

The repository's documentation already followed the rule "English by default,
French next to it" for the READMEs; the changelog existed in French only —
and it is the document an English reader opens to learn what changed.

- `CHANGELOG.md` is now **the English one**, `CHANGELOG-fr.md` the French one;
  each points at the other at the top, like `README.md`/`README.fr.md`;
- the **whole** history is translated, not just the recent versions: both files
  carry the same 122 headings in the same order, and the same number of bullets
  (checked before publication);
- identifiers, commands, paths, configuration keys and file names are left
  untouched in the English version; only the placeholders between angle brackets
  and the locale-dependent messages are translated;
- `make install` drops both into `share/doc/backupsystemNG/`.

### `meta/` is closed the same way everywhere

`meta/` holds the records that describe an attackable machine (crontabs, shell
environments, package lists, `root.conf`). It was meant to be closed — "2700,
the setgid keeps the group coherent" — but the owner depended on the transport:
locally, `mkdir -p` under a setgid parent inherited the log group; over ssh, the
directory is created by an `rsync` from a temporary directory owned by root, and
that ownership is what the server received. Measured on the NAS: the 29/11 12:02
snapshot came out with `meta/` in `root:root` and its children in `root:logbkp`,
the only ones in the whole repository in that case.

- the repository's "closed" policy now sets **700 `root:root`**, in both
  transports, and the setgid is gone: under a directory where the group has no
  right at all, it would only label files that root alone will read;
- the data part gains by it: its `meta/` used to be `700 root:logbkp` (the group
  could list the names inside), it is now closed like the system one;
- outside root (a test case running as a user) the `--chown` is not requested: it
  would make rsync exit with an error, and the repository belongs to whoever
  writes it anyway;
- cases 99 and 48: both `meta/` are checked at 700, and the README states
  explicitly that `meta/` is left out of `LOG_GROUP`.

### A release watch that never acts on its own

Updating a tool that runs as root from a timer asks two separate questions:
"is there something newer?" and "do I install it?". The first can be automated,
the second cannot.

- `schedule` installs a daily timer running `backupsystem update --check`: the
  latest release is compared with the installed modules and the answer is
  recorded in `/var/lib/backupsystemNG/update-check.env` (644 — an alert has to
  show up even for a non-root user);
- **every** command then prints one line right after its title when a newer
  version exists — `WARN update · 2.1.3 is available …`. No ordinary command goes
  to the network: the check is dated once, and a backup run never depends on
  GitHub;
- `sudo backupsystem update` states the version, asks for confirmation (default
  **no**), downloads the official release, refuses an archive that does not carry
  the version it claims, builds the staging tree, checks that the staged binary
  answers that version, then copies it under `PREFIX`. No downgrade, no
  installation while a run is active, no installation without root (the refusal
  names the exact command);
- **nothing under `/etc`**: neither the configuration nor the templates. New keys
  arrive in `share/templates/`, where `config check` names them;
- `UPDATE_CHECK="off"` removes the warning line *and* the timer;
- case 102: the comparison is numeric (`9.9.9` > `2.1.1`), the warning follows the
  title once and stays quiet under `--quiet`, `--json` and `UPDATE_CHECK=off`, an
  older release is reported as such, and a refused installation downloads nothing.

### The destination never enters its own snapshot

`init` already refuses a configuration that would copy itself, but
the root "/" is exempt: a system backup inevitably sees the disk holding the
destination, and the exclusion is what keeps it out.

- on the `mountpoint` and `local` transports the destination is now excluded by a
  pattern **anchored on the transfer root** (`/backup/` under `/srv`, the absolute
  path when the root is `/`) — `--exclude=/srv/backup` matches nothing when the
  root is `/srv`;
- that pattern is placed **before** the `EXCLUDE_SYSTEM`/`EXCLUDE_DATA` list: rsync
  keeps the first rule that matches, so a user list that re-includes the
  destination cannot bring it back;
- when it applies, the run says so in two columns: `INFO destination excluded
  (forced) · /backup/`;
- case 103: anchored pattern, trailing slash on the root, misleading prefix
  (`/srvx`), full relative path, and silence when the destination is outside the
  root.

### The journal speaks the same language as the screen

Three writers coexisted: the success lines were filed as `[OK]` in the journal
while all of them printed `[INFO]` on screen. Re-reading a run after the fact
therefore meant translating "INFO on screen, OK in the file".

- the journal tag is now **the screen's tag**: `[INFO]` wherever the line prints
  `[INFO]` — `preparation`, `system/data metadata backup`, `snapshot created`, the
  prune and delete summaries;
- green still says "success" on screen, and the `OK` level is gone from the journal
  (nothing read it: no test, no summary, no `doctor`);
- what stays distinct is what should be: `[WARN]`, `[ERROR]`, `[DEBUG]`.

### A run's volatile files can be read by the group

Progress counters, raw rsync output and archive logs live in `${TMPDIR}/backupsystem`
(tmpfs, so nothing survives a reboot) — but the directory was set to **2710**: the
group could traverse it, not list it. Those file names carry the run identifier,
which nobody guesses from outside, so `logbkp` held rights on unfindable files.

- the directory moves to **2750**, like the repository's `.backupsystem`: the group
  lists it and reads the 640 files;
- without `LOG_GROUP` it falls back to **exactly 700** — a plain `chmod 700` let a
  previous run's setgid survive, leaving 2700 with no group to talk to;
- case 20: volatile directory mode and group, plus one run file's mode and group.

### One command's help, not the help of everything

`backupsystem --help` scrolled through every section to find one option: `restore`'s
`--layout`, `verify`'s `--health`. Every command now has its own.

- `backupsystem <command> help` — and `help <command>`, and `<command> --help`, which
  say exactly the same thing;
- `backup help` shows `BACKUP`, the data family and the lock; `restore help` shows
  `RESTORE`; `verify help` shows `VERIFICATION`; `archive` and `push` share
  `ARCHIVE / CLOUD`; `prune` and `schedule` get their own sections;
- a command without a section of its own (`list`, `delete`, `doctor`, `config`, `tui`,
  `update`, `version`, `server-setup`) shows its entry and what it does, never another
  command's options;
- **asking for help runs nothing**: the branch sits before the command dispatch
  (`backup help` used to start a backup), and before `version`;
- one source only: the full page carries invisible markers, and a single
  command's page is cut on them. No text recognition, so no bet on a title's
  casing;
- `backupsystem help` with no argument is still the full page, unchanged to the
  character (checked with `diff` before and after);
- an unknown command (`help nope`) stays a usage error (code 2);
- `init`'s help names the keys its options write: `--destination` →
  `DESTINATION`, `--transport` → `DEST_TRANSPORT` (nothing when the option is
  omitted), `--reinit` writes no key;
- `config help` finally separates the two needs: the **list** of keys and their
  **type** read no file (it is 600 root, and finding out that a key exists should
  not be a privilege); only the **current value** requires it, and its absence is
  stated (`not read: … is not readable — sudo for the value`) instead of failing
  the command;
- `restore help` explains `--source`: the single data entry to restore, given
  absolute (`/home/alice`) or relative to `DATA_ROOT` (`alice`), and what happens
  without it (every recorded entry);
- `restore help` explains `--layout-map`: the device imposed per mountpoint, for
  when the snapshot's fstab names a vanished UUID and several partitions would fit
  — it fixes the report and what is mounted, never the data written;
- `restore help` closes on a `LAYOUT` paragraph that sums the layout up at a
  glance (flattened tree, `auto`/`smart`/`flat`, what makes a partition acceptable,
  the ambiguity, unmounting on exit) instead of leaving the reader to stitch five
  options together.

## 2.1.1 — 2026-11-29

### The conclusion names the tree

A timer run leaves only one line in `journalctl` — the argv of the unit is not
there — and it did not say whether the snapshot written was `system` or `data`:
two runs of the same night looked alike, and the systemd unit had to be reopened
to know which one had run.

- `backup (data) <id> success: …`, and `backup (system, data) …` when both
  trees of the run were written;
- the mention is also on the `dry run` and on the **failure** conclusion: it is
  computed from the resolution of the families, so a run that dies on a
  repository directory still names what it was to write;
- `prune` already carried it (`prune (data): …`), `archive` too: the `--quiet`
  output is now homogeneous from one end to the other;
- both READMEs and the man pages take up the real line of the binary.

## 2.1.0 — 2026-11-28

### Encrypted archives, and a push that says what it sends

`archive` could produce a `tar.zst` that anyone could read — including a cloud
provider, the last place where the archive lands. `age` now encrypts in a single
pass: `tar` sends its zstd stream into `age`, so the plaintext never touches the
disk, and the fingerprint covers the encrypted file.

- `AGE_KEY` names a file of **public** keys (`age1…` recipient or SSH
  ed25519/RSA key, one per line — several keys = several doors); the validation
  refuses a relative path, an unreadable file and a PRIVATE key;
- `push` sends `.age` when it exists, and `UNENCRYPTED_PUSH` (allow|warn|refuse,
  default warn) decides what it does with a plaintext archive;
- `archive --no-encrypt` leaves a plaintext archive despite `AGE_KEY`, for one
  run only, and says so;
- `doctor` announces the encryption and its number of recipients;
- restoring an encrypted archive remains manual (`age -d -i` then `tar -xf`):
  the private key is not on the machine that backs up.

### Dependencies say which FUNCTION they serve

A single list mixed the foundation and the tools of a feature: a missing `zstd`
made `doctor` fail whereas only `archive` depends on it, and `rclone` did not
appear there at all — `push` failed alone, without diagnostics.

- `dependencies · core` is fatal (45 commands); each other line names a
  feature (`archive`, `push`, `tui`, `schedule`, `restore layout`, `chroot`,
  `system metadata`, `filesystem probe`, `btrfs metadata`, `selinux restore`,
  `ssh transport`, `throttling`, `backup --go-snapshot`, `bsng-mail`) and says
  what is lost;
- the lines of a feature not reachable from the current configuration are
  omitted rather than warned;
- `make audit-deps` (tools/audit-deps.py) confronts the list with the code: 0
  declared without call, 0 called without declaration. It found twelve omissions
  (`basename`, `cksum`, `comm`, `gzip`, `mountpoint`, `xargs`, `bash`, `mount`,
  `umount`, `blkid`, `lsblk`, `chroot`) and a false dependency (`nproc`).

### Email: a fallback, a test, and the right interface

- `mail` without an MTA fails ("Cannot start /usr/sbin/sendmail"); `_send_mail`
  tries the configured command then, once only, `bsng-mail`, which speaks SMTP
  from the user's msmtp account (fallback under `sudo`, where `HOME` is
  `/root`);
- `doctor` offers a test send as soon as `EMAIL` is filled in: it asks, never
  under `--json`/`--quiet`, and `--yes` in a non-interactive answer;
- when the mailer hands over to `sendmail`, `doctor` offers to publish the
  account found under `/etc/msmtprc` (msmtp reads only that file as root), with
  consent and without ever overwriting;
- `MAIL_COMMAND` follows the interface of `mail(1)` (`-s <subject> <recipient>`):
  `msmtp` alone does not fit, `doctor` says so instead of letting a send fail.

### `doctor`: a single grid, and verified levels

- the label column is computed from the content (floor 28, ceiling 40) instead
  of being fixed; the DEBUG lines go through the same grid as the rest; so does
  the verdict;
- an unknown level (`_doc_row INFO`) added a line that the rendering did not
  know how to display: it vanished without a word. The levels are validated, and
  an unknown level exits with an error;
- the email test question is asked AFTER the timer stops: asked during, it was
  erased by the drawer, which kept running.

### ssh: what failed silently

- `delete logs`, `delete store` and the restoration of SELinux labels queried
  the local mount: over ssh, they exited 0 doing nothing. They now query the
  repository;
- `verify --quiet` and `prune` reported "unexpected failure" on a documented
  code (the ERR trap turned 4/5/10 into 1);
- an allowed root LARGER than `SSH_PATH` works: `doctor` says so as a warning
  instead of announcing that every backup will fail.

### Miscellaneous

- `list` offered `--files`/`--parts`, refused in 2: the completion now follows
  the real options;
- the TUI names `gum` as a dependency, and announces it when missing.


### A CIFS/SMB share is not a repository

SMB2/3 transports no POSIX metadata: the server attributes each object to the
session user and stores the modes of its `force create mode`, not those rsync
set. Measured on a Samba 4.x share, a file created in 0640: 0666 without an
option, 0766 with `modefromsid`, 0666 again with `vfs objects = acl_xattr` (and
no `security.NTACL` written) — whereas the client reads back 0640 in all three
cases. No probe run on this machine therefore distinguishes a good share from a
bad one, and a restore would render private keys readable by all.

- `init` REFUSES the configuration on CIFS/SMB, and the preflight refuses again
  before the first byte (a mount can change after init);
- `doctor` reports a failure, it no longer settles for a warning;
- `dest_supports_xattrs` no longer counts CIFS as carrying attributes;
- restoring to CIFS removes `-o`/`-g` (`--no-owner --no-group`) and says so,
  instead of counting un-restored owners;
- `archive --output` on the share remains the right way to drop something
  there: the metadata lives in the archive.

### Failures no longer pass for successes

- **ssh**: the fingerprint of the filesystem is compared with the recorded one
  (the ssh branch returned 0 without comparing anything; measured: identity
  OLD-UUID against a server answering NEW-UUID, run in 0);
- **end of transfer**: the tree of the family must exist in the new snapshot.
  Measured, tree replaced by an empty directory along the way: "snapshot created
  · 0 file" and a `success` manifest, the transferred files landing next to it.
  The snapshot is no longer signed, the run exits in 5;
- **`backup --sample N`**: with no eligible file (all above 10 MiB), it refuses
  instead of launching a full copy that carried the `sample` tag;
- **`restore --part data`**: an absent tree, or a snapshot without `DATA_PATHS=`,
  exits in 4 (before: rc 0 and "restore finished" without having restored
  anything). The fallback that re-read the entries built
  `snapshots/data//absolute/path`;
- **`prune`**: a failed deletion no longer counts as deleted, is excluded from
  the total space freed, and makes the command fail in 5 (before: "1 snapshot
  deleted" report, rc 0, snapshot still there). `return 5` was in addition
  converted into "unexpected failure (code 1)" by the ERR trap.

### The allowed root of the server helpers comes from the configuration

The three helpers of the `ssh` transport (`bsng-lock`, `bsng-verify`,
`bsng-rmtree`) had `/media/diskusb/data/backup` as a **hard-coded** fallback
value, and `prepare-nas.sh` a default account (`${SUDO_USER:-olivier}`): that
was the path of a particular installation, not a neutral value. At someone
else's, the helpers confined to a non-existent directory — either everything was
refused with a message about an unknown path, or writing was allowed under a
tree that was not theirs.

- `prepare-nas.sh` requires `--root` (or `BSNG_RM_ROOT`) and `--user` (or
  `SUDO_USER`), validates that the root is **absolute and different from `/`**,
  and `server-setup` passes it `SSH_PATH` and the `SSH_HOST` account.
- The three helpers **refuse to run** without a declared root: code 4 with a
  message that names `/etc/bsng-rmtree.root` and the repair command. A fallback
  path, even a "reasonable" one, cannot be correct for everyone.
- Usage still takes precedence over the configuration: a faulty call returns 2,
  not 4.
- `config_validate` refuses `SSH_PATH=/` — which emptied the confinement of
  `bsng-rmtree` (empty root, pattern `/*` accepting everything) — and relative
  paths.
- `server-setup` now compares `/etc/bsng-rmtree.root` with `SSH_PATH`: a moved
  repository, or the deleted file, reinstalls instead of answering "nothing to
  do" whereas every lock then fails in 4.
- `doctor` probes the same file and warns instead of giving a green light.
- The remote installation command is no longer protected twice: `%q` per word
  **then** a pair of apostrophes closed on an apostrophe in the path
  (`/srv/a'b`) and the server answered "unexpected EOF".


### `backup --sample N`: a test snapshot in a few seconds

Exercising the transports (local, nfs, ssh), `verify`, `list`, `restore`,
`prune`, `archive` or `push` required a full run — hours on a desktop machine.
`backup --sample N` writes only a **test snapshot**: at most N ordinary files
per tree, drawn at random, each under 10 MiB.

It is a real snapshot — manifest, metadata, tree dense by `--link-dest` — so
everything that reads it afterwards works without adjustment. Three things
distinguish it from a backup, and none of them is silent:

- the identifier carries the `sample` tag (`2026-11-27T19-17-55+0100-sample`, or
  `…-essai-sample` with `--tag essai`);
- the console writes `WARN sample mode (data tree) 10 files drawn at random, each
  under 10 MiB — TEST snapshot, not a backup`;
- the flag forces the full fingerprints (`--checksums`), without which `verify`
  would refuse the snapshot ("has no checksums").

The draw discards files larger than 10 MiB, does not cross a mount (`-xdev`)
and returns the paths relative to their source, which `rsync --files-from`
expects — with `--from0`, the list being separated by NULs: without it, rsync
reads lines and copies only one (measured: 10 drawn, 1 copied).

CLI only: the TUI does not offer it. `--sample 0` or `--sample abc` are refused
(rc 2), and the flag is too on the commands that do not use it.


### Calendar entry is guided and verified

The field was called "type something": `vdfklfdkldsd` was accepted, the command
composed with it, and the refusal only arrived after "Install the schedule?".
Three changes:

- a syntax line, once only, before the five questions: "systemd syntax, e.g.
  'Mon..Fri *-*-* 03:00:00' or '*-*-1,15 04:30' — empty = no timer";
- each value is validated on typing, with the **same judge as the CLI**
  (`systemd-analyze calendar`): the refusal arrives where the error is
  corrected, with the expression quoted and the reference to `systemd.time(7)`;
- the faulty value remains in the field, so it is corrected instead of retyped
  from scratch. Empty passes without reproach: it is "no timer".


### An empty plan offered to exit, not to act

Twice the same shortfall, after the removal of the pointless questions: when the
plan was empty, the TUI handed back control without offering anything, whereas an
interactive menu is precisely there to avoid going to edit a file by hand.

- **Scheduling**: a file without any calendar displays its plan (all
  "not installed") then asks **"No calendar in the file: enter one
  manually?"** — and entry of the five calendars follows, empty values
  by default. A non-empty plan keeps its "Use these calendars?" question.
- **Pruning**: when the policy keeps everything, the TUI says so ("nothing to prune:
  the file's policy keeps all snapshots") and offers to open the
  configuration to change it, instead of handing back control on a silent pause.


### Scheduling no longer asks to install an empty plan

Same defect as pruning, one step further: after showing the
calendars, "Install the schedule?" was asked even when the plan installed
**no** timer.

`schedule install --dry-run --json` renders the plan on one line —
`{"unit_dir":"…","timers":4,"removals":0,"units":[…],"remove":[…]}` — and the TUI
reads these two figures. `timers` zero **and** `removals` zero: nothing to set, nothing to
remove, back to the menu. Both, because an empty plan is not always without
effect: on a directory that already carries units, it removes some — and there the
question remains legitimate. As with `prune`, `--json` requires `--dry-run`.

Two fixes along the way: `ui_kv` now honours `--json` (the two-column block
of `schedule install --json` was printed before the object, which made the
output unparseable); and the TUI no longer truncates the binary's output with
`head -1` — the resulting SIGPIPE, combined with `pipefail`, terminated the TUI.


### The TUI does not prune when there is nothing to prune

After the preview, the TUI asked **"Apply these deletions?"** even when
the plan was empty — a question with nothing to answer, and a
"yes" that launched a pointless pruning.

`prune --dry-run --json` now renders the plan on one line per tree —
`{"family":"data","policy":{…},"snapshots":3,"kept":1,"to_delete":2,
"to_delete_ids":[…]}` — and the TUI reads that figure: `to_delete` zero on all
trees, no question, back to the menu (the preview has just explained why,
tree by tree). The figure rather than the sentence: recognising "nothing to
prune" in a grid breaks at the first label change, which this piece of work has
just made.

`--json` describes a plan: without `--dry-run`, the command refuses and says so.


### Scheduling: the file's calendars are shown, then you choose

The "Scheduling → Install" entry asked for three values typed at the keyboard
with hard-coded defaults (`02:00`, `Sun *-*-* 04:00:00`) — therefore without ever
showing the file's calendars, and offering times the configuration did not
contain. The TUI now displays the file's plan
(`schedule install --dry-run`: one line per job and per family), then
asks **"Use these calendars?"**. On no, it takes the five
calendars one by one, with the file's value as default, and a field left
**empty** means "no timer for this job".

The prerequisite was that the CLI know how to say it: `--prune-calendar` overwrote
both families, `--no-prune` both as well, and nothing removed a family's only
backup. Four named flags therefore come in —
`--backup-calendar-system`, `--backup-calendar-data`,
`--prune-calendar-system`, `--prune-calendar-data` — where an empty value removes
that timer. The install block names the real source ("not
installed (--prune-calendar-system is empty)", and not the file's key when
the answer comes from a flag), and a rejected expression is quoted under the name
of the flag that carried it.

Two fixes found on the way: `schedule install --dry-run` indeed wrote
no unit but **enabled the timers** (daemon-reload then
`enable --now`) — the simulation no longer touches systemd and says so; and the summary
of a simulation no longer says "schedule installed" but "schedule (dry run)".

The TUI's `Command:` line now quotes the arguments as one could
retype them: an empty argument is written `''`, values with spaces are in
quotes.


### The `prune` lines in the grid, and the `--yes` confirmation

Three lines remained in prose in the middle of a two-column block:

    INFO    nothing to prune in the system tree (no snapshot)
    INFO    2 orphan logs deleted in /media/NAS/backup/.backupsystem/logs
    INFO    Delete 1 snapshot from /media/NAS/backup/nfs/<host>/snapshots/data? → yes (--yes)

The first two became grid lines — `nothing to prune
(system)` / `no snapshot` (or `retention satisfied`), and `orphan logs deleted` /
`2 · <dossier>`. The third was the most awkward: it reads like a
question asked and left unanswered, whereas it is the record of an
answer coming from the flag. `ui_confirm` now writes

    INFO    confirmed (--yes)     Delete 1 snapshot (data tree)

— the decision as a label, the question without its `?` as the value, and without the full
path that filled the column to restate the destination already announced at the
top of the block.


### `prune` without `--only` prunes only active families

A configuration that no longer backs up the system (`BACKUP_SYSTEM=false`)
still heard, on every `prune` without `--only`:

    INFO    nothing to prune in the system tree (no snapshot)

Two things wrong at once: the line talks about a tree this
configuration no longer writes, and it describes as a mere observation a pass which,
if system snapshots existed, would have deleted them — a deletion that
nobody asked for by setting the flag to `false`.

`prune` without `--only` therefore now walks only the active families, like
`backup`, the TUI and `schedule install`. `--only system` remains the explicit
way to clean up a disabled family, and then says so plainly. Both families
disabled together: named usage error (`BACKUP_SYSTEM and
BACKUP_DATA are both false`), not an empty run. The help, the two man
pages and the two READMEs say so.


### The TUI no longer prunes with a policy typed at the keyboard

The "Prune" entry asked for four numbers per tree — eight questions to
recopy `KEEP_*` values that `prune` already reads from the configuration file. A
figure typed there did not survive the next run, whereas the configuration is
the state: the TUI therefore applies the file, like the CLI.

    Preview of deletions:         ← prune --dry-run --yes, the file's policy
    Apply these deletions?        ← if the preview succeeded
    prune --yes

Two intended consequences: the preview shows the policy actually applied
(`policy (system)` line of the binary), and a failed preview — empty policy
for a tree, unreadable repository — is no longer followed by "apply?": the refusal
has already been stated, the question would no longer make sense. `_tui_run` and `_tui_paged`
publish their return code in `TUI_LAST_RC` for this sole use.


### `verify --sample` no longer says "all recorded files"

The displayed mode came from the manifest alone (`CHECKSUMS=full`), not from the check
actually performed: a `verify --sample 200` on a snapshot with full
checksums announced

    check    SHA-256 checksums: 200 (all recorded files)

three hundred checksums short. The report now reads what was done:

    SHA-256 checksums: 200 of 454 (sample)      # --sample 200
    SHA-256 checksums: 454 (all recorded files) # without --sample

The total is that of `checksums.sha256` (454), not the number of files in the
manifest (446): it is the list that was drawn at random. A `--sample` larger
than the list reads everything, and therefore announces itself as complete — it is the read that
decides, not the flag. The JSON follows (`"mode":"checksums-sample"`).


### TUI in French, CLI unchanged

The TUI now speaks the language of `TUI_LANGUAGE` (`auto` follows `LANG`, `fr` and
`en` force it): menus, questions, confirmations and messages are translated. The
CLI, the run log and the man pages remain English — a run launched
from the menu therefore reads exactly like a run launched from a terminal, instead
of mixing two vocabularies on the same screen.

The texts are data, not code: `share/backupsystemNG/tui/en.conf` and
`fr.conf`, one `CLÉ=texte` pair per line, read **without eval**. A key missing
from a translation falls back to English (and not to the key name), so an
incomplete translation remains usable.

The prerequisite was to decouple the choices from their labels: the TUI recognised
a choice by comparing the text rendered by gum (`case ${choice#*  } in "System")`),
which fell silent as soon as the label changed. `_tui_choice_index` now returns
the **position** of the chosen line, and the eight menus decide on that
number — case 85 rejects the return of a text comparison.

Measured on the binary, with a fake `gum` across the path: `TUI_LANGUAGE=fr` →
"Sauvegarder … Quitter", `TUI_LANGUAGE=en` → "Backup … Quit", `auto` +
`LANG=fr_FR.UTF-8` → French, `auto` + `LANG=C` → English. A translation
missing one key returns English for that key and keeps the rest translated.


### The wait ticker stops with its process

`ui_ticker_start` watched `$PPID`: in a bash subshell, `$$` keeps the
value of the main shell and `$PPID` that of the **grandparent**. The ticker
therefore observed the process that launched the CLI — the shell, or the TUI — and not the
CLI itself: a finished (or killed) command left its ticker drawing
every second for as long as that parent lived. Observed in the TUI:
`INFO reading (data tree) 31s`, 32s, 33s… for minutes after the end of
the command.

The guard is now `$$`, the CLI's PID: it disappears with it. Measured with
a CLI that dies at 2 s and a parent that lives 6 s — two frames (0s, 1s) and nothing
afterwards, instead of a loop until the parent's death.

One-second race remains: the ticker draws AFTER its `sleep`, so if
the CLI dies during that sleep, the next frame arrived after the verdict and
stayed stuck there. It now rechecks the CLI's life before each frame, and
only erases its frame on exit if the CLI is still alive — otherwise the late erase
took away the line the parent had just written. That is what made
the TUI's "Press Enter to return to the menu…" prompt disappear after `verify`: it
was posted, then erased by the ticker frame, and the TUI waited for a
key without asking anything. Measured: CLI dead at 2.5 s, prompt written just after,
parent alive 6 s → frames 0s/1s/2s, none after the verdict, prompt intact.


### TUI: a failing action no longer closes the TUI

`backup --only system` on a configuration where `BACKUP_SYSTEM=false` is a
usage error (code 2): the TUI composed the command, the refusal was displayed…
then the TUI **terminated** on

    ERROR   unexpected failure (code 2, line …): return "${rc}"

`_tui_run` and `_tui_paged` returned the command's code to `main`, which carries
the ERR trap: a non-zero code there passed for an unexpected fault and exited. They
now return 0 — the failure has already been stated by `backup: failed (code 2)` — and
the menu returns.

And the question "What should be backed up?" no longer offers a disabled
family: the choices are built from `BACKUP_SYSTEM` / `BACKUP_DATA`,
a single active family is announced and used directly, none makes the command
refuse with a message. The `Command:` line no longer has a double
space when no `-c` is passed.


### TUI: the list displays, the commands shown are complete, verify no longer lies

Three findings from the validation pass.

`gum table` was used to **display** the snapshot list: it is an interactive
selector (arrows, ENTER) that redraws in a loop and only returns the chosen
line on the keypress — the header displayed alone, then the lines came out as CSV
after ENTER. The list is now an aligned text table, in the pager,
with nothing to choose.

The `Command:` line announced `backupsystem backup --tag test`, without the
`-c /etc/…` actually used: it now shows the full line
(`backupsystem ${TUI_ARGS[*]} …`), backup, restore and schedule.

`verify` offered "Integrity: SHA-256 checksums" on a snapshot older
than the checksums: the command refused (code 4) and the TUI additionally displayed
"unexpected failure … return "${rc}"". Two fixes: the menu reads the
presence of `checksums.sha256` (same criterion as `verify`) and offers only the
readability check when it is missing; and `cmd_verify` exits with `exit` with
its documented code (4, 10) instead of `return`, which woke the entry point's
ERR trap.

Finally, a running wait ticker is stopped by `die` / `_on_err`: its
last frame no longer survives the verdict.


### `BACKUP_<famille>=false` also removes the pruning unit

`schedule install` did not install the backup of a disabled family, but
left its **pruning** in place: "existing snapshots keep a
policy". Wrong in the case that matters: a secondary configuration such as
`nfs.conf` (`BACKUP_SYSTEM=false`) never writes the system tree of ITS repository —
there is therefore no snapshot there to age, and the unit ran for nothing.
Worse, the summary line blamed the calendar:

    prune system    not installed (PRUNE_SYSTEM_CALENDAR is empty)

whereas the reason is the family itself. Henceforth:

    backup system   not installed (BACKUP_SYSTEM=false)
    prune system    not installed (BACKUP_SYSTEM=false)

and a previously installed pair is removed. The pruning calendar becomes
without effect for a disabled family, whatever it is.

A consequence to know: if a family was backed up then disabled in
the same repository, its old snapshots are no longer pruned automatically —
`delete backups` removes them by hand, or a dedicated configuration with
`BACKUP_<famille>=true` keeps the policy.


### `archive --skip-existing`: an already-written archive no longer stops the unit

The scheduled unit runs `archive --quiet` then `push --quiet`. If the snapshot's
archive already existed — manual run the day before, resumption after a failure —,
`archive` stopped on "archive already present (use --force)": the unit
failed, and since the second `ExecStart` was not reached, **nothing was
sent**.

`--skip-existing` keeps the archive in place (two-column information, no
rewrite) and returns 0, so the send takes place. That is what the
`backupsystem-archive` unit now carries; interactively, the refusal remains the default
behaviour, and `--force` rewrites as before.


### `schedule` in the same frame as the other commands

`install`, `remove` and `status` open and close on the timestamped titles, and
their facts pass in two columns:

    INFO    unit written          /etc/systemd/system/backupsystem-backup-system.service
    INFO    timer enabled         backupsystem-backup-system.timer
    INFO    schedule installed    4 timers · /etc/systemd/system

The old step line `>>> installing the systemd schedule` becomes an
`INFO`: nothing in the output carries the `>>>` label any more, and `ui_step` has disappeared
with it.

No timer installed (`0 timers` — everything is empty or disabled in this
configuration): the two advice lines `Check:` and `Next runs:`
disappear, there is neither state nor next execution to look at.

The `systemctl` output no longer appears in the middle of the block ("Created symlink
… " four times): it is captured, rendered by `--verbose`, and shown
in full on failure — it is then the only text that matters. And
`schedule remove` no longer tries to disable a timer that was never
installed: instead of systemctl's "Failed to disable unit: … does not exist",
a line says it (`timer not installed`), and the summary counts what was removed
(`4 timers · 8 unit files · …`) instead of what one tried to remove. `show`
remains untitled: its output **is** the text of the units, like `config show`.
### `schedule` no longer reads defaults in place of an unreadable configuration

The configuration file is 600 root. `schedule show` run without `sudo` on an
existing but unreadable configuration did not read it: it fell back on the
**default** calendars (Sun 03:00, 02:00, Mon 04:00, 04:30…) and presented them
as this configuration's plan — including
« archive: not installed (ARCHIVE_CALENDAR is empty) » for a key that held
`*-*-1,15 04:30`. Defaults now apply only to a **missing** configuration
(installer before `init`, a legitimate case); a file that exists but is
unreadable is refused, code 3, with its path:

    ERROR   configuration file unreadable: /etc/backupsystemNG/local.conf

### Two configurations no longer steal each other's systemd units

`schedule install` wrote `backupsystem-backup-system.service` whatever the
configuration file. Installing the schedule of a second configuration therefore
rewrote the first one's — the service points at the file it received at
install time — and snapshots of one destination stopped being taken while the
other ran twice.

The file name now provides the suffix: `local.conf` →
`backupsystem-backup-system-local.service`, `backupsystem-archive-local.timer`.
The default configuration (`backupsystemNG.conf`) keeps the bare names, so an
existing installation is not rewritten. `schedule show`, `status` and `remove`
apply the same rule — removing the schedule of `local.conf` does not touch the
default conf's — and the install prints the suffix used.

### `schedule install` applies only the calendars that are set

An empty calendar is no longer a refused configuration: it means "no timer for
this job". `config set SCHEDULE_DATA_CALENDAR ""` is accepted, and
`schedule install` writes only the units whose calendar is set — while removing
those that no longer are. A configuration that declares only the archive
therefore installs only the archive pair:

    sudo backupsystem config set SCHEDULE_SYSTEM_CALENDAR ""
    sudo backupsystem config set SCHEDULE_DATA_CALENDAR ""
    sudo backupsystem config set PRUNE_SYSTEM_CALENDAR ""
    sudo backupsystem config set PRUNE_DATA_CALENDAR ""
    sudo backupsystem config set ARCHIVE_CALENDAR "*-*-1,15 04:30"
    sudo backupsystem schedule install

`schedule show` says, for each missing unit, why it is missing
(`not installed (SCHEDULE_DATA_CALENDAR is empty)`), and `config check` remains
`valid`. Non-empty expressions are still checked by `systemd-analyze` before
being written. `BACKUP_SYSTEM=false` still takes precedence over the calendar,
and `--daily` / `--calendar` / `--prune-calendar` / `--archive-calendar` remain
explicit flags that do apply even when the conf is empty.

Case 08: the "empty calendar" refusal becomes removal of the unit, the other
family left intact.

### `schedule`: an "archive + push" pair, twice a month

A fifth pair of units, `backupsystem-archive.{service,timer}`, archives the
latest snapshot of **both** trees then sends both archives (with their
checksums) to the rclone remote:

    sudo backupsystem schedule install --archive-calendar "*-*-1,15 04:30"

`ARCHIVE_CALENDAR` carries the calendar in the configuration; when empty, the
pair is not installed — it assumes `ARCHIVE_DIR`, `RCLONE_REMOTE` and `rclone`,
any of which a machine may lack. `schedule install` refuses to write it if any
of the three is missing, or if the remote is unknown: a failure at install
time, not at 4:30 in the morning. `--no-archive` removes a pair already
installed, like `--no-prune` for pruning.

The service carries two `ExecStart` (`archive --quiet`, then `push --quiet`):
under `Type=oneshot`, systemd stops at the first failure, so `push` never goes
out on an archive that was not written (measured, not assumed). And it records
the rclone configuration of the user who ran `sudo` when root's does not know
the remote:

    Environment=RCLONE_CONFIG=/home/<user>/.config/rclone/rclone.conf

since the unit itself runs without `SUDO_USER`. `archive` and `push` finally
each write a closing line: a timer run therefore leaves one trace per tree in
`journalctl`.

### Over ssh, `archive` no longer takes the server path for a local directory

Without `ARCHIVE_DIR` or `--output`, `archive` fell back on `DESTINATION` —
which, in the ssh transport, names a path **on the server**. The refusal
therefore announced
"output directory missing: /data/backup/ordi", a remote path presented as
local, and `push` looked for its archives in the same place.

Both commands now refuse, with the two keys to set:

    no archive directory: set ARCHIVE_DIR in the configuration or pass --output DIR
    — the archive is a local file, and in the ssh transport DESTINATION names a
    path on the server.

The archive is never written on the server: `tar` and `zstd` run here, and it is
this local file that `push` then sends via rclone. `push --archive FILE` remains
usable without an output directory — it has nothing to look for there. The
fallback to the destination remains in place in the `local` transport, where it
is a real path on this machine.

### `push` sends both trees, and finds the caller's remote

Two refusals for a single command. Without `--part`, `push` stopped on
"snapshot latest exists in both trees": a READ command was asking for the
arbitration that `archive`, `verify` and "delete backups" know how to make on
their own. It now sends one archive per tree (the tree without an archive is
named, without the other's upload being refused), and `--part` remains the
filter.

    INFO    uploading archive (system)    laptop-system-<id>.tar.zst → cloud:
    INFO    uploaded archive (system)     4.6 GiB · 38s
    INFO    uploading archive (data)      laptop-data-<id>.tar.zst → cloud:
    INFO    uploaded archive (data)       27.3 GiB · 3m12s

And under `sudo`, rclone read `/root/.config/rclone/rclone.conf`: the remote of
the user who ran the command was invisible, hence
"unknown rclone remote: cloud: (configured: )" for a remote that exists. That
user's file (`getent passwd "$SUDO_USER"`) is adopted only if the default file
does not know the requested remote, and never when `RCLONE_CONFIG` is already
set: an explicit variable wins.

The run log follows the archives, like `archive`'s
(`<host>-push-<timestamp>.log`), and rclone's `-v` output goes there instead
of breaking through the waiting line.

The `…tar.zst.sha256` checksum travels with its archive; if its upload fails, a
`[WARN] checksum not uploaded` says so — the `|| true` swallowed it, and the
remote copy ceased to be verifiable without anything signalling it.

### `archive` no longer fetches the snapshot back into `/tmp`

In the ssh transport, `archive` copied the snapshot into an `mktemp -d` before
passing it to `tar`. On a machine whose `/tmp` is a tmpfs, that copy lives in
memory: a system tree of several gigabytes saturated RAM, and the run died in
the middle of the transfer.

    rsync: [receiver] write failed on "/tmp/tmp.tFqVJ6sAhB/.../usr/lib/libnss_files.so.2":
    No space left on device (28)

The transit now lives **in the output directory**, next to the archive
(`.backupsystem-stage-<arbre>-<id>`): it is deleted at the end of the run, and
also on a `die` or a Ctrl-C. Before the first byte is copied, the free space
there is compared with the snapshot size (plus 10 % for block rounding); a
refusal names both numbers:

    not enough space in /mnt/archives to stage the system snapshot: 16.4 GiB needed, 4.9 GiB free.

When space suffices for the transit but not for both copies at once (the
transit disappears after `tar`, so only at the peak), a
`[WARN] tight space for the archive` line says so without refusing. And a dry
run no longer fetches anything at all: it used to transfer the snapshot for
nothing.

The block is in two columns, with a timer on the three silent steps — fetch,
`tar`, checksum:

    INFO    creating archive (system)              /mnt/archives/<host>-system-<id>.tar.zst
    INFO    snapshot fetched (system)              14.6 GiB · 03m12s
    INFO    archive created (system)               4.9 GiB · 05m41s

The run log follows the archives: it lived in `/tmp/backupsystem`, a tmpfs
cleared on reboot, so the only trace of a 27 GiB run disappeared at the very
moment one looks for it. It is now written next to the archive
(`<host>-archive-<timestamp>.log`); a dry run keeps its own in the volatile run
directory and writes nothing in the output directory.

The checksum carries the archive's NAME, not its absolute path: `sha256sum -c`
works from the directory containing both files, including after a copy
elsewhere. Same rule as the repository's `checksums.sha256`, itself relative.

### A timer run leaves a line in journalctl

`backup --quiet` and `prune --quiet` were silent **on screen and in the log**:
under `journalctl -u …`, a successful run and a run that did nothing looked
alike, and only the exit code distinguished a failure. Each silent run
therefore ends with a line — the only one `--quiet` does not cut; an
interactive run, for its part, already prints the summary block and does not
repeat it:

    backupsystemNG: backup 2026-11-26T18-08-37+0100 success: 676 478 files · 52.1 GiB · 03m04s
    backupsystemNG: prune (system): 2 snapshot deleted · 18.2 GiB recorded · 00m41s

Failure and the dry run have one too (`FAILED (code 4)`, `dry run, nothing
written`), and `prune` concludes even when retention deletes nothing.

### In the ssh transport, `SSH_PATH` is the only root

Two models coexisted: `DESTINATION` = local mount and `SSH_PATH` = server path,
with an empty `SSH_PATH` meaning "both paths are identical". That mode assumed a
local mount that the ssh transport no longer has.

From now on, in ssh, `SSH_PATH` is the only root and `DESTINATION` is ignored
(neither read nor validated); an empty `SSH_PATH` is refused:

    SSH_PATH is empty: with the ssh transport it names the destination
    (DESTINATION is ignored)

What is still checked at preflight: the server reaches that root and
`SSH_RSYNC_PATH` works there. The old check compared the inode of the two views
then wrote a token on one side to read it back from the other — there are no
longer two views, hence nothing left to compare.

`SSH_OPTS="-i /path/key"` is enough: `IdentitiesOnly`, `StrictHostKeyChecking`
and `UserKnownHostsFile` (deduced from the key's directory) are added by the
code, without ever overriding an option written by hand.

### `mountpoint`: a volume above is enough

`DESTINATION="/media/NAS/backup"` was refused when the volume is
`/media/NAS`: the rule required the destination **to be** the mount point, and a
repository in a subdirectory of the volume had no other way out than
`DEST_TRANSPORT=local` — that is, giving up the guarantee.

What is required now: a volume mounted at the destination or above it, and a
filesystem **other** than the system's (the UUID decides, a btrfs subvolume
being a mount point on the same disk). `doctor` applies the same rule and names
the volume found.

### `delete store`: the repository, without the configuration

    backupsystem delete store -c /etc/backupsystemNG/nfs.conf

deletes this host's tree and `.backupsystem/` (identity, lock, logs), after the
repository name has been retyped. The configuration file remains; `delete all`
remains the gesture that takes both. And `delete all` — or `delete config` —
now deletes only **its own** file: `exclude-system.txt`, `exclude-data.txt` and
`mail.conf` are shared by all the configurations in the directory.

### Log, trees and permissions

- a run's logs remain in the tree of their part; `delete logs` no longer asks
  for confirmation for an empty directory, and the exclusion record is written
  **per tree** (`system` no longer announces `data`'s entries);
- `snapshots/{system,data}` are in `2750 root:<log group>`: in 0700,
  no member of the group could reach `<id>/logs/backup.log`. A snapshot's
  contents remain closed, and the rsync pass corrects existing directories;
- `identity.json` is written in 640 (log group): a local `chmod 600` degraded
  it, and did not run over ssh — hence two modes for the same file depending on
  the transport.

### `delete` no longer picks the wrong target

`delete backups latest --part data` wiped the **entire** repository: the
positional reference was ignored, and "without `--snapshot`" means "the whole
repository". Three safeguards, now:

- `delete backups REF` reads the reference written after the command;
- an extra argument is a usage error;
- deletion of **all** snapshots is requested by its name —
  `delete backups all`, or `delete all` which also takes the logs and the
  configuration — and requires the repository name to be retyped. `--yes` does
  not cross that barrier: it is the only gesture in the program that cannot be
  undone.

### The server assistants label their errors

`lock already held: …`, `suspicious path: …`, `no file could be hashed …`
arrived bare in the middle of a console where every other line carries its
label: nothing said whether it was a run error, a warning, or a remark.
The three assistants (`bsng-lock`, `bsng-rmtree`, `bsng-verify`) now prefix
their failure messages with `[ERROR]`, and lose their program prefix — the
label says the severity, the text says what happened.

Messages that carry a value separate label and value with a TAB: the caller
renders them in the same two-column grid as its own lines, instead of copying a
raw sentence into the middle of aligned columns. A line without a tab (sudo
text, free-form message) passes through as is.

### zsh completion: a verb's options complete AFTER the verb

`backupsystem backup --go<TAB>` offered nothing, whereas
`backupsystem --go<TAB>` completed: the file read the verb in `words[2]`
**after** `_arguments`, which removes from `words` the word it has consumed.
The subparser therefore received `--go` as the verb name, found no block, and
zsh fell back on files. No verb was concerned — `verify --he` and
`restore --lay` neither. The verb is now read before the call, and case 80
checks completion by actually typing the keys.

### `backup --go-snapshot`

The backup can open onto itself: the shell starts in the snapshot that has just
been written, after the closing title and only if the run succeeded.
In the ssh transport the session is opened on the server (same key, same options
as the run), locally it is a `cd`. Without a terminal — a timer — the line says
that nothing opens, without changing the exit code.

The remote command goes out as ONE argument: ssh re-joins its own with spaces,
and a bare `&&` was interpreted by the server's shell outside the elevation.
The form retained also keeps the current directory, which the "login" variant
does not.

The session takes the **controlling terminal** (`/dev/tty`), not our file
descriptors: without it, the elevation has nothing to ask its password with and
the console stays on the server banner, with no hands. The lock, for its part,
is released before the opening: an exploration can last, the next timer must not
find it held.

### Two bash errors on a real run

A backup run of both families wrote to stderr, without failing for all that:

    cmd_backup.sh: line 205: 082 : value too great for base
    cmd_backup.sh: line 2840: system : unbound variable
    [WARN]  logs not copied to the repository

The written-file count was read at the first thousands separator
("1.082" in French, "1 082" with a space): the pattern kept only digits and
commas and returned "082", which bash then re-read as octal. The count now keeps
only digits, and the leading zero is stripped at the source: all callers handle
a decimal integer.

The second came from a `local -A` table (the reference snapshots) read from
ANOTHER function: a missing array becomes indexed again, and the bracket becomes
an arithmetic expression where the family — `system` — is a variable name. The
line was dead (the write classification reads rsync's indicators); it is removed
and the table is global, like `DEL_FILE`.

A run's log now writes `[INFO]` everywhere it said `[OK]`: on screen the colour
suffices to distinguish a success, but a log that mixes two vocabularies forces
you to know both to read it back.

Case 78 holds both: reading the count in three notations, and empty stderr on a
backup of both families.
### The server scripts speak English

`prepare-nas.sh` and the three helpers (`bsng-verify`, `bsng-rmtree`,
`bsng-lock`) printed their messages in French in the middle of an English
console — "up to date, unchanged", "updated", "path outside the allowed
root", "lock already held". Yet their errors surface on the same console as
the rest of the runs. All visible messages switch to English; comments stay in
French, as in `lib/`.

Test cases 47 and 49 follow (two assertions relied on the French text).

### `server-setup` no longer hides the password prompt

Installing the helpers goes through `ssh -t`: sudo asks for its password on the
remote terminal. The output passed through a filter that dropped the server's
banner lines (`/^#/d`) — and that filter kept the prompt
"[sudo] password for alice: " in its buffer, because it has **no newline**:
nothing was displayed, and the command hung waiting for input nobody could see.
Reproduced outside the tool: a producer that writes a prompt without a trailing
newline then waits, piped through `sed -u`, yields nothing while it is alive.

The filter is removed: the server banner is displayed, and the prompt with it.
A line warns before the session ("the server may print its banner, then asks
for the sudo password: type it here").

### `server-setup` compares the CONTENT of the helpers, not their presence

The server helpers (`bsng-verify`, `bsng-rmtree`, `bsng-lock`) evolve with the
tool, and `server-setup` only looked at the sudo rule: a helper installed months
earlier answered like a new one, and the command announced "nothing to do" —
outdated version included. Observed for real: the checksum helper did not know
how to report the covered volume, and nothing flagged it.

The rule says nothing about the file: `server-setup` now compares the SHA-256
checksums of the local copy and the installed copy (fetched back with
`sudo rsync`, the only privilege allowed — the helpers are `0700 root`, and a
`sha256sum` under the ssh identity answers "permission denied", which would
suggest everything is fine). It announces
`outdated on <host>: verify rmtree lock (the installed copy differs from …)`
before reinstalling. `--force` keeps its role: reinstall without arguing.
When the server cannot answer (no `sha256sum`, old ssh), it does not block:
presence is enough, as before.

### `verify`: one fetch-back, and the covered volume computed on the server

Same disease as `list`, measured: `verify` opened **17 ssh sessions for a single
snapshot** — the manifest was re-read four times (once per key: status, parts,
files, size), the checksums twice, and the covered volume required a full
listing of the tree (600,000 entries) to measure only two thousand of them.

- a **single fetch-back** (identity + one manifest per snapshot) feeds a
  manifest cache; no key opens its own session any more. The cache lives in
  FILES, not variables: an assignment made inside a command substitution
  (`text=$(…)`) never returns to the parent, and the existing text cache was
  therefore useless for `verify`'s reads;
- the covered volume is **reported by the server helper** (`COVERED=`), which
  already reads the files to hash them: two fewer sessions per snapshot. An
  older helper lacks that line, and `verify` then falls back to the local
  computation, bounded to the checksummed paths (`rsync --list-only --files-from`)
  instead of the whole tree;
- an **empty** checksum file is no longer confused with a checksum file: it
  means "no checksums", and `verify` refuses with both remedies instead of
  failing on `sha256sum -c`.

Resolving `latest` no longer costs anything: over ssh transport,
`repo_get_latest` always returns 1 (no readable link), and the fallback re-read
**one manifest per snapshot** — seven sessions, five seconds, before the
slightest check. The link of the fetched-back copy (or the most recent
`STARTED_UTC`) is cached per tree, and `snap_latest` consults it first.
Measured: 17 → 8 sessions for one snapshot, 40 → 24 for a walk over four.

`--health` mode no longer fetches the tree back before reading a sample from
it: the draw happens **inside the server helper** (action `sample`, which runs
as root) and only the retained names cross the network. Listing 600,000 entries
to keep a hundred transferred megabytes and left the command silent for several
seconds after the tree header — the five to eight seconds observed. Consequence:
the sample no longer contains symbolic links at all, and the "symlink(s) not
read" mention disappears.

Two bugs fixed in the process, observed for real: a `find` launched under the
ssh identity cannot read trees in `2700 root` ("permission denied"), hence
`cannot read the repository` and empty `unreadable:` lines; and the list was
drawn **even during integrity checking**, which has no need of it. The helper
draws the sample from `checksums.sha256` when that file exists: a hundred `stat`
calls instead of a walk over the tree's six hundred thousand entries on a USB
disk (thirty seconds of wait observed, for a hundred files read). It only walks
the tree for a snapshot without checksums. Its output is
"<size><TAB><path>" line by line — never a NUL: the client reads it through
a command substitution, which strips NULs, and all the lines stuck together
into one (rsync then looked for a file named "manifest.env418 titre…").

Two field observations are worth noting: `rsync 3.5.1-g04355d27` rejects
`--list-only` together with `--files-from` (usage error), which rules out asking
the server for just the list of retained files — hence the draw entrusted to
the helper; and an older helper does not know the `sample` action, it answers
with its usage text, and those lines went through as-is into `--files-from` —
rsync then looked for a file named "manifest.env418 titre…". The list is now
CHECKED (`<size><TAB><path>`) before use; if it does not pass, `verify`
falls back to the full listing, slow but correct.

`list`, `verify`, `doctor`, `prune` and `delete` are now framed by a start and
end title, like `backup` and `restore`: the version, the start timestamp, then
the arrival one after a blank line. These commands announced no frame at all,
and a run chained in a terminal could no longer be told apart from the previous
one. `--json` and `--quiet` are unchanged: `log_title` already filters them.

The rsync logs of snapshots are written **compressed** (`logs/rsync.log.gz`)
and compressed on the host before sending: measured on a real run of 600,000
files, 4.1 MiB become 190 KiB, and the network carries only a tenth.
`gzip -n` keeps the buffer reproducible — without it, the timestamp and the name
yield two different archives for identical content. The path announced in the
summary follows (`.gz`), and reading is done with `zcat`/`zgrep`.

The counts displayed carry their thousands separator everywhere: `plural()`
formats the number ("675,748 files written", "2,529 entries excluded") and
`verify`'s `check` line follows ("SHA-256 checksums: 2,529"). The formatter now
lives in `util.sh`, the low layer, since `plural` depends on it.

`list`'s STATUS column is now sized on content: a
`success_warnings (linkdest)` status was 28 characters and overflowed the 22
planned, shifting SIZE, PARTS and MARKER. The floor stays 22, so the header
keeps its place on a repository without warnings.

An entry of `DATA_PATHS` missing from the reference snapshot no longer adds
`--link-dest`: rsync had nothing to link, reported "link-dest arg does not
exist", recopied the tree and the run ended in `success_warnings` for a
perfectly normal case — the first backup of a new entry. The line now reads
`no reference for <entry> in <snapshot>: first backup of this entry`.

System backups now capture the `/home` DIRECTORY (empty, with its permissions
and owner) instead of excluding it entirely: the pattern is `/home/*`, not
`/home`. A system restored without `/home` is not FHS-compliant, and the first
command that needs it — `useradd -m`, `systemd-tmpfiles`, a service writing its
state — fails for a reason unrelated to the restore. The contents of `/home`
stay in the data family.

Leaving `chroot` no longer produces "unexpected failure (code 2)": the code was
that of the session just left (an `exit 2` typed inside it), and a non-zero
`return` at the dispatch level triggered the ERR trap. The session is now
closed with a warning when its code is not zero, and only 125, 126 and 127 —
the codes of `chroot(1)` itself — are treated as a tool failure.

Destructive confirmations display `[yes/NO]`: the default was already "no" on a
plain Enter, but the `[yes/no]` label suggested the opposite — on a repository
deletion, the question deserves to be read.

The "data written" volume of the summary is no longer read at the first
thousands separator: rsync separates according to the LOCALE (comma in English,
dot in French), and the extraction pattern only kept commas — `6.000.000` read
as "6", hence a summary at 6 B for six megabytes transferred.

`delete backups --snapshot REF` without `--part` now deletes the snapshot from
**both** trees instead of refusing: an identifier belongs to a RUN, and the
same run writes `system` and `data` under that identifier — demanding `--part`
forced two commands to undo a single run. A single confirmation names both
paths, `--dry-run` shows both deletions, and `latest` designates the last
snapshot of each tree (the same identifier on a normal repository). `--part`
still restricts to one tree.

`delete`'s dry run says what will REALLY be launched: on an ssh repository, the
remote path does not exist on the host and it is not a local `rm` that erases,
but the server helper running as root. It therefore displays
"on backup@host: sudo /usr/local/sbin/bsng-rmtree /srv/backups/…" instead of an
"rm -rf" on an absent path; over local transport, nothing changes.

`prune`'s summary distinguishes two figures: the **sum of recorded sizes** of
the deleted snapshots and the **free-space delta** of the destination disk.
`--link-dest` hard links mean blocks shared with a retained snapshot do not
disappear with the one being deleted: "145 GiB reclaimed" on a sum of
appearances announced a gain the disk never saw. When free space is not
readable, only the recorded figure remains.

A blank line now separates the two trees (policy, list, deletions, summary for
each), as `verify` separates its families.

Deleting a snapshot with `prune` no longer shows a throughput column: `rm`
writes nothing, and "0 B written · 0 B/s" next to a running timer reads like
progress stuck at zero. The timer alone says it is moving.

`doctor` gains a timer during the survey: its lines only go out at the end
(aligned width) and the survey opens several ssh sessions, hence several silent
seconds then everything at once. The work stays in the foreground — it fills
variables of the current shell — only a background drawer counts the seconds;
it stops by itself if the parent disappears, so that a `die` does not leave a
counter running on the terminal.

A stray blank line is removed in passing: the `pam_motd` banner (lines of `#`)
was filtered, but the EMPTY line following it was replayed as-is after the
progress line — it appeared between `family: system` and the block, in
`--health` mode only (where the sample fetch-back goes through the progress
line, hence through that filtering).

On screen, the wait is ANNOUNCED: the server-side checksum check (hashing
hundreds of megabytes on the NAS disk) and the sample fetch-back in `--health`
mode now run under a progress line (`checksums (system)`,
`readability sample (system)`). Without it, the command stayed silent for
several seconds between the tree header and its block.

A blank line separates the tree blocks (`family: system` then `family: data`)
and precedes the summary — the switch from one tree to the other is no longer
guessed from a mere header.

Measured on the bench, with 1 s of latency per session: 17 → 11 sessions for one
snapshot, 40 → 28 for an `all` walk over four snapshots (and 2 fewer per
snapshot once the helper is reinstalled).

In passing, a bug the bench caught before you did: the manifest cache pre-filled
from the REPOSITORY paths (local transport) was cleaned at the end of the run —
it deleted the repository's manifests. The cache now only pre-fills from the
fetched-back copy, and only the files it created are removed.

### `list`: a single session, and the size comes from the manifest

On a remote repository, displaying a single snapshot took several seconds: each
line's size was **re-measured** by an `rsync --list-only --stats` over the whole
tree (2.7 s measured on 209,000 files, so far more on a system tree), and the
other columns cost three more ssh sessions per line — one per field read from
the manifest, plus one per snapshot for the date ordering.

`list` now fetches **once** what it displays: an `rsync` with depth-bounded
filters brings back the repository identity, the `latest` link of each tree and
one `manifest.env` per snapshot, into a volatile directory. Everything else is
read from disk, and the identity is verified on that copy — with no extra
session. The filters are bounded (`/*/`, `/*/snapshots/*/*/manifest.env`): an
`--include='*/'` would descend into the 600,000 snapshot directories, a minute
per call.

The `SIZE` column displays `SIZE_BYTES`, the size measured by the backup and
already written to the manifest: no more tree walking to display a list, and the
figure is the one from the run summary. It excludes the snapshot's paperwork
(`manifest.env`, `checksums.sha256`, `meta/`), which is the useful definition —
and it agrees with `verify`'s total. An old manifest without the key displays
`-` instead of a wrong size.

A single wait step as well: the fetch-back, the identity check and the manifest
reads happen under the same timer (`reading the repository`). Separated, they
left a silence of several seconds between two progress lines. And the four mount
fields that identify the volume (`TARGET`, `UUID`, `SOURCE`, `FSTYPE`) arrive
from a single session instead of four: they come from the same table, and four
separate `findmnt` cost half the wait on a NAS. A remote `list` therefore opens
two sessions: that one, and the fetching `rsync` — no table line queries the
server any more.

### `--health` says why it read less than asked

`verify --health --sample 300` answered `files read: 254`. The count was right
but mute: two things reduce the sample, and neither was stated. Since symbolic
links are no longer read as files (they have no content of their own, and `cat`
followed their target), they are counted in the selection but not in the reads.
And the ssh fetch-back is bounded to 8 MiB per file and 32 MiB in total: a
sample of large files is cut short before the requested count.

The report now says it on the same line:
`files read: 254 of 300 asked · 46 symlink(s) not read`, with
`32 MiB budget reached` when the cap is what cut it. Help and README carry the
same precision.

### The part covered by checksums displayed "0 B"

In sample mode, `verify` sums the sizes of the files actually checksummed to
announce the checked part. The join crossed `checksums.sha256` — paths written
`./x` — with the repository listing — paths `x`: no line matched, and the line
announced `0 B of 36.3 GiB (0.0 %)`, which reads like a broken repository. Both
sides are normalized; the line now says `covering 512.0 MiB of 36.3 GiB
(1.4 %)`. A real but tiny coverage is written `<0.1 %` rather than `0.0 %`, and
a genuine zero announces `covered volume not measurable` instead of a bare
`0 B`.

### `verify --snapshot all`: the whole repository, in one go

`verify` only answered about a named snapshot (`latest`, an identifier, a
prefix). The question one asks after a disk alert, or before trusting a restore,
is the opposite: "does the whole thing hold up?".

`--snapshot all` therefore walks every snapshot — both trees, or the one named by
`--part` — from the most recent to the oldest, and closes on a quantified
summary: `verify all 12 snapshots · 11 verified, 1 failed · 3m12s`. Three
decisions support this:

- a snapshot without checksums is **named and skipped** instead of stopping the
  walk (code 4 reserved for the single-snapshot case): otherwise the first
  snapshot predating `--checksums` would make the command unusable on a
  repository with history;
- a snapshot genuinely failing **does not stop** the next ones — the walk goes
  to the end, the summary separates them, and the code stays 10;
- `--json` renders **a single document** (one entry per snapshot, plus `count`,
  `verified`, `failed`, `skipped`, `errors`), instead of a sequence of objects
  that nothing can re-read.

A single wait step as well: the fetch-back, the identity check and the manifest
reads happen under the SAME timer (`reading the repository`). Separated, they
left a silence of several seconds between two progress lines. And the four mount
fields that identify the volume (`TARGET`, `UUID`, `SOURCE`, `FSTYPE`) arrive
from a single session instead of four: they come from the same table, and four
separate `findmnt` cost half the wait on a NAS. A remote `list` therefore opens
two sessions: that one, and the fetching `rsync`.

The walk's exit code goes through `exit`, not `return`: a non-zero return from a
function triggers the entry point's ERR trap, which announced "unexpected
failure (code 10)" and exited 1 — code 10 was masked by its own report.
### `verify --health` no longer mistakes symlinks for unreadable files

On a real system tree, `verify --health` reported ten unreadable files out of a
hundred sampled: `usr/lib/libmm-glib.so`,
`etc/ssl/certs/vTrus_ECC_Root_CA.pem`, icons, `git-fetch-pack`… All of them were
**symlinks**. Over ssh transport the sample is fetched back and then read with
`cat`, which follows the link: as soon as the target is not in the sample (or
lives outside the snapshot, like an absolute link), the healthy link looked
unreadable. The local branch did not see them (`find -type f`) — both paths now
sample the same thing: files to read. Verified on five links of the live system,
then on the bench (case 48): an absolute link, an outgoing link and a relative
link in the backed-up tree, zero failures.

### Integrity no longer depends on the server locale

`checksums.sha256` was checked without `LC_ALL=C`, both in the server wizard
and in the local branch. Under a French locale, `sha256sum` writes
`motd : ÉCHEC` instead of `motd: FAILED`: the filter no longer kept the line,
and the diagnostic shrank to an exit code — the faulty file was no longer
named. Both paths now force `LC_ALL=C`, and the local branch also captures
`sha256sum`'s error output (a `2>&1` placed **after** the command substitution
captured nothing: the lines went to the console). Case 49 exercises the wizard
under `fr_FR.UTF-8` when the machine has one.

### `list` says what it is waiting for

On a remote repository, `list` checks the repository identity then reads one
manifest per snapshot to sort them: one round trip per identifier (0.17 s
measured to the NAS), hence several seconds without a single line before the
table header. The wait now happens under a single progress line
(`reading the repository`), with the timer alone — nothing is flowing, a
throughput column would have nothing to say. The line only exists on a
terminal: redirected output or `--json` remains the table alone, without a
single escape byte.

What the read found is then displayed, before the table: snapshot count,
breakdown by tree and read duration —
`2 (system 1, data 1) · 3s`. The total was nowhere: you had to count the table
rows to know how many snapshots the repository held.

The table gains a first `NUM` column (1 to N, in the order displayed):
designating a row no longer requires copying a 24-character identifier. The
identifier column announces itself as `SNAPSHOT ID`, which is what it contains.

### The checksum sample hashed nothing at all

In `random` mode (the configuration default), the summary reported
`0 files (sample, computed on the server)`: the sample came out **empty**.
The cause is a seemingly harmless line:

    ((size > cap)) && continue

When the condition is false — that is, for every file under the cap, hence
always — the expression returns 1, and under `set -e` that 1 ended the selection
loop at the first file. No name was kept, none was hashed, and nothing
signalled it. The `full` mode of `--checksums`, for its part, did not go through
this loop: hence normal counts in one place and zero in the other.

Replaced by `if ((…)); then …; fi`, in the server helper as in the local
branch. Verified: 3 MiB budget → 4 files hashed, full read → 21.

### Deletions are read as root, with the permitted tool

The tree comparison for `changes.txt.gz` ran `cd` under the ssh identity: the
trees are 2700 root, so `bash: line 1: cd: … Permission denied`, twice
per tree, in plain text on the console. The only root read allowed by the
server's sudoers is `sudo rsync`: the listing is now done with
`--list-only -r`, like the size measurement. Measured on your data snapshot:
339,085 names in 4 s, without a single byte of data fetched.

### Checksum computation finally has its progress line

It appeared mute for two stacked reasons, and either one was enough:

- `ui_spin_capture` was called inside a command substitution
  (`hout=$(ui_spin_capture …)`). The computation's output was captured — but the
  progress line is displayed on that same output, so it went into the variable
  instead of the terminal. The function now writes the result into a file passed
  as an argument, and is no longer ever called inside a substitution;
- the local branch redirected the progress line itself
  (`ui_run_with_spinner … >"${tmp}"`), with the same effect.

On a full `--checksums` (600,000 files, 53 GiB read on the NAS disk), the
screen thus stayed frozen after the last metadata line while the server was
hashing. The timer is alone on the line: the step only writes a list of a few
hundred bytes, “48 B written · 0 B/s” taught nothing.

### Each tree says what was touched

A snapshot did not say which files had changed: the summary gave a count, the
rsync log its statistics, and nothing named the files. `logs/changes.txt.gz`
now does, one line per file:

    + etc/neuf.conf        created
    ~ etc/vieux.conf       modified
    - usr/a                deleted

Directories are excluded. `+` and `~` come from the rsync counter (which now
carries `%i %n`, hence the name); `-` can NOT come from rsync: each snapshot is
built with `--link-dest` into a fresh folder, so rsync never has anything to
delete. The list of deletions comes from the comparison between the previous
tree and the new one, done on the repository — no name crosses the network.

Measured cost on 200,000 files: 91 ms to walk and sort both trees, 63 ms to
compress (5.7 MiB → 531 KiB). An initial run that touches everything produces a
few MiB per tree; subsequent ones, a few KiB.

### Metadata state their result, and take their time

The two parts did not announce the same thing: `system metadata backup
backup@…:/tmp/backupsystem/meta` — a staging directory, which no longer exists
after the run — then `data metadata 1 tree recorded (TREES=1, COLLECTED=ok)`,
internal counters. And when they finally came to look alike, the units still
differed: “records” on one side, “tree” on the other. They now say the same
thing, in the same order and with the same units — the trees described — named,
not just counted —, files written, volume:

    [INFO] system metadata backup   1 tree (/) · 31 files · 126.7 KiB · 3s
    [INFO] data metadata backup     1 tree (/home/alice) · 2 files · 221 B · 0s

with the mechanics of transfers: the timer during collection, then the summary.
No separate `— running` line — it duplicated the announcement made by the timer
— and the timer is alone on the line: collection has no throughput that would
mean anything. The resume path goes to the log
(`system metadata stored at host:path`), and a partial collection becomes an
explicit `WARN` instead of a `COLLECTED=partial` drowned in the line.

Metadata size was measured on the repository path while collection writes into
a local folder: over ssh it was 0, and the `metadata` line of the recap
disappeared without saying anything.

### `sha256sum` has no parallelism, `xargs` does

`sha256sum` (coreutils 9.12) is strictly single-threaded: no
`--jobs`/`--threads` option, a single core, one file at a time. The helper
chained `xargs -0 -r sha256sum`, hence a single process. It now runs
`xargs -0 -P 0 -n 200` (one process per core, 200 files per batch) and re-sorts
the output, the arrival order no longer being that of the names. Measured:
1 GiB hashed in 515 ms on one core here; the gain is real on trees full of small
files, nil when the disk dictates.

### `--checksums` imposes a full read, and says so

The flag does not “request” checksums: it forces the most expensive mode, even
when `CHECKSUMS=random`. The help says so, and the run announces it before
starting:

    [INFO] checksums    full read — forced by --checksums (config says random)

### Interruption: the signal finally reaches the child

A `Ctrl-C` during checksum computation did not return control: the child of the
progress line is launched in the background, and bash sets `SIGINT` to
“ignored” for these processes — the `ssh`, hence the server-side computation,
kept going while the script waited. The progress line now relays the signal: it
kills the child, gives its trap back to the caller, then re-sends the signal to
itself. Measured: exit in 1.3 s, partial snapshot deleted, logs kept.

The cleanup that follows (logs then deletion of the tree) is announced, with
what it takes to force the stop — bash does not regain control in the middle of
a blocked `rsync`.

### The run directory follows the log group

`/tmp/backupsystem` was created in `0700 root:root`, and the progress file in
`0600`: even with `LOG_GROUP=logbkp` set, a member of the group could neither
traverse the directory nor read the file. The displayed line said
`sudo tail -f …`, which masked the problem without solving it.

From now on, when `LOG_GROUP` is declared:

- the run directory is in `2710 root:logbkp` (traversable by the group,
  invisible to others, setgid so that created files inherit the group);
- the volatile files — run log, rsync log, progress, entry counter, exclusion
  record — are in `0640 root:logbkp`;
- the announced follow command only adds `sudo` if the user is not a member of
  the group.

Without `LOG_GROUP`, nothing changes: `0700` / `0600`.

### Logs belong to their part, once only

A two-tree run wrote the same four files (`backup.log`, `rsync.log`,
`progress.txt`, `exclusions.txt`) into `snapshots/system/<id>/logs/` AND into
`snapshots/data/<id>/logs/`, and additionally kept a full copy in
`<repository>/.backupsystem/logs/`. For a 14 MiB rsync log, that made three copies of
the same information.

From now on:

- no more copies at the repository level (except a failed run: its trees are
  deleted, a trace is needed — this is the only case where
  `.backupsystem/logs/` is still used);
- each tree only receives ITS part: `rsync.log` and `backup.log` are cut at the
  part boundaries (byte positions), `progress.txt` at its time boundaries
  (exclusive upper bound, otherwise the first line of the other part fell into
  both), `exclusions.txt` was already per part.

The recap therefore announces a `log (system)` and a `log (data)` instead of a
single path.

### The files column stays silent until one is finished

`0 files done · 0/s` throughout a backup of large files: the counter only sees a
file once it is FINISHED (rsync's itemized log writes it at that moment), and on
a transfer of several GiB in a single file it stays at zero — a zero that reads
as a freeze while throughput is fine.

The column is therefore no longer written until a file is finished: the line
shows volume and throughput, which do advance, and the count appears with the
first finished file (`12 files done · 1/s`). In `logs/progress.txt`, the empty
column is written `-`.

### Docker volumes are backed up by default

The shipped exclusion list hides `/var/lib/docker/*` — image layers rebuild with
a `docker pull`. But `/var/lib/docker/volumes` contains the DATA of containers,
which no image rebuilds: a volume was thus silently missing from all backups.

The rule is in the list, like the others, and in the syntax rsync already
understands (`+` = inclusion):

    + /var/lib/docker/volumes/***
    /var/lib/docker/*

Order does everything: rsync applies these rules top to bottom and keeps the
first that decides, so the inclusion must precede the exclusion. No
configuration key was added — a backup decision is read in the list. A personal
list must receive the line (measured: without it, the volume is not copied);
`init` does not rewrite an existing file.

### The snapshot summary no longer confuses “zero” with “not measured”

`files 600 576 · apparent size 53.0 GiB · data written 2.9 KiB`: the ratio
between the two figures reads as a broken measurement. On that run it was — the
user had restarted the repository from scratch, hence `system reference
none`, hence everything had been transferred. Both figures came from rsync's
statistics, which had not arrived in the log.

Three states, now distinguished:

- statistics present and zero files → `no file written`, a measurement;
- statistics present and N files → `N files written`;
- statistics absent → `count unavailable (no rsync statistics)` and, in the
  summary, `data written  unknown (rsync statistics missing from the log)`.

A derisory amount against the apparent size remains explained when it is
measured: `(nothing new: every file was already in the repository)` at zero, or
`(deduplicated: …)` below 1 %. This qualifier can no longer mask a missing
measurement.

And `duration` is written as everywhere else: `21m52s`, no `1312s` to convert
in your head.

### Each checksum record names its tree

Two identical `SHA-256 checksums` lines followed one another — one per part,
system then data — and nothing said which was which: one could read a
duplicate. The label now carries the tree, `SHA-256 checksums (system)` /
`(data)`, like the exclusion records. The three messages of this step
(progress line, log, summary) are qualified the same way.

### The files counter says that it counts FINISHED files

`0 files · 0/s | 3.49 GiB written · 99.7 MiB/s`: during the transfer of a large
file, the counter showed zero while GiB were flowing. It was not wrong — rsync
only signals a file in its itemized log once it is FINISHED — but it read as a
freeze.

Both places that display it (progress line and `logs/progress.txt`) now say
`N files done · N/s`, in the singular `1 file done`. The fixed column widths
follow (+5 characters).

### Metadata hug their transfer

An empty line separated the exclusion record from the transfer and the metadata
record. Metadata are IN the snapshot: it is the same step of the run, and the
empty line made one read two operations where there is only one.

### The server banner no longer comes out in the middle of the run

On a real ssh backup, the `pam_motd` motd (the paragraph “You are
entering into a secured area…”) appeared in the middle of the output, right
after the creation of `meta/system`. Cause: the staging deposit
(`repo_put_tree`) and the fetching of a tree (`repo_fetch_tree`) ran
`rsync` on the ssh channel **without holding back the remote error output** —
each connection carries the banner — whereas `repo_put`, for its part, already
filtered it. Both now go through `_repo_rsync_quiet`, which keeps the error text
(the banner starts with `#`, so it sorts out).

Same family, fixed along the way: `--stderr=errors` on the restore rsyncs (their
log has no business containing the banner) and `dest_rsh_quiet` for sending the
`server-setup` wizards, where the banner arrived just before the password
prompt.

With `--progress`, rsync's progress goes to STANDARD output, the banner to the
ERROR one: the `tee` of `--progress` mode merged the two and displayed it
full-screen, in the middle of a restore's progress. Only standard output now
goes through `tee`; error output joins the run log, where it stays harmless.
Measured along the way: `--stderr=errors` does NOT hold back this banner — it is
written on the ssh channel by `pam_motd` before rsync starts, so it is not one
of its messages and it cannot filter it.
### Metadata surveys go to the log, not to the screen

`file capabilities 13 binaries`, `mise tools (root) 31 tools`, `npm packages
(root) 4 packages`, `flatpak (system) 7 applications`, `environment (alice)
PATH, 23 completion directories`, `systemd timers (alice) 13 units enabled`:
these lines describe FILES of the snapshot, not events of the run, and they
were crowding the output of an ordinary backup.

They are now written to the log in every case and only come back to the
screen with `--verbose`. What stays on the console: destination, transport,
references, exclusion lists, discarded artefacts, the part summaries and the
snapshot recap.

### A part's summary counts what rsync says it transferred

`system backup of / — no file written · 05m26s` on a run that had written
30 GiB. The count came from the item log (`--log-file-format=%i`): when that
log stays empty — observed over ssh on a backup of `/` — the summary announced
"no file written", that is, the opposite of the truth, and invited you not to
read the rest.

The count now comes from rsync's statistics
(`Number of regular files transferred:`), always written at the end of the
transfer, and only falls back to the item log when they are missing. Read by
offset slice, as before: the log is shared by the parts of a run.

### The announced follow command is runnable

A real run (`sudo backupsystem backup`) displayed
`progress  tail -f /tmp/backupsystem/<id>.progress`. The run directory is
private (700, root:logbkp): pasted as is, the command returned
"Permission denied" on the user's screen, and they are the only one reading
it. The line now carries the `sudo` they will really have to type — and
nothing more when the run is not privileged (`progress_follow_cmd`, checked
on the three cases: root via sudo, root without sudo, normal user).

### The announced throughput is the transfer's, not double

On a real ssh backup, the progress line announced twice the throughput
measured on the machine. The counter read `/proc/<pid>/io` and **summed** the
process tree: a file byte is written there twice (rsync into the pipe, then
ssh over the network), and locally `copy_file_range` is counted on both read
and write — measured on this machine, a local rsync of 512 MiB gave 997 MiB
counted.

The counter now measures each process once and keeps the **maximum** of the
tree, preferring `write_bytes` (bytes that reached storage, hence the
repository's disk) and falling back to `wchar` when there is no local write
(remote repository). Verified: throttled local rsync, 261 MiB counted for 268
written; the sum of the tree announced 530.

Reading `/proc/<pid>/io` has also become fork-free (no more `awk` per process
per second) and no longer leaks `No such file or directory` when a process
dies between two measurements.

### The filesystem type is named where it is mentioned

"server filesystem: /dev/sdb1 on /srv/backups" promised the filesystem and
gave only a device and a mount point. `findmnt` is now also queried for
`FSTYPE` (server side as well as locally), and the type is named in the three
places where the word appears: the run line ("ext4 on /dev/sdb1 (mounted on
/srv/backups)"), the `init` recap and the `filesystem` lines of `doctor`.

### Trace lines follow the grid of the context block

`server filesystem`, `free space`, `collecting system/data metadata` were
phrases: the value started after a label whose length decided the column,
whereas the `INFO` lines of the same block share a fixed column. Two helpers
put them on the same grid — `log_debug_row` (trace) and `ui_dry_row`
(simulation plan), label `DEBUG` included: 7 + 1 + 48 + 1, so the value starts
at column 58 in both label styles.

Both end summaries follow the same grid: `dry run finished` / `no file written
(snapshot …)` and `snapshot created` / `<id>`, in green like `ui_ok`, with the
log keeping its `OK` level.

### The transport opens the context block

`destination /srv/backups/ordi` did not say that an ssh run does not write
there, but on the server's disk: the word alone left you looking for a local
mount. The first line is now the transport, with the mode DECLARED by the
configuration in the label and its target as value — `transport (ssh)` /
`backup@nas.lan`, `transport (mountpoint)` or `transport (local)` / the mount
point. The `destination` follows and carries only the path, without repeating
it twice.

The end title is also written in simulation: a run that announces `start` says
where it stops, even when it writes nothing.

### A run no longer says twice what it does

Four duplicates in a single output, all reproduced on a
`--verbose backup --dry-run` over ssh transport:

- the rsync command appeared twice per part: `log_debug` then `ui_dry` printed
  the same line under `--verbose --dry-run`;
- "unwritable log" came out once per part. Over ssh the log path is not the
  client's, and the parts run in a subshell (spinner) where a locally set flag
  does not propagate up: the probe now happens once per run, and the subshell
  receives the decision. A simulation writes nothing and no longer has any
  warning at all;
- "server filesystem" came out twice, one of them BEFORE the run title: the
  function that checks the fingerprint is called twice, it now stays quiet and
  the preflight is the one that speaks, once;
- "collecting system metadata into /meta": in simulation the staging directory
  does not exist yet, so the line announced a root path. It now names the
  repository path, like the data part.

### The shipped exclusion lists speak English like the rest

`exclude-system.txt` and `exclude-data.txt` are shipped documents, read by the
user just like `backupsystemNG.conf`: their comments had stayed in French while
everything else in the interface is in English. Translated, patterns unchanged
(45 and 27 entries, checked one by one against the previous version).

### The simulation label says what it is

The `--dry-run` lines came out as `[DRY]`. They now display as `[DEBUG]`, the
same label width as `[INFO]` and `[ERROR]` (7 columns, so no column moves), and
the run log follows in the same format.

`--verbose` loses its `[DBG]` in the process: two labels for the same idea read
like a leftover. The trace therefore carries `[DEBUG]` too, and both take the
colour of `[INFO]` — it is a plan or a trace, not a warning, and the original
yellow made it pass for an alert.

### A single label form per output, and no more raw bash message

`init` read the configuration AFTER depositing its files: the lines
"keeping existing" and "file created" thus came out with the default label, and
everything else with the configuration's. With `UI_TAG_STYLE="bracket"`, a
single output displayed `INFO    keeping existing` then `[INFO]  identity
created`. The configuration is now read before the first message (tolerant
read: `init` must be able to run on an absent or broken configuration, strict
validation coming after).

In ssh transport, a `--dry-run` also let a bash message leak — "core.sh: line
N: … No such file or directory" — because the log write probe tested
`>>file` before `2>/dev/null`: bash reports the redirection failure before
having applied the error redirection. Order fixed, and the "unwritable log"
warning now displays only once per path (it appeared once per part).

### The help holds its columns, and colours itself on a terminal

`backupsystem help` was a hand-padded block of text. "server-setup", 12
characters in a 12-wide field, had only ONE space before its description: the
column fell one notch further than the others, and the option blocks drifted
by the same notch. Padding is now computed (`_help`), and a test case measures
the output — each block with a single description column, the longest line
included.

The help now colours itself too: titles in bold, command names and flags in
bold blue, descriptions dimmed. None of this outside a terminal: `--no-color`,
`NO_COLOR`, `TERM=dumb` and a pipe give the same text as before, without a
single sequence — that is the test case that verifies it, pty included. The
codes are placed AROUND the already padded name, otherwise they would count in
bytes in the width and shift the column on a terminal.

### A French manual page, and the English page tidied

`backupsystem.fr.1` says the same thing as `backupsystem.1`, the English page
being the reference for both. `make install` drops it into
`share/man/fr/man1/` — the form man-db resolves (`--locale=fr`); the suffix
`backupsystem.fr.1` in `man1/` is ignored by `man`, verified.

Along the way, three defects in the English page: the `restore` options
(`--layout`, `--layout-map`) were listed as COMMANDS, between `verify` and
`chroot`; the TRANSPORT section still announced that `DESTINATION` is
mandatory over ssh, whereas it can be empty and `SSH_PATH` names the server
view; and `server-setup` was missing from the list of commands.

### `server-setup` also repairs the log group

`LOG_GROUP` names a group that must exist on BOTH machines: on the host, the
configuration refuses it (3) as long as it is missing; on the server, it is the
root rsync that sets it on the repository files, and an unknown name fails
there silently ("Unknown --groupmap name on receiver", code 0) — the access
promised then never arrived, without a word. `server-setup` now creates it on
both sides before installing anything, and confirms its existence at the end.
Along the way, two defects in the command: `--apply`, the documented form, was
refused in usage (2); and `sudo <cmd1> && <cmd2>` only gave root to the first
command, so `prepare-nas.sh` (which requires root) did not run — the
installation now lives in a single `sudo sh -c`.

In local and mountpoint transport, the group had no creator: `server-setup`
only applies to ssh, and `init` stopped on "unknown group" referring to a
manual `groupadd` that no output gave. `init` now creates it — it already runs
as root — announces the creation in `--dry-run`, and gives the exact command
(`sudo groupadd …`) if it fails.

The shipped default becomes `LOG_GROUP="logbkp"` (the template as well as the
code default); an empty value restores the original behaviour, `root:root
600`. An unknown group is still refused (3), but the message now names the
remedy: "as root, 'backupsystem init' creates it; otherwise: sudo groupadd …".

### In ssh transport, the logs return to the group

`LOG_GROUP` did nothing in ssh transport. The repository directories there
were created by `rsync --chmod=D700`, without group or setgid bit, hence
`root:root 700`; and `log_share` is a local `chgrp`, which found no path on
this side of the transport. A log shipped as `640 root:<group>` thus remained
unreachable: the file was readable, the directory was not. The server's rsync
now sets group and setgid on the meta, log and snapshot directories (2750), the
files deposited by `repo_put` (identity, manifests) move to 640, and the
per-family trees stay closed (700): the log group has no business in the data.

### The report names what is not covered under /home

`doctor` announced "/home is excluded … nothing backs up /home" as soon as
`DATA_PATHS` did not cover `/home` **itself** — including when the single
account was (`DATA_ROOT=/home/alice`, `DATA_PATHS="."`). A false alert on a
correct configuration, and the habit of ignoring it. The report now lists the
entries actually not covered, and stays quiet when there are none.

### The counter says what really flows

In ssh transport, the progress displayed "links" — the fallback planned for
when nothing flows — while a 40 MB/s stream was leaving the machine. The
counter read `write_bytes` of `/proc/<pid>/io`, which only counts bytes sent to
the **storage layer**: the ssh client writes nothing to a disk, it writes into
a socket. Measured: `wchar` grew by 5 MB/s while `write_bytes` stayed at 0. The
counter now reads `wchar`, which counts all bytes passed to `write(2)`, pipes
and sockets included.

### The report says which view it is talking about

`doctor` displayed `destination /srv/backups/ordi` in ssh transport: a SERVER
path, presented as a local path. One went looking for a mount that has no
reason to exist. The labels now distinguish `destination · server (ssh)`,
`destination · local`, and the case where `DESTINATION` copies `SSH_PATH` — a
warning that states the rule instead of suggesting a failure. An unreachable
server gives "existence not checked", plus "missing".

### `server-setup`: preparing the server without leaving the client

The three ssh transport helpers (`bsng-verify`, `bsng-rmtree`, `bsng-lock`)
could only be installed through an `scp` then a `sudo` on the server. One
command now does it from the host: `backupsystem server-setup` describes,
`--apply` transfers the four files over ssh, runs `prepare-nas.sh --apply` with
a SINGLE sudo password, then verifies each helper by querying sudoers — without
assuming.

It does not run by itself on the first `doctor`: the helpers require root, and
the server's sudoers only authorises already installed binaries. The initial
installation therefore asks for human input, once.

### `doctor` no longer confuses an installed helper with an absent one

The probe ran the helper without argument: `bsng-verify` refuses an empty call,
so a correctly installed binary came out in error and `CHECKSUMS` was declared
impossible over ssh. The probe now asks sudoers (`sudo -n -l <path>`), which is
the real question — and not `test -x`, useless on a `0700 root:root` file that
the ssh user has no right to execute.

### A captured message no longer rewrites the line displaying it

`doctor` displayed "  ERROR] ssh transport" instead of "[ERROR] ssh transport".
It was neither the terminal nor the font: ssh's error message contains a
CARRIAGE RETURN, and a CR sends the cursor back to column 0 — the end of the
message rewrote itself over the start of the line, label included. All captured
text now goes through `ui_one_line`: CR, newline, tab, control characters and
ANSI sequences removed before display.

### A value with an unclosed quote is refused

`SSH_OPTS="… -o StrictHostKeyChecking=yes""   # e.g. "-i …"` has one quote too
many: the comment was swallowed into the value, and the `#` it contains became
an **argument** to ssh — "ssh: Could not resolve hostname #", whereas `config
check` declared the file valid. The line is now refused and named by its
number, which brings the diagnosis back to a quote.

Along the way, `config_split_line` exposes its result as a global instead of
writing it: an empty value (`ARCHIVE_DIR=""`) disappeared in the command
substitution and passed for an invalid line.

### Two families, two snapshots, schema 3

`full` becomes `system`, `specific` becomes `data`, and `meta` ceases to be a
part: it is always recorded. A run without `--only` writes **two** snapshots
under the same identifier, `snapshots/system/<id>` and `snapshots/data/<id>`,
each with its `latest`, its `manifest.env` and its `meta/`. This is the direct
consequence of two distinct retentions: a single policy cannot serve a system
of several tens of gigabytes and data that change every day.

- `--only` now only accepts `system` and `data`; `--only all` is a usage error
  that names the replacement (omitting it).
- `--part` chooses the tree on read: `system`, `data`, or `all` for both.
  Without `--part`, the restore processes both trees, and `--to` is then
  refused (two targets); `verify` verifies both.
- A `data` restore without `--to` or `--in-place` goes into `RESTORE_DIR_DATA`
  — an image, never the live tree. The root recorded in `meta/root.conf` says
  where the relative paths come from, not where to put them back: `--in-place`
  returns the original path, `--to` chooses freely (and, on a target that
  already carries a restored system, puts the data back under its absolute
  path).
- Renamed keys: `SOURCES`→`DATA_PATHS`, `EXCLUDE_FULL`→`EXCLUDE_SYSTEM`,
  `EXCLUDE_SPECIFIC`→`EXCLUDE_DATA`, `RSYNC_ARGS_FULL`→`RSYNC_ARGS_SYSTEM`,
  `RSYNC_ARGS_SPECIFIC`→`RSYNC_ARGS_DATA`, `BACKUP_FULL`→`BACKUP_SYSTEM`,
  `RESTORE_DIR_ROOT`→`RESTORE_DIR_SYSTEM`,
  `RESTORE_DIR_SPECIFIC`→`RESTORE_DIR_DATA`, and `BACKUP_DATA` appears.
  `FULL_SOURCE` (always `/`) and `BACKUP_METADATA` (the survey is mandatory)
  disappear. A configuration file carrying an old name is **refused** naming
  the new one — never silently ignored.
- `latest` and pruning are **per tree**, `list` displays the family, `archive`
  prefixes the name with it, and `delete --snapshot REF` deletes the single
  snapshot requested (it erased the whole repository).
### Per-family retention and scheduling

`KEEP_LAST`/`KEEP_DAILY`/`KEEP_WEEKLY`/`KEEP_MONTHLY` become
`KEEP_SYSTEM_*` (2/0/4/6) and `KEEP_DATA_*` (3/7/4/6). A configuration that
still carries an old name is refused, naming the pair of replacements;
the `--keep-last` options and their kind are refused likewise in favour of
`--keep-system-*` / `--keep-data-*`.

- `prune` does one pass **per tree**, with that tree's policy, its list ordered
  by `STARTED_UTC` and its own `latest` repaired. A data snapshot cannot be
  deleted because a system snapshot took its place in the plan, nor the
  reverse.
- `prune --only FAMILY` limits pruning to one tree; without `--only`, both
  passes happen. `prune --dry-run` shows both plans without touching anything.
- `schedule` installs **four** units, one pair per family:
  `backupsystem-backup-system`, `backupsystem-backup-data`,
  `backupsystem-prune-system`, `backupsystem-prune-data`. Each service carries
  `--only <family>`. The calendars come from `SCHEDULE_SYSTEM_CALENDAR`
  (default `Sun *-*-* 03:00:00`), `SCHEDULE_DATA_CALENDAR`
  (`*-*-* 02:00:00`), `PRUNE_SYSTEM_CALENDAR` (`Mon *-*-* 04:00:00`) and
  `PRUNE_DATA_CALENDAR` (`*-*-* 04:30:00`).
- A disabled family (`BACKUP_SYSTEM=false` / `BACKUP_DATA=false`) gets no
  backup unit, and the installation says so; its pruning unit stays installed,
  since existing snapshots keep a policy. `schedule remove` removes all four
  units.

### /home outside the system, `DATA_ROOT` and coverage

The system part **always** excludes `/home` entirely and every entry of
`DATA_PATHS`, through anchored patterns (`--exclude=/home`). A data root
outside `/home` therefore drops out too, and nothing is copied twice.

- `DATA_ROOT` (new key, default `/home`): **absolute** root of the data trees.
  Refused if it is `/` or does not exist.
- `DATA_PATHS` (default `.`): entries **relative** to `DATA_ROOT`, separated by
  spaces; `.` designates the root. The `./` prefix and the trailing `/` are
  optional (`alice`, `./alice`, `alice/`: same tree). Refused, naming the
  entry: absolute path, `..`, nonexistent entry, entry that leaves `DATA_ROOT`
  once links are resolved, two entries one of which contains the other. A space
  in a directory name is refused, saying so. `DATA_PATHS=""` is an error, not
  "no data".
- The snapshot files each tree under its relative path
  (`snapshots/data/<id>/data/<rel>`) and records its root in
  `meta/root.conf`; restore deduces its destination from it (`--to` still takes
  precedence) and refuses to guess when this file is missing.
- `WARN_UNCOVERED_HOME` (default `true`): the accounts of `/home` that neither
  the system nor the data family covers are named, one line per account, never
  fatal; `--only system` names `/home` and each entry in one block.

### Two-stage restore

`restore --part data --to DIR` recognises a restored system root (it carries
`etc/` and `usr/`) and returns the data to its absolute path in that root; the
directory is created as needed, since the restored system has no `/home` by
construction. On a target without a system, `--to` remains literal.

### Migration

Snapshots from an earlier generation are refused on open (restore, verify,
archive) but remain listable and deletable: a repository written by a previous
version must be cleanable with the new tool.

### Lock: remote, and `--break-lock`

Under `ssh` transport, the lock is no longer a local `flock` but a directory
created by the server (`bsng-lock`, atomic `mkdir`): a flock does not survive a
short ssh. A directory, however, is not released when the run dies, so taking it
over is decided rather than deduced — automatic only when the holder is this
machine and its pid has disappeared, refused otherwise with the host, the pid
and the time.

`--break-lock` clears a lock left by an interrupted run; the error message says
when to use it. `prepare-nas.sh` installs `bsng-lock` and its sudo rule.

### Destination transport: three modes

`DEST_TRANSPORT` used to be `local` or `ssh`, and `local` mixed two very
different situations: an attached disk, and a network mount. It now takes three
values:

- `mountpoint` (default): `DESTINATION` must be a mount point, checked before
  the lock. A missing NAS is refused instead of writing into the empty directory
  left on the root disk.
- `local`: a path of this system, mounted or not; warning if the destination is
  on the root filesystem.
- `ssh`: unchanged.

`--allow-local` and `BSNG_ALLOW_LOCAL` disappear: choosing `local` **is** the
explicit admission, and `init --transport MODE` records it with the destination.
A `DEST_TRANSPORT=local` whose destination is a mount point is converted once
into `mountpoint` (same behaviour, plus the guard).

### Fixes from the 20/11 audit

- `delete config` no longer empties the configuration directory: it removes the
  tool's files and refuses a system directory (`--config /etc/foo.conf` emptied
  `/etc`).
- `--quiet` keeps its promise: all informative lines (`ui_info`, `ui_ok`,
  `ui_warn`, `ui_step`, `ui_dry`, `ui_row`) respect it; errors remain visible on
  standard error.
- `doctor` diagnoses an invalid configuration instead of dying with code 3
  (`ctx_load soft`).
- `config set` validates the value before writing it: `DESTINATION=/` and
  `NICENESS=99` are refused instead of breaking the next run.
- `restore` reduces `-A`/`-X` according to the target: no more code 23 on
  NFS/CIFS/vfat.
- `restore --part specific --to` refuses several sources (mixed trees).
- ssh transport: inode comparison has a fallback by content token, for sub-tree
  exports where the numbers differ by construction.
- The directory for volatile files is checked (owner, link): a
  `/tmp/backupsystem` pre-created by another account no longer diverts root's
  writes.
- `prepare-nas.sh` validates the temporary sudoers file before installing it.
- `snap_resolve` checks the shape of the identifier (`--snapshot ../../..`
  refused), `prune` repoints `latest` via `snap_latest`, a deletion that fails
  no longer kills the loop, `verify` accounts for the code of `sha256sum`,
  `list parts` measures on the server side.
- Tests: separate run directory (`…/backupsystem-test`) and private `TMPDIR` per
  pass — `18_spinner` no longer depends on the state of the machine.
- Gate: `lib/*.sh`, `share/bin`, `share/nas` are linted (shellcheck does not
  report the diagnostics of sourced files). The NAS scripts are linted with no
  style concession (`prepare-nas.sh` rewritten for SC2312); for `lib/`,
  SC2312/SC2249/SC2016 remain tolerated and say so.
- `run_cmd` probes the log before routing output there: a repository that
  disappears during a transfer no longer kills the run with code 1
  (`_safe_rm_tree` of `delete backups` protected the same way). The class "a
  repository that disappears kills the run" is closed.
- **Failure email**: a failed run now sends an alert (subject
  "— FAILURE", code, message, last 40 lines of the log). Until now only the
  end of a successful run went out: under a timer, a failure warned nobody.
  Sending is shared by both messages (`_send_mail`).
- `init --destination` asks for confirmation when it would change the
  destination of an existing repository (`--yes` for scripts).
- `make uninstall` removes `bsng-mail` (it stayed in `$(BINDIR)`).
- Concurrency: `_dest_other_runs` compares the configuration argument exactly,
  plus by substring — `bsng.conf` no longer captured `bsng.conf.bak` or a
  backup path that contained the same text.
- `bsng-mail`: TLS certificate **verified** (`starttls()` without a context
  meant `CERT_NONE`), implicit TLS when `tls_starttls off`, authentication
  refused without TLS (an account without `tls on` sent the credentials in the
  clear on port 25), `passwordeval` preferred over `password`, warning if the
  account file is readable by others.
- `prepare-nas.sh` finds `bsng-rmtree.sh` in the installation
  (`share/backupsystemNG/nas/`) instead of requiring a copy in HOME.
- Docs: `EXCLUDE_SIZES` (no size measured by default), destination of the
  server scripts, `MAIL_COMMAND` syntax in the template, end-of-line comments
  (accepted, contrary to what the template said).
- Test cases 36 and 37: failure alert, confirmation of `init --destination`,
  `make uninstall`, and hardening of `bsng-mail`.
- `make dist` names the archive with the version; `clean` removes it.
- Gate: `tests/vm/**` is linted too (`ls | grep` replaced by `find`, SC2250
  alone tolerated) — no script of the repository left outside the gate.
- GitHub Actions CI: lint + suite, plus the exact condition of the audit (a
  `/tmp/backupsystem` owned by root, mode 700, created before the tests),
  rendering of the man page and a `make install` / `uninstall` round trip in a
  throwaway prefix.
- Test case 35 extended: refusal of a system directory, `--snapshot` prefix,
  `latest` resolving to a folder after a run, restore options according to the
  target's filesystem (vfat, NFS 4.1/4.2, ext4).


### Renames

- `EXCLUDE_HOME` → `EXCLUDE_SPECIFIC`, and `exclude-home.txt` →
  `exclude-specific.txt`: the part is called "specific" and covers the trees of
  `SOURCES`, which are not necessarily under `/home` (`/srv`, `/opt`). The old
  key is still read as an alias, and `init` takes over the content of the old
  file under the new name — patterns added by hand are preserved.

First version of `backupsystemNG`, a complete rewrite of `backupsystem`.

### Changes

- A part's summary counts the files **written**, not the lines of the progress
  log: the ~17 rsync statistics lines (`--stats`) were counted as entries, and
  the word "entries" suggested the number of entries in the source ("322
  entries" for a run that had written only a few hundred files). The counter
  filters transfer lines (`>f`), and a part where everything was already linked
  announces "no file written".
- `meta/shell/<account>.env`: PATH, zsh `fpath` and **effective** `ZDOTDIR` of
  each account, captured by launching a `zsh -lic` under that account (so its rc
  files are read), bounded to 10 s. `ZDOTDIR` is the real location of the
  configuration files — `~/.zshrc` may not exist, dotfiles put it elsewhere. The
  file is sourceable in zsh; if the capture fails or exceeds the delay, it says
  so and gives the PATH computed by the tool (same directories as the package
  survey).
- `system_users` now keeps only root and uids ≥ 1000 with a real login shell:
  `git` (uid 963, `/usr/bin/git-shell`) and service accounts have neither
  session nor environment to inventory. The filter also applies to crontabs and
  `systemd --user` timers.
- `_pkg_as_user` is a probe: a missing tool, an impossible `runuser` or an
  account without rights return 0 with no output. With `pipefail`, the
  producer's failure brought down the pipeline and the ERR trap reported
  "sort -u" (code 1) for a mere account without the tool.
- The survey of tools outside pacman is done **per account**: one file
  `meta/packages/<tool>-<account>.list` (`mise-alice.list`,
  `npm-root.list`…) for `mise`, `npm`, `cargo`, `rustup`, `pipx`, `pip` and
  `flatpak`, with the reconstruction command at the top. Each survey is run
  **under that account**, from its home, with its `HOME`, its
  `XDG_CONFIG_HOME` and a `PATH` that includes `~/.local/bin`, `~/.cargo/bin`
  and the mise shims. Previously it inherited the run's environment: `mise`
  walks up the parents of the current directory to find
  `.config/mise/config.toml`, so it listed the tools of whoever had launched the
  backup — or none, from a timer. `flatpak` is split by scope:
  `flatpak-system.list` once (system applications, common to all),
  `flatpak-<account>.list` only for the account's user applications —
  `flatpak list` without `--user` copied the same system applications N times.
- Under ssh transport, the server banner (PAM's motd) no longer appears on the
  console. It is written to the standard error of every connection: the
  transfers dumped it into the rsync log (harmless noise), and log delivery —
  six rsyncs at the end of the run — repeated it six times after the summary.
  The standard error of the delivery is retained and only shown on failure,
  filtered of banner lines (`#…`) so that the real cause stays readable.
- A part's summary line carries the cause, not the command: "partial rights
  (ATTR_FAILURES_FATAL disabled)", "partial transfer (unreadable files or
  extended attributes refused)", "files vanished during the copy: <basenames>".
  The warning "rsync … : partial transfer" that doubled this line on the
  console disappears; the log keeps the full version, with the source, the
  destination and the **full paths** of the vanished files (the basename does
  not allow finding them, but it fits on one line on screen).
- The real terminal width is read before `COLUMNS`, which may be inherited
  from a parent shell and no longer match the window: with a value that is too
  large, wrapping was skipped and the terminal cut the long values hard, instead
  of wrapping them under the values column.
- A run's logs — run log, rsync log, progress, exclusion survey, and the
  restore log — are written **locally** (`/tmp/backupsystem/`, tmpfs) during the
  whole transfer, then delivered to the repository at the end, on failure or on
  `Ctrl+C`, with an activity indicator (a few megabytes on a slow network). On a
  NAS, every line written during the transfer was a network operation competing
  with rsync; the rsync log produces tens of thousands of them. If delivery
  fails, the message gives the local path that was kept.
- `Ctrl+C` and `SIGTERM` interrupt cleanly: the progress line is erased, the
  snapshot in progress is deleted, the lock released, and the run exits with
  code 9 (cancelled) — with no failure email. Previously the shell exited on
  the spot: no message, and the snapshot directory remained until the next run,
  which cleaned it silently as after a crash. A service stop (`systemctl stop`)
  follows the same path, so a stopped timer no longer leaves residue either.
- The exclusion survey no longer claims to measure when nothing is measured:
  with `EXCLUDE_SIZES=false` (the default), the line says "N entries skipped"
  and nothing more — no more "0 B" or "N unmeasured entries", which suggested a
  measurement. The file `logs/exclusions.txt` then lists all the names, without
  an "unmeasured" section (it only makes sense if something was measured).
- The survey of the specific part no longer re-reads that of the full part: it
  runs in a subshell (the tracking launches it in the background), so its update
  of the counter of lines read was lost and it started again from the beginning
  of the rsync log. It recounted the exclusions of `full`, recopied them into
  its own section of the file, and passed to `du` paths absent from its root —
  hence the size survey failing, and thus "0 B". The counter is now anchored in
  the parent process after each survey.
- Apparent size and written data. The "apparent size" is now the same in both
  transports: `du --apparent-size` locally (it displayed the allocated blocks
  under that name), "total size is" from the server rsync over ssh. The summary
  adds the bytes **actually written** by rsync (sum of the `Literal data` of the
  parts): on a repository deduplicated by `--link-dest`, that is the cost of the
  run — a snapshot of 47.8 GiB apparent may have written only a few tens of
  megabytes. A "metadata" line measures the `meta` part separately: it does not
  write through rsync (packages, crontabs, services, capabilities), so it
  appeared nowhere and suggested that the run had written almost nothing. The
  "files" line likewise separates data files from metadata — `423 022 (+ 512
  metadata)` — the two adding up to give the manifest total.
- The start and end titles of a run are in bold + colour. No character is
  added: outside a TTY or with `--no-color`, the line remains exactly the
  previous text, and the log (which goes through `_log_file`) never receives an
  escape.
- The context block announces the transport in both cases: `ssh
  (host:path)` instead of only `host:path`, which did not say which transport it
  was, and locally `mount point (/mnt/…)` — or `local (/)` when the destination
  is on the root filesystem. An empty line separates the title from the block.
- A warning code is explained. The summary gives the meaning of the code
  (`23`, `24`, `linkdest`, `partial`) instead of only the number, and names the
  rsync log that carries rsync's exact line (`file has vanished: "…"`,
  `rsync warning: … (code 24)`). These two pieces of information also enter the
  run log, which previously received only the raw warning. The vanished files
  (code 24) are named by their **full path**: the basename alone did not allow
  finding them.
- Snapshot identifiers in local time: `2026-11-18T18-07-54+0100` instead of
  `2026-11-18T17-07-54Z`. The identifier names the snapshot folder, its logs and
  the progress file; in UTC it had to be converted in one's head on every read.
  The offset is preserved: chronological order holds, and the two 02:30 passes
  on the night of the time change remain two distinct snapshots.
  `STARTED_UTC`/`FINISHED_UTC` of the manifest do not move (they are data, not
  display) and the identifiers already created in `Z` remain accepted — no
  snapshot is renamed.

### Additions

- `DEST_TRANSPORT` (`local` | `ssh`): the data can be written by an rsync that
  runs on the server, instead of going through the mount. Attributes are then
  set by the server's local system calls — no more NFS identity layer, so `-A`
  and `-X` usable and `chown`/`chgrp` reliable — and the per-file cost of small
  files disappears. The local mount remains necessary for the manifests, logs,
  lock and `latest`; a token written locally then read back over ssh verifies
  that the two views designate the same tree before the first byte.

- `ATTR_FAILURES_FATAL` (default `true`): a refusal of ownership by the
  destination (`chown`/`chgrp` in `EINVAL`, the case of an NFS export that does
  not accept numeric identifiers) is no longer classified "snapshot consistent
  at best". A snapshot that does not return the rights does not restore a system
  that boots: the run fails (`EX_BACKUP`), the snapshot is deleted and the
  message names the number of entries refused. rsync's code 23 does not
  distinguish the two causes — the log does, and it is now the log that decides.
  Measured on a real run: 30 594 `chgrp` and 39 865 `chown` refused, published
  in `success_warnings` before this fix.

- Parallel deletion of trees (`rm_tree`, `lib/util.sh`): an `rm -rf` on a
  network repository costs two round trips **per entry** (attribute read then
  `UNLINK`) and NFS does not delete in bulk, so an interrupted snapshot of
  100 000 files froze the start of the next run for several minutes. Eight
  `xargs -0 -P 8` streams in flight, `-depth` so as never to remove a directory
  before its content, sequential fallback if `xargs` is missing, refusal of `/`
  and of the empty path. Applied to the four sites: interrupted snapshot, backup
  failure, `prune`, `delete`/`delete part`.
- Agreed and named messages: no more "(s)" in the output — a `plural` helper
  handles agreement (0 and 1 in the singular, irregular plurals like "logs"),
  and the line for build artefacts **names** the skipped directories
  (`2 directories — code/app/target, code/lib/target`) instead of counting them,
  because a count does not say what is left out of the backup.
- `LOG_GROUP` key: the logs move to the requested group in `640` and the log
  directory in `2750` (setgid, so the files created afterwards inherit the
  group), including the copies deposited in the snapshot and the progress file.
  Members of the group read a run without being root. Empty by default: nothing
  changes (`600`, owner of the run). A nonexistent group is refused at
  validation (`config check` → 3) rather than producing a `chgrp` that fails
  silently.

- `FULL_SOURCE` ⊃ `SOURCES` overlap: the code now computes
  `--exclude=/<relative path>/*` for the full part instead of leaving the user
  to keep a `/home/*` line in `exclude-full.txt` (it has disappeared from the
  template; an existing line remains without effect, it doubles an exclusion
  already set). The exclusion applies **always**: a full snapshot never contains
  a tree already covered by a specific part, which makes its content
  predictable. A `backup --only full` therefore saves nothing of these trees —
  the run now says so (warning + `WARNINGS=` in the manifest), instead of doing
  it silently like the static line. The manifest carries
  `FULL_EXCLUDES=specific` and `restore --part full` warns that the part is
  complementary.
- `-a` (archive), `--delete`, `--numeric-ids` and `--stats` are now set by the
  code, no longer by the configuration: `RSYNC_ARGS_*` carries only the
  additional options. Leaving `-a` to the user guaranteed the trap — a value
  without it makes rsync fail immediately (`--delete does not work without
  --recursive`), and that is exactly what broke a real configuration. Existing
  values that still contain `-a` remain valid (harmless duplicate).
- `LOG_GROUP` also covers `manifest.env` and `manifest.json`: they carry the
  status, the parts and the warning codes of the run, and remained in 600 while
  the log of the same snapshot was readable in 640. The data (`full/`,
  `specific/`) remain private: sharing the logs is not sharing the backup.
- File capabilities: the survey now covers the workstation's binaries
  (`~/.local/bin`, `~/bin`, visible directories of each account) and the paths
  listed in the new key `CAP_ROOTS`, with exclusion of container image layers
  and caches. Measured cost: 0.1 s for 16 directories against more than 120 s
  for an interrupted `getcap -r /`.
- SELinux: `meta/selinux/status.txt` (mode, policy version) and
  `meta/selinux/semanage.txt` (local rules: fcontext, booleans, ports) are
  surveyed when the system is labelled. File labels are not archived: the policy
  recomputes them. On restore, `restorecon` is called back, and run if
  `SELINUX_RELABEL="true"`; the local rules are named but never imported
  automatically. A restore of the `full` part into a system root entrusts
  relabelling to the target: the `.autorelabel` marker is placed there, but only
  if the source was labelled, the target is not the running system and it
  carries `selinux-autorelabel.service` — an inert marker would be false hope.
- `-X` is no longer requested when it cannot succeed: the negotiated NFS
  version is read on the mount (`vers=`) and, below 4.2, `-X` is removed — named
  attributes only exist in 4.2 (RFC 8276), so v3 and 4.0/4.1 paid a round trip
  per file for an `EOPNOTSUPP`. Same removal on vfat, exfat, sshfs and rclone.
  The log names the type, the version and the reason.
- `-A` (POSIX ACL) disappears from the default options (`-aHXS`): on a desktop
  workstation there is nothing to copy (0 entries with ACL measured on `/home`,
  `/etc`, `/srv`, `/opt`, `/var`), and on a network destination the refusal is
  structural — NFS transports its own ACL model, never the POSIX ones — so each
  file paid a round trip for an `EOPNOTSUPP` and rsync exited with code 23.
  Whoever really has ACLs and a local destination can put `A` back; the code
  then removes it on its own if the destination is network, logging it.
- Survey of packages outside pacman in `meta/packages/`, with the reconstruction
  command at the top of each file: `mise.list` (mise configurations ask for
  "latest", so no version is written there — this survey is the only trace),
  `npm.list`, `cargo.list`, `rustup.list`, `pip.list`, `pipx.list` when they
  carry something. A `README` ranks the managers by reproducibility
  (pipx/pip/npm, pacman, rustup, then cargo/go which recompile). `restore` names
  this survey.
### Fixes (VM campaign)

- An unwritable log no longer kills the backup: on 18/11, a Wi-Fi outage
  unmounted the NAS during a run, the `<id>.log` file vanished under the
  process, the append returned `ENOENT` and `set -e` interrupted a 1 h 35
  transfer ("unexpected failure, line 88"). `log_*` now warns once on stderr
  then continues without a file (journald keeps the trace), and `run_cmd`
  probes its log before redirecting — otherwise the return code became bash's
  instead of the command's.
- A repository that disappears mid-transfer is announced as such: rsync
  exiting with 23, the run would have passed for a success with warnings on an
  empty snapshot. `dest_assert_written` checks the folder before writing the
  manifest and exits with code 5 with "the repository disappeared during the
  backup".

- File capabilities (`setcap`): they cannot be stored on an NFS repository
  (`security.capability` refused, code 23), and the archive lost them too —
  `tar` was launched without `--xattrs`. The `meta` block now records the list
  (`capabilities.txt`, walk bounded to binary directories: `getcap -r /` did not
  finish in 5 minutes, against 0 s bounded), `restore` replays it automatically
  on the restored tree (`setcap`, paths prefixed with `--to`,
  `--no-capabilities` to skip it), and the archive is created with
  `--acls --xattrs`.
- rsync's code 23 now announces itself for what it is — a partial transfer —
  and no longer as a failure: `run_cmd` received the output as `[ERR ]` before
  `_rsync_part` requalified it as a warning, hence two contradictory messages
  for the same event. `RUN_CMD_EXPECTED_RC` accepts a list of codes (`23,24`),
  and the backup adds a summary line ("file capabilities refused by the
  repository: N file(s)") instead of leaving a thousand rsync lines in the log.
- Table columns (`doctor`, `config show`) are aligned on the number of
  **characters**, not bytes: `printf '%-28s'` pads in bytes, so an accented
  label ("dépendances") shifted its column by one notch per accent.
  `display_width`/`ui_pad`/`ui_fit` replace that padding, and the progress file
  properly truncates labels that are too long.
- System snapshots (`/.snapshots/<n>/snapshot`, snapper/btrfs) are no longer
  backed up: each one is a complete copy of the root, so `backup` copied the
  system N times — observed for real on a 5.6 GB run caught in
  `/.snapshots/25/snapshot/usr/bin` at the same time as `/usr/bin`. The
  `exclude-full.txt` template excludes them and `doctor` warns if the line is
  missing.
- `prune` deletes orphan logs (`<id>.log`, `<id>.rsync.log`) whose snapshot no
  longer exists: they accumulated indefinitely on the backup disk, one file per
  run.
- The source path passed to rsync no longer carries a doubled slash:
  `FULL_SOURCE="/"` produced `//` (visible in the `--dry-run` rsync log). No
  effect on Linux, but POSIX reserves `//` for an interpretation by the system,
  and the log became misleading. A `FULL_SOURCE` ending in "/" was doubled in
  the same way.
- `init` now validates the destination **before** writing the configuration:
  `init --destination /` exited with code 3 but had already recorded
  `DESTINATION="/"`, and `doctor`, `list`, `backup` then failed in `EX_CONFIG`,
  including after a reboot.
- `init` refuses a destination placed on a virtual filesystem (`proc`, `sysfs`,
  `devtmpfs`, `cgroup`, `debugfs`…): `--destination /dev` was accepted and made
  the configuration unusable.
- `push` without `rclone` returns code **7** (archive/cloud) announced by the
  help, and not 3.
- A stale-key warning (`ARCHIVE_COMPRESS`) goes to stderr and only once per
  execution: `doctor --json` and `list --json` previously emitted a `[WARN]`
  prefix on stdout (invalid JSON), and `doctor` — which loads the configuration
  twice — displayed the same warning twice.
- VM harness (`tests/vm/`): full campaign in a Debian 13 arm64, two boots,
  markers per command.

### Design

- Logs and progress timestamped in **local time with offset**
  (`2026-11-18T02:39:18+01:00`): these lines are read by eye, a UTC time forces
  conversion in one's head. Snapshot identifiers and the manifest's
  `STARTED_UTC`/`FINISHED_UTC` fields stay in UTC — they are data, and the
  lexicographic order of the identifiers depends on it.
- Exclusion record (`LOG_EXCLUSIONS`, default `true`): `backup` passes
  `--debug=FILTER1` to rsync and turns its "hiding …" lines into a
  `logs/exclusions.txt` in the snapshot (size of each entry, sorted) plus a
  numeric summary in the log. The cost is bounded: rsync writes one line per
  hidden entry, hence per pruned directory — measured on a full /home, 137
  lines — never one per file.
- Progress file (`/tmp/backupsystem/<id>.progress`, tmpfs, erased on reboot)
  written every 5 s during each transfer: timestamp, label, bytes written (read
  in `/proc/<pid>/io` of the rsync sub-tree) and instantaneous rate. It lives
  outside the repository — on a NAS every line written during the transfer
  costs a network operation — and is copied into the snapshot
  (`logs/progress.txt`) only at the end. Viewable with `tail -f`, including for
  a timer run.
- Two-column output for everything that is label + value: exclusions per part,
  build artifacts, file capabilities, mise/npm/cargo tools, systemd timers,
  SELinux rules, refused capabilities, fingerprints, removed `-A`/`-X`, and the
  warnings that carry a path or a count (interrupted snapshot, unwritable log,
  `--link-dest` reference not found, incomplete deletion). Exclusion lists are
  announced per part (`(full)`, `(specific)`): a single line suggested they were
  common. A whole sentence remains a sentence. The label column goes to 48
  characters so the longest fits without being truncated; the exclusion detail
  (`logs/exclusions.txt`) leaves the line and stays in the log.
- Activity indicator during transfers (`ui_run_with_spinner`): a line prefixed
  with the `[INFO]` tag to stay aligned with the rest of the output, which
  advances once per second with the number of entries, the written volume, the
  rate and the duration, in fixed widths so it does not tremble. No animated
  glyph: the line already moves through its values and its timer, and redrawing
  ten times per second to spin a frame added nothing.
  It is erased in `--quiet`, `--json`, `--progress`, outside a TTY (cron,
  systemd, redirected output) and on `TERM=dumb` — a log or a pager must never
  receive a carriage return.
- Default exclusions widened to caches: the `exclude-full.txt` and
  `exclude-home.txt` templates now cover any folder named `…cache`/`…Cache`/`…CACHE`
  (`GPUCache`, `Code Cache`, `ShaderCache`, `shadercache`, `startupCache`, `_cacache`,
  `sccache`…), the joined variants (`Cache_Data`, `CacheStorage`, `CachedData`,
  `cache2`), thumbnails, trash folders (`.Trash-*`) and recreatable dependency
  repositories (`.cargo/registry/`, `go/pkg/mod/`), with `~/.cargo/bin` still
  backed up. Build artifacts are excluded by **marker** and not by name:
  `backup` only skips `target/` carrying a `CACHEDIR.TAG` (those cargo creates),
  any `target/` remains backed up. Installed runtimes
  (`~/.rustup/toolchains/`, `~/.local/share/mise/installs/`) are delivered as
  commented lines: excluding a runtime is a choice, not a given — a machine
  restored offline needs it. `init` does not rewrite an existing file: an
  installation already in place must pick up the templates.
- New key `EXCLUDE_BUILD_DIRS` (default `true`): it controls the exclusion of
  build directories marked `CACHEDIR.TAG`. At `false`, the backup no longer
  excludes anything by itself and picks up the `target/` again; a non-boolean
  value exits with code 3 instead of disabling the setting silently.
- Rootless Podman/Buildah image layers
  (`~/.local/share/containers/storage/overlay/`) excluded: re-downloadable with
  `podman pull`. `volumes/` (data) and `db.sql` (their index) remain backed up —
  a blanket exclusion would have silently lost the volumes on the day there were
  any.
- Backups by **snapshots** (`--link-dest`) instead of an overwritten mirror:
  history preserved, deletion limited to the current snapshot during the backup.
- Tree `<destination>/<host>/snapshots/<id>/{full,specific,meta,logs}`.
- `KEY=VALUE` configuration **without `source`/`eval`**, validated by schema.
- Separate modules (`lib/`), single entry point, `make install` installation.
- Subcommand interface (`backup`, `restore`, `list`, `prune`, `archive`,
  `push`, `delete`, `doctor`, `config`).
- Scheduling by **generated systemd timers** (`schedule`), at system-level
  root: no more crontab to maintain nor unit file to copy.
- Gum TUI (`tui`) with Nerd Font glyphs and a Scheduling menu, ASCII fallback.

### Robustness

- Filesystem fingerprint recorded by `init` (UUID, mount point, device) and
  re-checked on every execution: no more silent write on a missing mount or a
  different disk.
- `init --allow-local` to explicitly assume a local backup on `/`,
  `init --reinit` to move a repository to another disk.
- Free space check **before** any write.
- `verify`: structural check, sample read, or full SHA-256 fingerprints
  (opt-in `--checksums`), exit code 10 on failure.
- `flock` lock: no more concurrent executions.
- Missing sources: run failure, no deletion (the previous version erased the
  existing specific backup).
- Documented exit codes; no more systematic `exit 0`.
- `--dry-run` genuinely without side effects.
- Non-interactive: confirmations refused without `--yes` (no more loops on
  `stdin` in cron).
- No predictable temporary file in `/tmp`; logs in the repository.
- Deletions confined to their root, verified with `realpath`.
- Restore fixed: paths consistent with the snapshot tree.

### Functions carried over from 1.4.x

- Full, specific (now multi-source) and additional backup
  (crontabs, packages, systemd services, processes, disks).
- `tar.zst` archive, rclone upload, optional email, exclusion lists.
- Full / specific / additional restore.

### Removed

- Home-made progress indicator and `tail -f` (they broke cron mode).
- `-W` option (script self-deletion).
- rsyncd daemon mode (incomplete; prefer a mount or SSH).
- Temporary files in `/tmp`.
- Restore's `--delete` option (explicitly refused; deletion during the backup
  remains limited to the current snapshot).
- Old CLI aliases (`-D/-k/-K/-B/-d/-S/-E/-R/-C/-H/-a/-A/-W`): breaking change,
  legacy scripts must be migrated to the modern commands
  (`delete`, `restore --part all`, `backup --only`, `archive`, `push`).
- `ARCHIVE_COMPRESS` configuration key: the archiver is pinned to
  `zstd -T0 -10`; a stale key still present is ignored with a warning, without
  failure, and is never used.

### Fixes

- Archive: single pinned archiver (`zstd -T0 -10`) to remove any injection
  through the configuration; `.tar.zst` extension always consistent.
- Restore: `--delete` is no longer accepted; restore never deletes files.
- Backup/retention: three-level statuses (`success`,
  `success_warnings` for rsync 23/24, `failed`) with `WARNINGS` and
  `WARNING_CODES` in the manifest; only healthy snapshots are retainable,
  pruning refuses to leave no healthy snapshot and warns if only
  `success_warnings` remain.
- Help and documentation: removal of the old CLI equivalences and an
  unknown-option message pointing to the migration.

### Internal audit (before first use)

- configuration: end-of-line comments accepted, quoted `#` preserved,
  `config set` no longer corrupts backslashes and refuses quotes, duplicates
  and trailing slashes normalized in `SOURCES`;
- validators: size overflow (`999999E`), non-numeric `--keep-*`/`--sample`,
  empty `--only`, archive compressor limited to a known list;
- restore: `--only` reserved for `--part full`, `--source` for `specific`,
  `..` components refused without blocking `a..b`, source name collisions
  detected, `--mkdir` inactive in `--dry-run`;
- archives: output forbidden in the snapshot tree (realpath);
- interrupted snapshots: not listed and cleaned up on the next backup, lock
  held;
- permissions: repository, snapshots and logs in 700;
- `delete restore` refuses system paths, `delete config` works even with a
  broken configuration;
- outputs: errors on stderr, pure `--json` on stdout, silent `--quiet`;
- exit codes: `config check` (3) and `doctor` (4) were no longer overwritten
  in 1 by the ERR trap; test cases added;
- `--progress` forwards the progress to rsync during backup.

### Planned

- Automatic sample restore after `verify`.
- Man page and PKGBUILD.
