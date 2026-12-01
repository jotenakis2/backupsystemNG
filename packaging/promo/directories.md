# Annuaires et textes prêts à coller

Trois annuaires qui apparaissent dans les comparaisons, et le texte commun. Tous
demandent un compte : ce sont des formulaires, pas des API — d'où ce fichier
plutôt qu'un script.

## Les trois formulaires

| Site | Où | Ce qu'il demande |
|---|---|---|
| [alternativeto.net](https://alternativeto.net/manage/add-app/) | Add app | nom, site, licence, catégories, description courte |
| [libhunt.com](https://www.libhunt.com/) | Submit (lien GitHub suffit) | rien d'autre, il lit le dépôt |
| [selfh.st/apps](https://selfh.st/apps/) | Submit | formulaire court, vérifient la licence |

Catégories à cocher : *Backup & Sync* / *System & Utilities*, jamais
« Self-hosted » seul (ce n'est pas un service web).

## Description courte (EN, 160 caractères max)

> Backs up the whole system and the data paths through rsync snapshots: plain
> file trees, no repository format, restorable with bare rsync.

## Description courte (FR)

> Sauvegarde le système entier et les chemins de données par snapshots rsync :
> des arbres de fichiers ordinaires, restaurables avec rsync nu.

## Paragraphe moyen (EN) — pour les annuaires qui en veulent un

> backupsystemNG takes snapshots of a Linux machine with rsync and hard links:
> the result is an ordinary directory tree, not a repository. Any file can be
> read with `cat`, copied out with `cp`, and a whole system can be restored with
> `rsync -aHAX` without the tool being installed. Beyond files, it records what
> makes a restore possible — file capabilities, SELinux labels, package lists,
> LVM volume metadata, the storage stack each mountpoint sat on — and writes a
> `RESTORE.md` into every snapshot that says what to do before booting.
> No daemon, no database, no proprietary format.

## Le pitch en une phrase, pour un titre

> Backups that are still readable when the backup tool is gone.

## Ce qu'il ne faut pas écrire

- « Le meilleur », « plus rapide que restic/borg » : non mesuré, et faux sur le
  débit.
- « Alternative à Timeshift » : ce n'est pas le même objet (Timeshift ne prend
  que `/`, sans métadonnées de restauration).
- « Zéro configuration » : il y a un `init`, un `fstab` à relire, et
  `RESTORE.md` à suivre. Le dire fait perdre les gens au pire moment.
