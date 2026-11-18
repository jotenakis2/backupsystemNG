# Journal des modifications

## 2.0.0 — non publiée

Première version de `backupsystemNG`, réécriture complète de `backupsystem`.

### Ajouts

- Clé `LOG_GROUP` : les journaux passent au groupe demandé en `640` et le
  répertoire des journaux en `2750` (setgid, donc les fichiers créés ensuite
  héritent du groupe), y compris les copies déposées dans le snapshot et le
  fichier de progression. Les membres du groupe lisent un run sans être root.
  Vide par défaut : rien ne change (`600`, propriétaire du run). Un groupe
  inexistant est refusé à la validation (`config check` → 3) plutôt que de
  produire un `chgrp` raté en silence.

### Corrections (campagne VM)

- Un journal inécrivable ne tue plus la sauvegarde : le 18/11, une coupure Wi-Fi
  a fait démonter le NAS pendant un run, le fichier `<id>.log` a disparu sous le
  processus, l'append a renvoyé `ENOENT` et `set -e` a interrompu un transfert
  de 1 h 35 (« échec inattendu, ligne 88 »). `log_*` prévient désormais une fois
  sur stderr puis continue sans fichier (journald garde la trace), et `run_cmd`
  sonde son journal avant de rediriger — sinon le code retour devenait celui de
  bash au lieu de celui de la commande.
- Un dépôt qui disparaît en cours de transfert est annoncé comme tel : rsync
  sortant en 23, le run serait passé pour un succès avec avertissements sur un
  snapshot creux. `dest_assert_written` vérifie le dossier avant d'écrire le
  manifeste et sort en code 5 avec « le dépôt a disparu pendant la sauvegarde ».

- Capacités de fichier (`setcap`) : elles ne peuvent pas être stockées sur un
  dépôt NFS (`security.capability` refusé, code 23), et l'archive les perdait
  aussi — `tar` était lancé sans `--xattrs`. Le bloc `meta` relève désormais la
  liste (`capabilities.txt`, parcours borné aux répertoires de binaires :
  `getcap -r /` n'a pas terminé en 5 minutes, contre 0 s borné), `restore` la
  rejoue automatiquement sur l'arborescence restaurée (`setcap`, chemins
  préfixés par `--to`, `--no-capabilities` pour s'en passer), et l'archive est
  créée avec `--acls --xattrs`.
- Le code 23 de rsync s'annonce désormais comme ce qu'il est — un transfert
  partiel — et plus comme un échec : `run_cmd` recevait la sortie en `[ERR ]`
  avant que `_rsync_part` ne la requalifie en avertissement, d'où deux messages
  contradictoires pour un même événement. `RUN_CMD_EXPECTED_RC` accepte une
  liste de codes (`23,24`), et la sauvegarde ajoute une ligne de synthèse
  (« capacités de fichier refusées par le dépôt : N fichier(s) ») au lieu de
  laisser mille lignes de rsync dans le journal.
- Les colonnes des tableaux (`doctor`, `config show`) sont alignées sur le nombre
  de **caractères**, plus sur les octets : `printf '%-28s'` remplit en octets,
  si bien qu'un libellé accentué (« dépendances ») décalait sa colonne d'un cran
  par accent. `display_width`/`ui_pad`/`ui_fit` remplacent ce remplissage, et le
  fichier de progression tronque proprement les libellés trop longs.
- Les instantanés du système (`/.snapshots/<n>/snapshot`, snapper/btrfs) ne sont
  plus sauvegardés : chacun est une copie complète de la racine, donc `backup`
  copiait N fois le système — constaté en vrai sur un run de 5,6 Go pris dans
  `/.snapshots/25/snapshot/usr/bin` en même temps que `/usr/bin`. Le gabarit
  `exclude-full.txt` les exclut et `doctor` avertit si la ligne manque.
- `prune` supprime les journaux orphelins (`<id>.log`, `<id>.rsync.log`) dont le
  snapshot n'existe plus : ils s'accumulaient indéfiniment sur le disque de
  sauvegarde, un fichier par run.
- Le chemin source passé à rsync ne porte plus de slash doublé : `FULL_SOURCE="/"`
  produisait `//` (visible dans le journal rsync de `--dry-run`). Sans effet sur
  Linux, mais POSIX réserve `//` à une interprétation par le système, et le
  journal devenait trompeur. Un `FULL_SOURCE` terminé par « / » était doublé de
  la même façon.
- `init` valide désormais la destination **avant** d'écrire la configuration :
  `init --destination /` sortait en code 3 mais avait déjà enregistré `DESTINATION="/"`,
  et `doctor`, `list`, `backup` échouaient ensuite en `EX_CONFIG`, y compris après
  redémarrage.
- `init` refuse une destination posée sur un système de fichiers virtuel
  (`proc`, `sysfs`, `devtmpfs`, `cgroup`, `debugfs`…) : `--destination /dev` était accepté
  et rendait la configuration inutilisable.
- `push` sans `rclone` rend le code **7** (archive/cloud) annoncé par l'aide, et non 3.
- Un avertissement de clé obsolète (`ARCHIVE_COMPRESS`) part sur la sortie d'erreur et
  une seule fois par exécution : `doctor --json` et `list --json` sortaient auparavant un
  préfixe `[WARN]` sur stdout (JSON invalide), et `doctor` — qui charge la configuration
  deux fois — affichait le même avertissement en double.
- Harnais VM (`tests/vm/`) : campagne complète dans une Debian 13 arm64, deux
  démarrages, marqueurs par commande.

### Conception

- Journaux et progression horodatés en **heure locale avec décalage**
  (`2026-11-18T02:39:18+01:00`) : ces lignes se lisent à l'œil, une heure UTC
  oblige à convertir de tête. Les identifiants de snapshot et les champs
  `STARTED_UTC`/`FINISHED_UTC` du manifeste restent en UTC — ce sont des données,
  et l'ordre lexicographique des identifiants en dépend.
- Relevé des exclusions (`LOG_EXCLUSIONS`, défaut `true`) : `backup` passe
  `--debug=FILTER1` à rsync et transforme ses lignes « hiding … » en un
  `logs/exclusions.txt` dans le snapshot (taille de chaque entrée, triée) plus un
  résumé chiffré dans le journal. Le coût est borné : rsync écrit une ligne par
  entrée cachée, donc par répertoire élagué — mesuré sur un /home complet,
  137 lignes — jamais une par fichier.
- Fichier de progression (`/tmp/backupsystem/<id>.progress`, tmpfs, effacé au
  redémarrage) écrit toutes les 5 s pendant chaque transfert : horodatage,
  libellé, octets écrits (lus dans `/proc/<pid>/io` du sous-arbre rsync) et
  débit instantané. Il vit hors du dépôt — sur un NAS chaque ligne écrite
  pendant le transfert coûte une opération réseau — et n'est recopié dans le
  snapshot (`logs/progress.txt`) qu'à la fin. Consultable au `tail -f`, y
  compris pour un run de timer.
- Indicateur d'activité pendant les transferts (`ui_run_with_spinner`) : frame
  braille animée à 10 images/s (ASCII si la locale n'est pas UTF-8), puis volume
  écrit, débit instantané et durée, en largeurs fixes pour que la ligne ne
  tremble pas. Préfixé du tag `[INFO]` pour rester aligné avec les autres lignes
  de sortie, et affiché à l'écran seulement.
  Il s'efface en `--quiet`, `--json`, `--progress`, hors TTY (cron, systemd,
  sortie redirigée) et sur `TERM=dumb` — un journal ou un pager ne doit jamais
  recevoir de retour chariot.
- Exclusions par défaut élargies aux caches : les gabarits `exclude-full.txt` et
  `exclude-home.txt` couvrent désormais tout dossier nommé `…cache`/`…Cache`/`…CACHE`
  (`GPUCache`, `Code Cache`, `ShaderCache`, `shadercache`, `startupCache`, `_cacache`,
  `sccache`…), les variantes accolées (`Cache_Data`, `CacheStorage`, `CachedData`,
  `cache2`), les vignettes, les corbeilles (`.Trash-*`) et les dépôts de dépendances
  recréables (`.cargo/registry/`, `go/pkg/mod/`), `~/.cargo/bin` restant
  sauvegardé. Les artefacts de compilation sont exclus par **marqueur** et non
  par nom : `backup` ne saute que les `target/` portant un `CACHEDIR.TAG` (ceux
  que cargo crée), un `target/` quelconque reste sauvegardé. Les runtimes
  installés (`~/.rustup/toolchains/`, `~/.local/share/mise/installs/`) sont
  livrés en lignes commentées : exclure un runtime est un choix, pas une
  évidence — une machine restaurée hors-ligne en a besoin. `init` ne réécrit pas
  un fichier existant : une installation déjà en place doit reprendre les
  gabarits.
- Nouvelle clé `EXCLUDE_BUILD_DIRS` (défaut `true`) : elle commande l'exclusion
  des répertoires de compilation marqués `CACHEDIR.TAG`. À `false`, la
  sauvegarde n'exclut plus rien d'elle-même et reprend les `target/` ; une valeur
  non booléenne sort en code 3 au lieu de désactiver le réglage en silence.
- Couches d'images Podman/Buildah rootless (`~/.local/share/containers/storage/overlay/`)
  exclues : re-téléchargeables par `podman pull`. `volumes/` (données) et
  `db.sql` (leur index) restent sauvegardés — une exclusion en bloc aurait
  silencieusement perdu les volumes du jour où il y en aurait.
- Sauvegardes par **snapshots** (`--link-dest`) au lieu d'un miroir écrasé :
  historique conservé, suppression limitée au snapshot en cours lors de la
  sauvegarde.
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
- Option `--delete` de la restauration (refusée explicitement ; la suppression
  pendant la sauvegarde reste limitée au snapshot en cours).
- Aliases de l'ancienne CLI (`-D/-k/-K/-B/-d/-S/-E/-R/-C/-H/-a/-A/-W`) :
  rupture, les scripts hérités doivent être migrés vers les commandes modernes
  (`delete`, `restore --part all`, `backup --only`, `archive`, `push`).
- Clé de configuration `ARCHIVE_COMPRESS` : l'archiveur est figé sur
  `zstd -T0 -10` ; une clé obsolète encore présente est ignorée avec
  avertissement, sans échec, et n'est jamais utilisée.

### Correctifs

- Archive : archiveur unique figé (`zstd -T0 -10`) pour supprimer toute
  injection via la configuration ; extension `.tar.zst` toujours cohérente.
- Restauration : `--delete` n'est plus accepté ; la restauration ne supprime
  jamais de fichiers.
- Sauvegarde/rétention : statuts à trois niveaux (`success`,
  `success_warnings` pour rsync 23/24, `failed`) avec `WARNINGS` et
  `WARNING_CODES` dans le manifeste ; seuls les snapshots sains sont
  conservables, l'élagage refuse de ne laisser aucun snapshot sain et avertit
  si seuls des `success_warnings` restent.
- Aide et documentation : suppression des équivalences de l'ancienne CLI et
  message d'option inconnue orientant vers la migration.

### Audit interne (avant première utilisation)

- configuration : commentaires en fin de ligne acceptés, `#` entre guillemets
  conservé, `config set` ne corrompt plus les antislashs et refuse les
  guillemets, doublons et slashs finaux normalisés dans `SOURCES` ;
- validateurs : débordement de taille (`999999E`), `--keep-*`/`--sample` non
  numériques, `--only` vide, compresseur d'archive limité à une liste connue ;
- restauration : `--only` réservé à `--part full`, `--source` à `specific`,
  composants `..` refusés sans bloquer `a..b`, collisions de noms de sources
  détectées, `--mkdir` inactif en `--dry-run` ;
- archives : sortie interdite dans l'arborescence des snapshots (réalpath) ;
- snapshots interrompus : non listés et nettoyés au backup suivant, verrou tenu ;
- permissions : dépôt, snapshots et logs en 700 ;
- `delete restore` refuse les chemins système, `delete config` fonctionne même
  avec une configuration cassée ;
- sorties : erreurs sur stderr, `--json` pur sur stdout, `--quiet` silencieux ;
- codes de sortie : `config check` (3) et `doctor` (4) n'étaient plus écrasés
  en 1 par le piège ERR ; cas de test ajoutés ;
- `--progress` transmet la progression à rsync en sauvegarde.

### À venir

- Restauration d'échantillon automatique après `verify`.
- Man page et PKGBUILD.
