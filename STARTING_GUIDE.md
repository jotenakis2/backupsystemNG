# Starting guide
    sudo make install

1. Initialize (once). Default = mounted volume; `--transport local` for a plain
   directory; over ssh set `DEST_TRANSPORT="ssh"`, `SSH_HOST`, `SSH_PATH` (required).

       sudo backupsystem init --destination /mnt/backup
       sudo backupsystem doctor && sudo backupsystem backup --dry-run

2. Run: `sudo backupsystem backup` (both trees; `--only system|data` for one).
3. Look: `list`, `list files --snapshot latest --part system`, `verify` (`--health`: readability).
4. Restore into a directory, never over the running system:

       sudo backupsystem restore --part system --to /mnt/target
       sudo backupsystem chroot --to /mnt/target

5. Automate: `schedule` (systemd timers, retention through `prune`).
6. Start over: `delete backups REF` · `delete store` (repo, config kept) ·
   `delete all` (everything; type its name).
Reference: `man backupsystem`, `README.md`.
