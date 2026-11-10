# Journal des modifications

## 2.0.0 — non publiée

Première version de `backupsystemNG`, réécriture complète de `backupsystem`.

### Conception

- Sauvegardes par **snapshots** (`--link-dest`) au lieu d'un miroir écrasé :
  historique conservé, `--delete` non destructeur.
- Arborescence `<destination>/<hôte>/snapshots/<id>/{full,specific,meta,logs}`.
- Configuration `KEY=VALUE` **sans `source`/`eval`**, validée par schéma.
- Modules séparés (`lib/`), point d'entrée unique, installation `make install`.
- Interface en sous-commandes (`backup`, `restore`, `list`, `prune`, `archive`,
  `push`, `delete`, `doctor`, `config`).
- Planification par **timers systemd générés** (`schedule`), en system-level
  root : plus de crontab à maintenir ni de fichier d'unité à recopier.
- TUI Gum (`tui`) avec glyphes Nerd Font et menu Planification, repli ASCII.

### Robustesse

- Empreinte du système de fichiers enregistrée par `init` (UUID, point de
  montage, device) et revérifiée à chaque exécution : plus d'écriture
  silencieuse sur un montage absent ou un disque différent.
- `init --allow-local` pour assumer explicitement une sauvegarde locale sur `/`,
  `init --reinit` pour déplacer un dépôt sur un autre disque.
- Contrôle d'espace libre **avant** toute écriture.
- `verify` : contrôle structurel, lecture d'échantillon, ou empreintes SHA-256
  complètes (opt-in `--checksums`), code de sortie 10 en cas d'échec.
- Verrou `flock` : plus d'exécutions concurrentes.
- Sources absentes : échec du run, aucune suppression (l'ancienne version
  effaçait la sauvegarde spécifique existante).
- Codes de sortie documentés ; plus de `exit 0` systématique.
- `--dry-run` réellement sans effet de bord.
- Non interactif : confirmations refusées sans `--yes` (fini les boucles sur
  `stdin` en cron).
- Aucun fichier temporaire prévisible dans `/tmp` ; logs dans le dépôt.
- Suppressions cantonnées à leur racine, vérifiées par `realpath`.
- Restauration réparée : chemins cohérents avec l'arborescence des snapshots.

### Fonctions reprises de 1.4.x

- Sauvegarde complète, spécifique (désormais multi-sources) et additionnelle
  (crontabs, paquets, services systemd, processus, disques).
- Archive `tar.zst`, envoi rclone, courriel optionnel, listes d'exclusion.
- Restauration complète / spécifique / additionnelle.

### Retiré

- Indicateur de progression maison et `tail -f` (cassaient le mode cron).
- Option `-W` (auto-suppression du script).
- Mode démon rsyncd (incomplet ; préférer un montage ou SSH).
- Fichiers temporaires dans `/tmp`.

### À venir

- Restauration d'échantillon automatique après `verify`.
- Man page et PKGBUILD.
