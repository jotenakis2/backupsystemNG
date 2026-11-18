# backupsystemNG

Sauvegardes système par **snapshots rsync**. Un seul outil, sans démon, sans
base de données : les sauvegardes sont des arborescences de fichiers lisibles,
restaurables avec `rsync` même si `backupsystemNG` n'existe plus.

Réécriture de [backupsystem](https://codeberg.org/jotenakis/backupsystem) :
mêmes fonctions (complet, spécifique, métadonnées, archive, cloud, restauration),
mais avec un historique réel, des garde-fous et des tests.

## Fonctionnalités

- **Snapshots horodatés** avec `--link-dest` : chaque snapshot est complet et
  navigable, les fichiers inchangés ne sont stockés qu'une fois (hardlinks).
- **Sauvegarde complète** (`/` ou un système monté ailleurs), **spécifique**
  (un ou plusieurs dossiers) et **additionnelle** (crontabs, paquets, services
  systemd, processus, disques, empreinte du run).
- **Rétention** : `--keep-last`, `--keep-daily`, `--keep-weekly`, `--keep-monthly`.
- **Restauration** d'une partie, d'une source ou d'un chemin précis.
- **Vérification** : structure, échantillon lu, ou empreintes SHA-256 complètes.
- **Archive** `tar.zst` + empreinte SHA-256, **envoi rclone** optionnel.
- **Garde-fous** : identité du dépôt, verrou, contrôle d'espace libre, refus des
  cibles dangereuses, `--dry-run`, codes de sortie exploitables.
- **Journalisation** dans le dépôt, `--json`, `doctor`, courriel optionnel.
- **Indicateur d'activité** pendant chaque transfert rsync : frame braille (ASCII
  si la locale n'est pas UTF-8), volume écrit, débit instantané et durée sur une
  seule ligne, préfixée du tag `[INFO]` pour rester alignée. Muet hors TTY
  (cron, systemd), en `--quiet`, en `--json`, en `--progress` et sur `TERM=dumb`.
- **Suivi en direct** : un fichier de progression local (`/tmp/backupsystem/`,
  tmpfs : effacé au redémarrage), écrit toutes les 5 s avec le volume et le débit
  réels, consultable au `tail -f` même pour un run lancé par un timer, puis
  recopié dans le snapshot (`logs/progress.txt`).
- **TUI Gum** avec glyphes Nerd Font (`backupsystem tui`), repli ASCII.
- Config `KEY=VALUE` **parsée sans eval**.

## Installation

```bash
git clone <dépôt> backupsystemNG
cd backupsystemNG
sudo make install          # /usr/local/{bin,lib,share}
```

Dépendances : bash ≥ 5, rsync, tar, zstd, flock, findmnt, coreutils.
Optionnel : rclone (push), un MTA (courriel), `systemctl` (métadonnées).

## Démarrage rapide

```bash
sudo backupsystem init --destination /mnt/backup
sudo backupsystem config edit          # sources, exclusions, rétention
sudo backupsystem doctor
sudo backupsystem backup --dry-run
sudo backupsystem backup
sudo backupsystem list
sudo backupsystem restore --snapshot latest --part full --to /mnt/restore
```

Sauvegarde locale assumée (même disque, sans montage) :

```bash
sudo backupsystem init --destination /var/backups --allow-local
```

## Commandes

| Commande | Rôle |
|---|---|
| `init` | crée la configuration, les exclusions et l'identité de la destination |
| `backup` | crée un snapshot (`--only full,specific,meta`) |
| `restore` | restaure un snapshot, une partie ou un chemin |
| `list` | snapshots, parties, fichiers (`--json`) |
| `prune` | applique la politique de rétention |
| `verify` | contrôle l'intégrité d'un snapshot (structure, empreintes, échantillon) |
| `archive` | `tar.zst` + `.sha256` d'un snapshot |
| `push` | envoie l'archive vers un remote rclone |
| `delete` | supprime sauvegardes, logs, restauration ou configuration |
| `schedule` | génère et installe les timers systemd (système, root) |
| `doctor` | diagnostic complet (`--json`, `--strict`) |
| `config` | `path`, `show`, `check`, `get`, `set`, `edit` |
| `tui` | interface interactive Gum (menus, actions, planification) |
| `version`, `help` | version, aide |

Options globales : `--config`, `--config-dir`, `--dry-run`, `--yes`, `--quiet`,
`--verbose`, `--json`, `--no-color`, `--progress`.

## Arborescence du dépôt

```
/mnt/backup/
├── .backupsystem/
│   ├── identity.json       # identité du dépôt + empreinte du système de fichiers
│   ├── lock                # verrou flock
│   └── logs/               # journaux des runs
└── <hôte>/
    ├── latest -> snapshots/2026-11-10T02-00-00Z
    └── snapshots/
        └── 2026-11-10T02-00-00Z/
            ├── full/                 # racine complète
            ├── specific/home/        # un dossier par source
            ├── meta/                 # crontabs, paquets, services…
            ├── logs/
            └── manifest.env|json
```

Une sauvegarde est donc consultable et restaurable avec de simples `ls` et
`rsync -a snapshot/full/ /cible/`.

## Configuration

`/etc/backupsystemNG/backupsystemNG.conf`, format `CLE="valeur"`, jamais évalué
comme du shell. Voir `share/templates/backupsystemNG.conf` pour le détail.

Le parseur accepte un commentaire en fin de ligne (`DESTINATION="/mnt/nas" # NAS`),
conserve les `#` entre guillemets, et ne fait **jamais** d'`eval` : une valeur
reste une donnée, même si elle contient `$(…)` ou des points-virgules.

Points importants :

- `DESTINATION` : peut être un montage (NAS) **ou** un dossier local. Les
  espaces sont acceptés dans le chemin.
- `MIN_FREE` : espace libre minimal avant de démarrer, sinon abandon immédiat.
- `FULL_SOURCE` : `/` en usage normal, un autre chemin pour sauvegarder un
  système monté ailleurs.
- `SOURCES` : un ou plusieurs dossiers, séparés par des espaces (un chemin
  contenant des espaces n'est pas exprimable ici ; utiliser un montage ou un
  lien symbolique).
- `SOURCES` : les doublons sont ignorés, les sources imbriquées sont signalées
  (stockage redondant).
- `EXCLUDE_FULL` / `EXCLUDE_HOME` : listes de motifs rsync, créées par `init`.
  Les gabarits excluent d'office les caches reconstructibles : tout dossier dont
  le nom finit par `cache`/`Cache` (`*[Cc]ache/` couvre `.cache`, `GPUCache`,
  `Code Cache`, `ShaderCache`, `shadercache`, `startupCache`, `_cacache`,
  `sccache`…), plus `*CACHE/`, `Cache_Data/`, `CacheStorage/`, `CachedData/`,
  `[Cc]ache2/`, les vignettes et les corbeilles (`.local/share/Trash/`,
  `.Trash-*/`), ainsi que les dépôts de dépendances recréables
  (`.cargo/registry/`, `go/pkg/mod/`) — mais pas `~/.cargo/bin`, qui contient
  des binaires installés. `/.snapshots/*` est exclu : ces instantanés du système
  (snapper, btrfs) sont des copies complètes de la racine, les sauvegarder
  multiplierait le coût par leur nombre. `doctor` le signale si l'exclusion
  manque. Les artefacts de compilation ne sont pas exclus par
  leur nom (« target » est un mot courant, un dossier `target` contenant de
  vraies données serait sauté) mais par leur **marqueur** : à chaque sauvegarde
  de la partie spécifique, `backup` exclut les `target/` qui portent un
  `CACHEDIR.TAG`, c'est-à-dire ceux que cargo a créés lui-même. Un `target/`
  sans marqueur est sauvegardé normalement. Les runtimes installés
  (`~/.rustup/toolchains/`, `~/.local/share/mise/installs/`) sont livrés
  **commentés** : décommenter pour les exclure, au prix d'un
  `rustup toolchain install` / `mise install` après restauration.
  Les répertoires `.git` ne sont **jamais** exclus :
  ils portent l'historique (branches locales, stash, commits non poussés) et
  leurs objets immuables sont dédupliqués par hardlink d'un snapshot à l'autre.
  `init` ne réécrit jamais un fichier déjà présent :
  pour aligner une installation existante, repartir de
  `share/templates/exclude-*.txt`.
- `EXCLUDE_BUILD_DIRS` : `true` par défaut, exclut les `target/` marqués d'un
  `CACHEDIR.TAG`. À `false`, plus aucune exclusion automatique : seules les
  listes ci-dessus décident, et `target/` est sauvegardé. Une valeur non
  booléenne est refusée (code 3) plutôt que d'éteindre le réglage en silence.
- `LOG_EXCLUSIONS` : `true` par défaut. Le run écrit dans le snapshot
  `logs/exclusions.txt` la liste de ce qui a été écarté, avec sa taille, plus un
  résumé chiffré dans le journal (« 137 entrées, 31 GiB écartés »). Coût réel :
  une ligne par **répertoire** élagué — un dossier exclu n'étant pas parcouru, il
  n'y a pas une ligne par fichier — et un `du` des seuls répertoires concernés.
  À `false`, rsync tait ses exclusions comme avant.

### Destination : l'empreinte du système de fichiers

`init` enregistre dans `.backupsystem/identity.json` l'UUID du système de
fichiers, son point de montage et son device. À chaque exécution, ces valeurs
sont comparées à la réalité :

- montage absent → l'UUID (ou le device) ne correspond plus → **refus** ;
- disque remplacé ou `init` fait alors que le volume n'était pas monté → **refus** ;
- destination déplacée volontairement sur un autre disque → `init --reinit`.

L'intention est donc déclarée **une seule fois**, au moment de l'init :

```bash
# NAS / disque externe : le volume doit être monté
sudo backupsystem init --destination /mnt/backup

# dossier local sur /, assumé (même disque que le système)
sudo backupsystem init --destination /var/backups --allow-local
```

Il n'y a plus de booléen `REQUIRE_MOUNTPOINT` à régler : le contrôle de montage
est déduit de l'empreinte enregistrée. Sur un système de fichiers sans UUID
(tmpfs, NFS/CIFS, exFAT), la comparaison porte sur le device et le point de
montage.

## Sécurité et robustesse

- Aucune suppression de sauvegarde n'est un effet de bord : si une source
  disparaît, le run échoue et **rien n'est supprimé**.
- Empreinte du système de fichiers enregistrée à l'init : un montage absent ou
  un disque différent est refusé avant toute écriture.
- `--delete` de rsync ne s'applique qu'au snapshot en cours pendant la sauvegarde : l'historique est intact. La restauration ne supporte pas `--delete`.
- Verrou `flock` : deux exécutions simultanées sont impossibles.
- Destination non initialisée, montage absent, espace insuffisant, source dans
  la destination : refus explicite avec code de sortie dédié.
- En non interactif, toute confirmation sans `--yes` annule l'action (jamais de
  boucle sur `stdin`).
- Un snapshot interrompu (crash, coupure) n'a pas de manifeste : il est ignoré
  par `list`/`restore` et nettoyé au démarrage du prochain backup, verrou tenu.
- `--quiet` ne produit aucune sortie sur stdout (utilisable tel quel en cron ou
  dans une unité systemd).
- Les erreurs vont sur **stderr**, les sorties machine (`--json`) restent pures
  sur stdout.
- `UMASK=0077` par défaut : les sauvegardes peuvent contenir des secrets.

## Codes de sortie

| Code | Signification |
|---|---|
| 0 | succès |
| 2 | erreur d'usage |
| 3 | configuration invalide |
| 4 | préflight refusé (destination, montage, espace, source) |
| 5 | sauvegarde en échec |
| 6 | restauration en échec |
| 7 | archive / cloud en échec |
| 8 | verrou occupé |
| 9 | action annulée |
| 10 | vérification d'intégrité en échec |

## Interface interactive (TUI)

```bash
sudo backupsystem tui            # ou simplement `backupsystem tui` : relance via pkexec
sudo backupsystem tui --ascii    # sans police Nerd Font
```

Menus Gum avec glyphes Nerd Font, mêmes actions que la CLI (aucune logique
dupliquée : chaque choix appelle la commande correspondante) :

```
󰒓  backupsystemNG 2.0.0 — machine
╭──────────────────────────────────────╮
│   Sauvegarder                        │  choix des parties, tag, empreintes, dry-run
│   Restaurer                          │  snapshot, partie, source, cible
│   Snapshots                          │  tableau : id, statut, taille, fichiers, latest
│   Vérifier                           │  structure, empreintes complètes ou échantillon
│   Élaguer                            │  politique modifiable + aperçu avant suppression
│   Archiver                           │  tar.zst + SHA-256
│   Envoyer vers le cloud              │  rclone
│   Planification                      │  état, aperçu, installer, supprimer les timers
│   Configuration                      │  afficher, vérifier, éditer
│   Diagnostic                         │  doctor
│   Quitter                            │
╰──────────────────────────────────────╯
```

Détails :

- **Élévation** : lancée sans root, la TUI se ré-exécute une fois via `pkexec`
  (agent polkit d'Omarchy, empreinte) en conservant `--config`/`--config-dir`.
- **Nerd Font** : les glyphes sont des icônes Font Awesome de la plage PUA,
  stables dans Nerd Fonts v3. `--ascii` ou `BSNG_TUI_PLAIN=1` les remplace par
  des repères texte.
- **Annulation** : `Esc` à chaque étape ramène au menu, sans rien exécuter.
- **Sorties longues** (`list`, `doctor`, `schedule show`, aperçu d'élagage) dans
  le pager de Gum.

## Vérification

`verify` contrôle un snapshot sans dépendre de l'état actuel des sources :

```bash
sudo backupsystem verify                              # structure + lecture d'un échantillon
sudo backupsystem verify --snapshot 2026-11-09T02-00-00Z
sudo backupsystem verify --checksums                  # toutes les empreintes SHA-256
sudo backupsystem verify --checksums --sample 200     # 200 empreintes au hasard
sudo backupsystem verify --json
```

Trois niveaux :

1. **Structure** : manifeste lisible, `STATUS=success`, parties annoncées
   réellement présentes.
2. **Contenu sans empreintes** : lecture réelle de 100 fichiers au hasard —
   détecte les erreurs d'E/S, les fichiers illisibles, un disque qui commence à
   lâcher. Ne détecte pas une corruption silencieuse.
3. **Contenu avec empreintes** : `backup --checksums` (ou `CHECKSUMS="true"`)
   écrit `checksums.sha256` dans le snapshot ; `verify --checksums` recalcule et
   compare. C'est le seul mode qui détecte une corruption silencieuse. Coût :
   une lecture complète du snapshot à chaque sauvegarde — d'où l'opt-in.

Code de sortie `10` si un contrôle échoue, ce qui rend la vérification
utilisable depuis un timer ou un monitoring.

## Automatisation : systemd, pas de cron

Les unités sont **générées** par la CLI (une seule source de vérité) et
installées en **system-level** dans `/etc/systemd/system` :

```bash
sudo backupsystem schedule install                     # quotidien à 02:00 + élagage dimanche 04:00
sudo backupsystem schedule install --daily 03:30       # autre heure
sudo backupsystem schedule install --calendar "Mon,Thu *-*-* 05:15"
sudo backupsystem schedule install --no-prune          # snapshot seulement
sudo backupsystem schedule show                        # aperçu des unités, sans rien écrire
sudo backupsystem schedule status                      # état des timers
sudo backupsystem schedule remove                      # désactive et supprime
```

Ce qui est généré : `backupsystem-backup.{service,timer}` et
`backupsystem-prune.{service,timer}`. `Persistent=true` rattrape un run manqué
après extinction, `RandomizedDelaySec` évite que tout le parc démarre à la même
seconde, `Nice`/`IOSchedulingClass=idle` limitent l'impact.

Le service référence explicitement le binaire et le fichier de configuration
utilisés au moment de l'installation. Pour un test sans toucher à systemd :
`--unit-dir /tmp/units --no-systemctl`.

La TUI (`backupsystem tui`, à venir) exposera ces mêmes actions dans un menu
« Planification ».

## Limites connues

- Les chemins **source** contenant des espaces ne sont pas exprimables dans
  `SOURCES` (séparateur = espace). La destination, elle, peut en contenir.
- Pas de démon rsync : monter le NAS (NFS/SMB/SSHFS) ou passer par `archive` +
  `push`.
- `--checksums` relit tout le snapshot à chaque sauvegarde : à réserver aux
  systèmes dont la taille le permet, ou à lancer ponctuellement.
- Les **capacités de fichier** (`setcap`) ne survivent pas sur un dépôt NFS :
  NFS refuse l'attribut `security.capability`, rsync sort alors en code 23
  (avertissement, snapshot marqué `success_warnings`). La sauvegarde les relève
  dans `meta/capabilities.txt` et la **restauration les repose elle-même**
  (`setcap` sur l'arborescence restaurée, chemins préfixés par `--to`) ;
  `--no-capabilities` saute cette étape. L'archive `tar.zst` les conserve de son
  côté (`--acls --xattrs`), donc le chemin archive → restauration reste fidèle.
- La partie **spécifique** ne copie pas les xattrs par défaut
  (`RSYNC_ARGS_SPECIFIC="-aH"`, contre `-aHAXS` pour la partie complète) : ajouter
  `X` (et `A` pour les ACL) si vous en dépendez. À noter, `config set` refuse
  pour l'instant une valeur commençant par « - » : passer par `config edit`.
- La TUI exige `gum` et une police Nerd Font ; `--ascii` s'en passe.

## Développement

```bash
./check.sh     # shellcheck --enable=all (zéro remontée) + tests
make test
```

Les tests créent un bac à sable complet (source factice, destination, config)
et vérifient sauvegarde, déduplication par hardlinks, restauration, garde-fous,
rétention, archive et suppressions — sans root (`BSNG_TESTING=1`).

## Licence

GPL-3.0-or-later. Voir `LICENSE`.
