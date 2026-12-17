<p align="center">
  <img src="share/icons/png/backupsystemNG-512.png" alt="backupsystemNG" width="112" height="112">
</p>

<h1 align="center">backupsystemNG</h1>

<p align="center">
  <a href="https://github.com/jotenakis2/backupsystemNG/actions/workflows/ci.yml"><img src="https://github.com/jotenakis2/backupsystemNG/actions/workflows/ci.yml/badge.svg?branch=master" alt="ci"></a>
  <a href="https://github.com/jotenakis2/backupsystemNG/releases"><img src="https://img.shields.io/github/v/release/jotenakis2/backupsystemNG?label=release" alt="release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-GPL--3.0--or--later-blue" alt="licence"></a>
</p>

<p align="center">
  Français | <a href="README.md">English</a>
</p>

Sauvegardes système par **snapshots rsync**. Un seul outil, sans démon, sans
base de données : les sauvegardes sont des arborescences de fichiers lisibles,
restaurables avec `rsync` même si `backupsystemNG` n'existe plus — un fichier ou
un dossier se restaure par simple copie, ou avec `backupsystemNG`.

Réécriture de [backupsystem](https://github.com/jotenakis2/backupsystem) :
mêmes fonctions (complet, spécifique, métadonnées, archive, cloud, restauration),
mais avec un historique réel, des garde-fous et des tests, et avec la notion de
sauvegarde par snapshots (hardlinks).

## Captures

| TUI | Snapshots |
|---|---|
| ![TUI](docs/screenshots/01-tui.png) | ![list](docs/screenshots/02-list.png) |

| `doctor` — dépendances, transport, espace libre | Une sauvegarde en cours |
|---|---|
| ![doctor](docs/screenshots/03-doctor.png) | ![sauvegarde](docs/screenshots/04-backup.png) |

La dernière est une sauvegarde **en cours** : la ligne sous le journal à deux
colonnes est redessinée chaque seconde — fichiers traités, octets écrits, débit
instantané, temps écoulé — donc un transfert d'une heure ne ressemble jamais à
un gel. Le run ajoute les mêmes chiffres au fichier de progression qu'il nomme,
pour un `tail -f` dans une autre fenêtre ou depuis un téléphone.

## Fonctionnalités

- **Snapshots horodatés** avec `--link-dest` : chaque snapshot est complet et
  navigable, les fichiers inchangés ne sont stockés qu'une fois (hardlinks).
- **Deux familles par run** : **system** (`/` sans les arbres de données) et
  **data** (un ou plusieurs dossiers), chacune avec ses métadonnées. Le snapshot
  système porte les crontabs, paquets, services systemd, processus, disques et
  l'empreinte du run ; le snapshot data porte un résumé chiffré. Le relevé
  des outils hors pacman (`mise`, `npm`, `cargo`, `rustup`, `pipx`, `pip`,
  `flatpak`) est fait **par compte** : un fichier `meta/packages/<outil>-<compte>.list`
  avec la commande de reconstitution, exécuté sous ce compte depuis son home.
  L'environnement de connexion (PATH, `fpath` zsh et `ZDOTDIR`) est relevé par
  compte dans `meta/shell/<compte>.env`, sourceable dans zsh.
- **Politique de rétention/élagage des snapshots** : `--keep-system-last`,
  `--keep-system-daily`, `--keep-system-weekly`, `--keep-system-monthly` pour
  l'arbre système ; les quatre mêmes en `--keep-data-*` pour l'arbre data.
- **Restauration** d'un snapshot, d'une famille (`system` ou `data`),
  d'une source configurée (`--source`) ou d'un fichier/dossier précis (`--only`,
  chemin relatif à la racine du snapshot ; l'arborescence parente est recréée
  sous la cible).
- **Vérification** : structure, échantillon lu, ou empreintes SHA-256 complètes.
- **Archive** `tar.zst` + empreinte SHA-256, **envoi cloud** optionnel (via
  rclone).
- **Garde-fous** : identité du dépôt, verrou, contrôle d'espace libre, refus des
  cibles dangereuses, `--dry-run`, codes de sortie exploitables.
- **Journalisation** : les journaux du run s'écrivent en local pendant le
  transfert (tmpfs) et ne rejoignent le dépôt qu'à la fin — ou à l'arrêt, échec
  compris. `--json`, `doctor`, courriel optionnel.
- **Indicateur d'activité** pendant chaque transfert rsync : volume écrit, débit
  instantané, fichiers traités (cumulés et débit /s).
- **TUI Gum** avec glyphes Nerd Font (`backupsystem tui`), repli ASCII.

## Installation

`make install` installe **sur la machine sauvegardée** :

- le binaire `backupsystem` et `bsng-mail` (courriel optionnel) dans
  `/usr/local/bin` ;
- les modules dans `/usr/local/lib/backupsystemNG` ;
- le gabarit de configuration et les listes d'exclusion dans
  `/usr/local/share/backupsystemNG/templates` ;
- la page de man dans `/usr/local/share/man/man1`, sa version française dans
  `/usr/local/share/man/fr/man1` (`man` la sert quand la locale est française) et
  la documentation dans `/usr/local/share/doc/backupsystemNG` ;
- la complétion optionnelle pour zsh dans
  `/usr/local/share/zsh/site-functions`.

Il dépose aussi quatre scripts dans `/usr/local/share/backupsystemNG/nas/`. Ils
concernent **uniquement le transport SSH** et ne s'exécutent pas sur le poste :

- `prepare-nas.sh` : l'installeur. `backupsystem server-setup --apply` l'envoie
  sur le serveur et l'y lance en root, avec `--root` (la racine du dépôt sur ce
  serveur, donc `SSH_PATH`) et `--user` (le compte ssh). Il y installe `rsync`
  si nécessaire, les trois petits programmes ci-dessous et les règles `sudoers`
  sans mot de passe,
  et enregistre la racine autorisée dans `/etc/bsng-rmtree.root` ;
- `bsng-rmtree.sh`, `bsng-verify.sh` : sources des programmes de suppression et
  d'empreintes, installés sous `/usr/local/sbin/bsng-{rmtree,verify}` ;
- `bsng-lock.sh` : source du programme qui tient le verrou, installé sous
  `/usr/local/sbin/bsng-lock` ; il ne fait que créer le dossier de verrou (un
  seul `mkdir`, donc soit le répertoire existe ensuite, soit la tentative a
  échoué — jamais à moitié) et seulement sous la racine autorisée.

Les trois lisent leur confinement dans `/etc/bsng-rmtree.root` et **refusent de
tourner sans lui** (code 4, message nommant le fichier) : sans racine déclarée,
ils confineraient à un chemin qui appartient à une autre installation.

Les transports `mountpoint` et `local` n'ont besoin d'aucun de ces scripts.
`man backupsystem` documente les commandes, les options, les codes de sortie et
le détail du transport.

`backupsystem help` liste tout ; `backupsystem <commande> help` (ou
`backupsystem <commande> --help`) n'affiche que les options de cette commande —
`backup help` montre `--only`, `--sample` et les règles de la famille de données,
`restore help` montre `--layout`, `--only` et `--in-place`, etc. Demander l'aide
n'exécute jamais la commande.

```bash
git clone https://github.com/jotenakis2/backupsystemNG.git backupsystemNG
cd backupsystemNG
sudo make install          # /usr/local/{bin,lib,share}
```

Sur Arch (ou tout système `pacman`), la recette empaquetée installe la même
chose dans `/usr`, et pacman tire les dépendances :

```bash
git clone https://github.com/jotenakis2/backupsystemNG.git
cd backupsystemNG/packaging/aur
makepkg -si                # construit puis installe ; -s tire les dépendances
```

C'est la recette AUR, lancée depuis le clone : le paquet n'est **pas** dans
l'AUR (les inscriptions y sont fermées pour l'instant), donc il n'y a pas de
`yay -S` à donner. Un paquet construit ainsi est attaché à chaque release, pour
les machines qui préfèrent ne pas compiler :

```bash
sudo pacman -U backupsystemng-<version>-1-any.pkg.tar.xz
```

Dépendances : bash ≥ 5, rsync, tar, zstd, flock, findmnt, coreutils.
Optionnel : rclone (push), un MTA (courriel), `systemctl` (métadonnées), curl
(veille des releases).

### Se tenir à jour

`schedule` installe un minuteur quotidien qui lance `backupsystem update --check` :
il compare la version installée à la dernière release et enregistre la réponse
dans `/var/lib/backupsystemNG/`. À partir de là, **chaque** commande affiche une
ligne juste après son titre quand une version plus récente existe — aucune
commande ne va sur le réseau pendant un run, et rien ne s'installe dans ton dos :

```bash
sudo backupsystem update            # annonce ce qu'il installerait, puis demande
sudo backupsystem update --check    # compare seulement (ce que lance le minuteur)
```

L'installation télécharge la release officielle, refuse une archive qui ne porte
pas la version qu'elle annonce, la construit dans un répertoire de travail, et ne
la copie sur `/usr/local` qu'ensuite. **Elle ne touche jamais à `/etc`** : ta
configuration n'est pas réécrite, et les nouvelles clés des gabarits arrivent dans
`share/templates/`, là où `config check` les signale. `UPDATE_CHECK="off"` retire
la ligne et le minuteur.

## Démarrage rapide

```bash
sudo backupsystem init --destination /mnt/backup
sudo backupsystem config edit          # crée le fichier s'il manque, puis l'ouvre dans $EDITOR
                                       # sources, exclusions, rétention
sudo backupsystem doctor
sudo backupsystem backup --dry-run
sudo backupsystem backup
sudo backupsystem list
sudo backupsystem restore --snapshot latest --part system --to /mnt/restore

# un seul fichier (chemin relatif à la racine du snapshot)
sudo backupsystem restore --snapshot latest --part system \
  --only etc/ssh/sshd_config --to /mnt/restore
```

Sauvegarde locale assumée (même disque, sans montage) :

```bash
sudo backupsystem init --destination /var/backups --transport local
```

### Regarder dans un snapshot

```bash
sudo backupsystem backup --go-snapshot
```

Le shell s'ouvre **dans le snapshot qui vient d'être écrit** — après le titre de
fin, et seulement si le run a réussi (un snapshot inachevé se supprime, il ne
s'explore pas). En transport ssh, la session s'ouvre sur le serveur avec la même
clé et les mêmes options que le run ; en destination locale ou point de montage,
c'est un simple `cd` sur cette machine. Ce n'est pas un chroot : pour réparer un
système restauré, `chroot --to DIR` monte `/proc`, `/sys` et `/dev`.

### Initialisation avec le transport SSH

Rien n'est monté, et `DESTINATION` n'est pas consulté : avec
`DEST_TRANSPORT="ssh"`, le dépôt vit sur le serveur, à `SSH_PATH` tel que le
**serveur** le voit. `init` ouvre lui-même le canal ssh — il y lit l'empreinte
du système de fichiers, y écrit l'identité et y crée les répertoires du dépôt —
donc un chemin local (un montage NFS, par exemple) n'est ni exigé ni lu.

```bash
sudo backupsystem init --transport ssh \
    --ssh-host backup@nas.lan \
    --ssh-path /media/diskusb/data/backup/machine
sudo backupsystem doctor
```

`--ssh-host` est le compte et le serveur (`SSH_HOST`) ; `--ssh-path` est la
racine sur ce serveur (`SSH_PATH`), pas un chemin local. Les options s'écrivent
dans l'ordre qu'exige la validation — destination, compte, racine, puis
transport — donc la commande ci-dessus fonctionne sur une machine qui n'a encore
aucune configuration. Là où une configuration existe déjà, `config set` fait la
même chose, dans le même ordre :

```bash
sudo backupsystem config set SSH_HOST backup@nas.lan
sudo backupsystem config set SSH_PATH /media/diskusb/data/backup/machine
sudo backupsystem config set DEST_TRANSPORT ssh   # en dernier : les deux clés doivent exister
```

Le serveur a besoin de `rsync`, et le compte ssh doit pouvoir écrire `SSH_PATH`.
Les propriétaires et les modes ne traversent que par les assistants que
`prepare-nas.sh` installe (`SSH_RSYNC_PATH`, `sudo rsync` par défaut) — voir
« Transport ».

### Sans root : `--user`

Un compte personnel peut sauvegarder son propre home dans un dépôt qui lui
appartient, sans sudo nulle part :

```bash
backupsystem --user init --destination /run/media/backup/alice --transport local
backupsystem --user doctor
backupsystem --user backup
backupsystem --user list
```

Chaque instantané de ce mode porte le tag `USERDATA` dans son identifiant
(`2026-12-05T15-25-34+0100-USERDATA`), ajouté après le `--tag` éventuel : dans
`list`, dans une archive ou sur le serveur, « celui-ci vient du dépôt d'un
compte » se lit dans le nom — pas de manifeste à ouvrir, pas de nom d'hôte à
interpréter.

Le transport `ssh` appartient au mode : le rsync distant tourne sous le compte
ssh, sans sudo, et les trois assistants (`bsng-verify`, `bsng-rmtree`,
`bsng-lock`) sont poussés dans `~/.local/bin` du compte à chaque run, empreintes
comparées — aucune règle sudoers, aucun `server-setup`, aucun NFS.

Le mode est explicite et fermé. Il ne tourne que sous le compte (jamais en
root), lit sa configuration dans `${XDG_CONFIG_HOME:-~/.config}/backupsystemNG`
(jamais `/etc`, et `--config` doit désigner un fichier dedans), n'écrit que la
famille data (`--only data` est implicite, `--only system` est une erreur
d'usage), exige que `DATA_ROOT` soit le home du compte avec chaque entrée de
`DATA_PATHS` qui y résout, et que le dépôt porte la marque `mode=user`.

Le dépôt vit hors des arbres qu'il sauvegarde. Une destination posée dedans est
écartée du transfert par un motif forcé — ça marche, et le run le dit — mais un
dépôt sur le disque qu'il sauvegarde est une copie, pas une sauvegarde : visez
un autre disque.

`restore` suit la même règle : la famille data seulement (`--part system` et
`--part all` sont refusés), dans un répertoire que le compte peut écrire et hors
du dépôt, et les fichiers reviennent au compte — un run `--user` ne peut pas
donner un fichier à root, et il le dit au lieu de le laisser croire.

`schedule` écrit les unités du compte, sous
`${XDG_CONFIG_HOME:-~/.config}/systemd/user`, et les pilote par
`systemctl --user` — minuteurs data seulement, chaque `ExecStart` portant
`--user` pour que le minuteur tourne dans le mode. Leur nom finit par `-user`
(`backupsystem-backup-data-user.timer`, jamais `…-data.timer`) : deux
gestionnaires portent des unités de même nom, et ni `list-timers`, ni un journal,
ni un `ps` ne dit duquel il s'agit. `schedule install` et `schedule remove`
effacent aussi les noms d'avant le marqueur, pour qu'un compte planifié par une
version antérieure n'ait jamais deux minuteurs pour la même famille. Pour qu'ils
partent même compte déconnecté, un administrateur doit autoriser le linger une
fois : `loginctl enable-linger <compte>`.

Cette marque est définitive. Un dépôt créé ainsi n'est jamais écrit par root, et
un dépôt de machine ne s'ouvre jamais en `--user` : une sauvegarde de home qui
devient une sauvegarde de machine, c'est un nouveau dépôt, pas une conversion.
Les commandes ouvertes sont `init`, `config`, `backup`, `list`, `verify`,
`archive`, `delete`, `prune`, `restore`, `schedule`, `doctor`, `update` et
`tui` ; `chroot`, `server-setup` et `push` exigent root. En `--user`, la TUI
n'est qu'un lanceur : ses écrans n'offrent que la famille data, et `push` n'y
figure pas.

## Commandes

| Commande | Rôle |
|---|---|
| `init` | crée la configuration, les exclusions et l'identité de la destination |
| `backup` | crée un snapshot (`--only system|data` ; omettre pour les deux) |
| `restore` | restaure un snapshot, une partie ou un chemin |
| `list` | snapshots, parties, fichiers (`--json`) |
| `prune` | applique la politique de rétention — les deux arbres **actifs** sauf `--only` ; `--dry-run --json` rend le plan, une ligne par arbre |
| `verify` | contrôle l'intégrité d'un snapshot (structure, empreintes, échantillon) ; les **deux** arbres, sauf `--part` |
| `archive` | `tar.zst` + `.sha256` d'un snapshot — les **deux** arbres sauf `--part` |
| `push` | envoie les archives d'un snapshot vers un remote rclone — une par arbre sauf `--part` |
| `delete` | supprime un snapshot ou un arbre de celui-ci, le dépôt entier, les logs, les restaurations ou la configuration (`store` conserve le fichier) |
| `schedule` | installe l'ordonnancement — timers systemd, ou bloc cron là où systemd manque (système, root) |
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
│   └── lock                # verrou flock
└── <hôte>/
    └── snapshots/
        ├── system/                   # la machine : / sans les arbres de données
        │   ├── latest -> 2026-11-10T03-00-00+0100
        │   └── 2026-11-10T03-00-00+0100/
        │       ├── system/           # racine complète
        │       ├── meta/             # crontabs, paquets, services…
        │       ├── logs/             # backup.log, rsync.log.gz, progress.txt, changes.txt.gz, exclusions.txt
        │       └── manifest.env|json
        └── data/                     # les arbres de données seuls
            ├── latest -> 2026-11-10T03-00-00+0100
            └── 2026-11-10T03-00-00+0100/
                ├── data/home/        # un dossier par chemin de données
                ├── meta/             # summary.env, crontabs, minuteurs du compte, paquets
                ├── logs/             # les quatre mêmes, pour CETTE partie
                └── manifest.env|json
```

Un run sans `--only` écrit les deux arbres, un snapshot chacun, avec le même
identifiant. `--part system` lit l'arbre système, `--part data` l'arbre data ;
sans `--part`, la restauration traite les deux. `logs/rsync.log.gz` est compressé
à la source et **débarrassé de ses trames de progression** : `--info=progress2`
écrit une trame par mise à jour, et sur un run d'1 h 25 elles faisaient 99,9 % du
journal (79,7 Mio de trames autour de 37 lignes de sortie, 9,99 Mio une fois
compressé). Seule la dernière trame de chaque ligne est gardée ; le journal reste
la mémoire du run, et l'affichage en direct reçoit toujours toutes les trames.

`meta/` n'est pas une partie : il est toujours écrit, avec la famille qu'il
décrit — l'inventaire de la machine dans l'arbre système, et celui qu'un home
restauré a besoin de retrouver dans l'arbre data (compteurs, `root.conf`,
crontabs, paquets, et les minuteurs systemd du compte dans
`meta/systemd/timers-user-<compte>.list|.units`, relevés quand le bus de ce
compte répond).

Une sauvegarde est donc consultable et restaurable avec de simples `ls` et
`rsync -a snapshot/system/ /cible/` ; un fichier ou un dossier se restaure par
simple copie (`cp -a`) — ou avec `backupsystemNG restore`.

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
- `DATA_ROOT` : racine **absolue** des arbres de données (défaut `/home`). Elle
  doit exister et ne peut jamais valoir `/` : la racine entière n'est pas une
  famille de données.
- `DATA_PATHS` : les arbres de la famille data, nommés **relativement** à
  `DATA_ROOT`, séparés par des espaces (défaut `.`, la racine elle-même — donc
  tout `/home`). Le préfixe `./` et le `/` final sont facultatifs : `alice`,
  `./alice` et `alice/` désignent le même arbre. Chaque entrée doit
  exister, rester sous `DATA_ROOT` (liens résolus), ne pas utiliser `..`, et
  aucune ne peut en contenir une autre. Un nom de dossier contenant une espace
  n'est pas exprimable : le refus le dit.
- Les doublons sont ignorés ; deux entrées imbriquées sont **refusées** (le même
  arbre serait stocké deux fois).
- Aucune clé de source pour la famille système : c'est `/` par construction.
  Pour sauvegarder un système à l'arrêt, le monter, y entrer par chroot et y
  lancer l'outil.
- `EXCLUDE_SYSTEM` / `EXCLUDE_DATA` : listes de motifs rsync, créées par `init`.
- `BACKUP_SYSTEM` / `BACKUP_DATA` : les familles qu'un run écrit quand `--only`
  est absent (`--only` l'emporte toujours).
- Les clés renommées sont **refusées**, pas ignorées : `SOURCES`
  (`DATA_PATHS`), `EXCLUDE_FULL` (`EXCLUDE_SYSTEM`), `EXCLUDE_SPECIFIC` /
  `EXCLUDE_HOME` (`EXCLUDE_DATA`), `RSYNC_ARGS_FULL` / `RSYNC_ARGS_SPECIFIC`,
  `BACKUP_FULL` (`BACKUP_SYSTEM`), `RESTORE_DIR_ROOT` / `RESTORE_DIR_SPECIFIC`.
  `FULL_SOURCE` et `BACKUP_METADATA` ont disparu : la racine système est `/` par
  construction et les métadonnées sont obligatoires.
  L'ancienne clé `EXCLUDE_HOME` reste lue comme alias (migration silencieuse).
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
  sans marqueur est sauvegardé normalement. Chaque répertoire écarté est nommé
  dans le journal (`artefacts de compilation exclus (CACHEDIR.TAG) : 2
  répertoires — code/app/target, code/lib/target`), pas seulement compté. Les
  runtimes installés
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
  `logs/exclusions.txt` la liste de ce qui a été écarté, avec le **motif** qui a
  décidé de l'exclusion, plus un résumé dans le journal (« 137 entrées
  écartées »). Coût réel : une ligne par **répertoire** élagué — un dossier exclu
  n'étant pas parcouru, il n'y a pas une ligne par fichier.
- `EXCLUDE_SIZES` : `false` par défaut. À `true` seulement, la taille de chaque
  répertoire écarté est **mesurée** (`du` sur les seuls répertoires concernés) et
  ajoutée au rapport ; c'est ce qui permet le total en octets. À `false`, aucune
  mesure n'est faite : le rapport dit ce qui est exclu et pourquoi, pas combien
  cela pèse.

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
sudo backupsystem init --destination /var/backups --transport local
```

Changer la destination d'un dépôt **déjà configuré** n'est pas une
initialisation : `init --destination` demande alors confirmation (`--yes` pour
une exécution scriptée), parce que l'ancien dépôt devient orphelin et que
`latest`, `list` et `restore` pointent ailleurs. Une destination refusée ne
modifie rien : le fichier est validé sur une copie avant remplacement.

Il n'y a plus de booléen `REQUIRE_MOUNTPOINT` à régler : le contrôle vient de
`DEST_TRANSPORT`. En `mountpoint`, la destination peut vivre **dans** un volume
(`/media/NAS/backup` quand le volume est `/media/NAS`) ; ce qui est exigé, c'est
un volume monté là ou au-dessus **et** un système de fichiers autre que celui du
système — `/home` sur un sous-volume btrfs est un point de montage et pourtant le
même disque, donc refusé. Un montage absent arrête alors le run au lieu d'écrire
dans un dossier vide sur `/`. `doctor` applique la même règle et nomme le volume
trouvé. Sur un système de fichiers sans UUID (tmpfs, NFS/CIFS, exFAT), le
contrôle d'identité porte sur le device et le point de montage.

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
  attend une réponse qui ne viendra pas.
- Un snapshot interrompu (crash, coupure) n'a pas de manifeste : il est ignoré
  par `list`/`restore` et nettoyé au démarrage du prochain backup, verrou tenu.
- Un `Ctrl+C` ou un `SIGTERM` (arrêt du service) ne laisse pas ce résidu : le
  run efface sa ligne d'avancement, supprime le snapshot en cours, libère le
  verrou et sort en code 9 (annulé) — sans courriel d'échec, une interruption
  n'étant pas une panne.
- Toute suppression d'arborescence (snapshot interrompu, `prune`, `delete`)
  part en **parallèle**, huit fichiers à la fois : sur un dépôt réseau chaque
  entrée coûte deux allers-retours et NFS ne supprime pas en lot, donc
  100 000 fichiers prennent des minutes un par un. Huit flux en vol attaquent
  la latence au lieu de l'additionner ; `/` et le chemin vide sont refusés, et
  si la machine n'a pas d'outil de suppression parallèle, l'outil retombe sur
  un simple `rm -rf`.
- `--quiet` n'écrit **qu'une ligne** : la conclusion du run
  (`backupsystemNG: backup (data) 2026-11-26T18-08-37+0100 success: 6 files · 130.5 KiB · 5s`).
  Elle nomme les familles écrites — `(system, data)` quand les deux arbres ont
  tourné — pour qu'une ligne de journalctl dise à quel arbre elle appartient,
  sans avoir à relire la ligne de commande de l'unité.
  C'est ce que journalctl conserve d'un run minuté ; sans elle, un run terminé et
  un run qui n'a rien fait se ressemblaient. Utilisable tel quel en cron ou dans
  une unité systemd ; un run interactif affiche le bloc de synthèse et ne la
  répète pas.
- Les erreurs vont sur **stderr**, les sorties machine (`--json`) restent pures
  sur stdout.
- Tout ce que l'outil crée naît en **umask 0077** — manifestes, métadonnées, journaux,
  archives — sans réglage. Ce n'est pas une clé : une valeur permissive ne pourrait que
  l'affaiblir, et un minuteur part du 0022 de systemd. La seule exception voulue est
  `LOG_GROUP` : il ouvre les journaux du run et les manifestes à un groupe (fichiers en
  640, dossiers en 2750), jamais le contenu des snapshots. `meta/` en est exclu
  volontairement : 700 `root:root`, le groupe n'en apprend même pas les noms des
  crontabs, des listes de paquets et des environnements de shell qu'il porte. Les
  fichiers copiés gardent leurs propres modes : un secret lisible par tous le reste dans
  le snapshot.

## Restauration en deux temps : le système, puis les données

Une restauration complète tient en deux commandes, et c'est volontaire : on
restaure le **système** (il exclut `/home` par construction), on vérifie qu'il
démarre, puis on repose les **données**.

```bash
backupsystem restore --snapshot latest --part system --to /mnt/restore-system --mkdir
backupsystem restore --snapshot latest --part data   --to /mnt/restore-system
```

La seconde commande reconnaît une racine système restaurée à la présence de son
`etc/` et de son `usr/` : les données reprennent alors leur **chemin absolu**
dans cette racine (`…/restore-system/home/alice/…`), et le répertoire est créé au
besoin. Sur une cible qui ne porte pas de système, `--to` reste littéral :
l'arbre est posé à l'endroit demandé.

## Recouvrement des sources : le code l'exclut, pas vous

La partie system exclut **toujours** `/home` en entier et chaque entrée de
`DATA_PATHS`, par des motifs **ancrés** à la racine du transfert
(`--exclude=/home`, `--exclude=/srv/profiles`) : sans cela, chaque fichier du
home serait stocké deux fois, et un motif non ancré écarterait aussi
`/opt/srv/profiles` pour `/srv/profiles`.

L'exclusion est **calculée** à partir de la configuration, pas tenue à la main
dans `exclude-system.txt`, et elle s'applique **toujours** : un snapshot système
ne contient jamais les arbres de la partie data, quelles que soient les familles
demandées. Le contenu d'un snapshot reste ainsi prévisible.

Corollaire assumé : `backup --only system` ne sauvegarde rien de `/home`. Le run
le dit en nommant `/home` et chaque entrée — avertissement dans la sortie et
`WARNINGS=` dans le manifeste — plutôt que de produire une sauvegarde système
sans fichiers utilisateur sans un mot.

Ce que rien ne couvre est nommé aussi, une ligne par compte, jamais fatal :
un compte entièrement couvert reste silencieux, un compte partiellement couvert
dit ce qui l'est (`/home/user1/Documents` seul, par exemple), un compte non
couvert est nommé. `WARN_UNCOVERED_HOME=false` tait ces lignes.

Le manifeste l'inscrit (`SYSTEM_EXCLUDES=data`), et `restore --part system`
avertit que la partie est alors complémentaire : restaurer `system` seul donne un
système sans `/home`.

## Verrou : un run à la fois

En transport `local` ou `mountpoint`, le verrou est un `flock` : le noyau le
relâche à la mort du processus, il ne peut pas rester.

En transport `ssh`, c'est un répertoire créé sur le serveur d'un seul coup,
donc il **survit** à un run tué. Sa reprise est une décision, pas une déduction :

- reprise automatique si le détenteur est **cette machine** et que son pid a
  disparu — c'est une preuve, pas une croyance ;
- refus sinon, avec l'hôte, le pid et l'heure du détenteur ;
- `--break-lock` lève le verrou sans rien supprimer d'autre.

```bash
sudo backupsystem backup --break-lock   # run tué la nuit dernière, machine relancée
```

## Transport : le montage, ou rsync sur le serveur

`DEST_TRANSPORT` dit **comment la destination est atteinte** — et, pour `local`
et `mountpoint`, qui écrit les données.

- `mountpoint` (défaut) : `DESTINATION` doit être un point de montage, vérifié
  avant chaque verrou. Un NAS non monté est refusé au lieu d'être écrit dans le
  répertoire vide qui reste sur le disque racine.
- `local` : chemin de ce système, montage ou pas (dossier sur `/`, disque
  branché). Aucune exigence de montage ; avertissement si c'est le disque
  système.
- `ssh` : les données sont écrites par un rsync qui tourne sur le serveur.

| | `mountpoint` (défaut), `local` | `ssh` |
|---|---|---|
| qui écrit | rsync sur cette machine, à travers `DESTINATION` | rsync lancé **sur le serveur** (`SSH_HOST`) |
| propriétaire / groupe | une requête NFS par entrée, refusable (`chown`/`chgrp` en `EINVAL`) | appels système locaux du serveur |
| `-A` | dépend du type de FS du montage | ACL POSIX du FS du serveur |
| `-X` | `user.*` seulement, et en NFS 4.2 | `user.*` et `security.*` (le rsync distant est root) |
| coût par fichier | plusieurs allers-retours réseau | le serveur écrit en local, le réseau ne porte que le flux |

Le gain n'est pas théorique : sur un dépôt de dizaines de milliers de petits
fichiers, le transport `local` paie un aller-retour **par attribut et par
fichier**, là où `ssh` n'en paie aucun.

```ini
DEST_TRANSPORT="ssh"
SSH_HOST="backup@nas.lan"
SSH_RSYNC_PATH="sudo rsync"    # root côté serveur : sans ça, pas de chown
SSH_OPTS=""                     # ex. "-i /root/.ssh/backup"
```

Il n'y a **aucune vue locale** en `ssh` : `DESTINATION` est ignoré, `SSH_PATH`
est la racine, et manifestes, journaux, verrou, `latest` et les contrôles passent
tous par le canal ssh. Plus rien ne compare deux chemins — il n'y en a plus deux.
Ce que le préflight vérifie, c'est que le serveur atteint cette racine et que
`SSH_RSYNC_PATH` y fonctionne (la règle sudoers) ; sinon le run s'arrête (code 3)
au lieu d'écrire ailleurs en silence.

Côté serveur, **quatre** règles `sudoers` sont nécessaires — `prepare-nas.sh`
les installe et les valide :

```
backup ALL=(root) NOPASSWD: /usr/bin/rsync
backup ALL=(root) NOPASSWD: /usr/local/sbin/bsng-verify
backup ALL=(root) NOPASSWD: /usr/local/sbin/bsng-rmtree
backup ALL=(root) NOPASSWD: /usr/local/sbin/bsng-lock
```
Elles servent le transfert, les empreintes, les suppressions (`prune`, `delete`,
nettoyage des snapshots interrompus) et le verrou : une suppression par NFS coûte
deux allers-retours par entrée.

`init` demande aussi sa `--version` au rsync distant, sans jamais réclamer de
mot de passe (ssh en `BatchMode`) : une clé ou un compte qui ne fonctionnerait
pas échoue là, et non au premier backup.

### Choisir la destination

Par ordre, du meilleur au moins bon :

| | transport | pourquoi |
|---|---|---|
| 1 | `ssh` | rsync tourne **sur le serveur** : propriétaires, modes, ACL et liens durs passent par ses propres appels système, et le réseau ne transporte que le flux. Le plus rapide sur beaucoup de petits fichiers. |
| 2 | `mountpoint` sur **NFS** | complet et correct, mais chaque attribut coûte un aller-retour, et l'export doit être en `no_root_squash` sinon `rsync -a` échoue sur `chown`. |
| 3 | `local` | un second disque de cette machine, ou un disque externe qui reste branché. |
| — | CIFS/SMB | **refusé** : SMB2 ne transporte pas de métadonnées POSIX et le serveur réécrit les modes (voir ci-dessous). |
| — | FAT, exFAT, NTFS | **refusés** : aucun propriétaire, des modes inventés depuis les options de montage. |

Le système de fichiers qui porte le dépôt doit être POSIX — **ext4, xfs, btrfs,
zfs** (ou tout système qui stocke propriétaires, modes et attributs étendus).
NTFS et exFAT ressemblent à des disques et se comportent comme un dossier
partagé : à réserver à `archive --output`, pas à un dépôt.

### Pourquoi un partage CIFS/SMB ne peut pas héberger un dépôt

SMB2/3 ne transporte aucune métadonnée POSIX : une ouverture ou une création ne
dit rien de l'uid, du gid ni du mode. Le serveur ne peut attribuer un objet qu'à
l'utilisateur de la **session**, et les modes qu'il stocke viennent des
`force create mode` / `force directory mode` du partage. Mesuré sur un partage
Samba 4.x monté avec `credentials=`, un fichier créé en `0640` par le client :

| options de montage | mode relu par le client | mode stocké par le serveur |
|---|---|---|
| `noperm,file_mode=0666` | 640 | **0666** |
| + `modefromsid` | 640 | **0766** |
| + `modefromsid` + `vfs objects = acl_xattr` + `acl_xattr:ignore system acls` | 640 | **0666**, et aucun `security.NTACL` écrit |

Deux conséquences, qu'aucun réglage côté client ne corrige :

- le mode stocké n'est jamais celui que rsync a posé : un `~/.ssh/id_ed25519`
  restauré revient lisible par tous. C'est pourquoi un arbre `data` est refusé
  lui aussi, pas seulement `system` ;
- le client **ne le voit pas** : avec `modefromsid` il relit exactement ce qu'il
  a demandé pendant que le serveur stocke autre chose. Aucune sonde lancée sur
  cette machine ne distingue un bon partage d'un mauvais, d'où un refus sans
  condition : `init` **refuse la configuration**, le préflight refuse de nouveau
  avant le premier octet (un montage peut changer après `init`), et `doctor`
  signale un échec.

Les liens durs, eux, fonctionnent sur SMB (mesuré : même inode, 2 liens côté
serveur) : l'objection ne porte pas sur la place occupée, mais sur ce qu'une
restauration rend.

Ce pour quoi un partage est bon : `archive --output` sur le montage — un
`.tar.zst` et son `.sha256`, dont les métadonnées vivent dans l'archive et non
dans le partage.

Utiliser `--transport ssh` (rsync tourne alors sur le serveur, propriétaires et
modes posés par ses propres appels système) ou un montage NFS quand c'est le NAS
qui doit porter le dépôt.

### Archives chiffrées (`age`)

Une archive est ce qui SORT de la machine — un partage, une clé USB, un remote
cloud — donc le seul artefact qui vaille d'être chiffré. `AGE_KEY` nomme un
fichier de clés **publiques**, une par ligne : un destinataire age (`age1…`) ou
une clé publique SSH. Vide = pas de chiffrement.

    age-keygen -o ~/.config/bsng/backup.key                  # une fois, puis à l'abri
    age-keygen -y ~/.config/bsng/backup.key > ~/.config/bsng/backup.pub
    backupsystem config set AGE_KEY "/home/you/.config/bsng/backup.pub"

Avec `AGE_KEY`, `archive` écrit `<arbre>-<id>.tar.zst.age` et son `.sha256`, et
le clair ne touche jamais le disque : `tar` envoie son flux zstd dans `age` en
une seule passe, donc un `tar` qui échoue au milieu ne peut pas être masqué par
le dernier étage. L'empreinte porte sur le fichier **chiffré**, celui qui
voyage.

    tar -C /srv --acls --xattrs -I 'zstd -T0 -10' -cf - <snapshot> |
        age -R <AGE_KEY> > <snapshot>.tar.zst.age

`archive --no-encrypt` laisse une archive en clair même quand `AGE_KEY` est posé
(le run le dit sur la console) ; ce n'est pas un changement de configuration —
le run suivant rechiffre.

`push` envoie la forme chiffrée quand elle existe, et sinon avertit — une ligne,
avec l'archive et le remote — parce que le fournisseur peut lire un `.tar.zst`.
`UNENCRYPTED_PUSH` décide : `warn` (défaut), `refuse` (code 7), `allow`.

**Restaurer une archive chiffrée est manuel, volontairement** : il faut la clé
privée, qui n'est par définition pas sur la machine qui a fait la sauvegarde.

    age -d -i ~/.config/bsng/backup.key -o /tmp/a.tar.zst a.tar.zst.age
    tar -xf /tmp/a.tar.zst -C /mnt/restore-system

`backupsystem list archives` liste les fichiers d'archive du répertoire de
sortie, du plus récent au plus ancien, avec taille, date et chiffrement.
`backupsystem archive --test FILE` en décompresse une dans `~/.cache/testbsng`
(vidé au préalable) pour prouver qu'elle se restaure ; une archive chiffrée
`.age` exige sa clé privée, passée avec `--key FILE`. Dans l'interface
interactive, **Archiver** propose désormais trois actions : afficher les
archives, en créer une, en tester une.

`age` refuse les clés SSH `ecdsa` (ed25519 et RSA passent) ; une clé privée
nommée dans `AGE_KEY` est refusée par la vérification de configuration, qui dit
où elle doit rester.

### Éprouver un transport en quelques secondes

`backup --sample N` écrit un snapshot de **test** au lieu d'une sauvegarde : au
plus `N` fichiers ordinaires par arbre, tirés au hasard, chacun de moins de
10 Mio. Tout ce qui suit travaille dessus à pleine vitesse — `verify`, `list`,
`restore`, `prune`, `archive`, `push` — parce que c'est un vrai snapshot :
manifeste, métadonnées et empreintes complètes (le drapeau les ajoute, sans quoi
`verify` n'aurait rien à lire).

L'identifiant porte le tag `sample` et le run le dit sur la console : un tel
snapshot ne peut pas se confondre avec une sauvegarde.

    sudo backupsystem backup --only data --sample 10
    sudo backupsystem verify --part data --snapshot latest
    sudo backupsystem restore --part data --to /var/tmp/essai --yes

## Attributs étendus et ACL : ce qui survit selon la destination

`-X` recopie les xattrs, `-A` les ACL POSIX. Les deux coûtent au moins un
aller-retour par fichier sur un dépôt réseau, et tout n'est pas stockable
partout — d'où deux règles distinctes.

### `-A` : dépend du type de système de fichiers, jamais de la version

| Destination | ACL POSIX |
|---|---|
| ext2/3/4, xfs, btrfs, tmpfs, jfs, ocfs2, gfs2 | oui |
| zfs (selon activation des ACL) | souvent |
| NFS v2 / v3 | non — protocole sans ACL |
| NFSv4 (4.0, 4.1, 4.2) | non — NFSv4 transporte **son** modèle d'ACL (celui de Windows), que le client Linux ne traduit pas depuis POSIX |
| CIFS / SMB | non — ACL Windows, pas POSIX |
| vfat, exfat, ntfs-3g, sshfs, rclone, la plupart des FUSE | non |

Sur NFS, le refus est **structurel** : aucune montée de version ne le débloque.
`rsync -aA` sort alors en **code 23** (`set_acl_file_at: Operation not
supported`) après avoir payé un aller-retour par fichier pour un refus.

`-A` n'est donc **pas demandé par défaut** (`RSYNC_ARGS_FULL="-HXS"`) : sur un
poste de bureau il n'y a rien à copier — 0 entrée avec ACL mesurée sur
`/home`, `/etc`, `/srv`, `/opt`, `/var` d'une installation Arch ordinaire. Qui a
réellement des ACL POSIX et une destination locale peut l'ajouter ; le code le
retire alors automatiquement si la destination est réseau (`nfs`, `nfs4`,
`cifs`, `smb3`, `smbfs`, `fuse.sshfs`, `fuse.rclone`), et la décision est écrite
dans le journal.

### `-X` : dépend du type **et**, pour NFS, de la version négociée

| Destination | xattrs `user.*` |
|---|---|
| ext2/3/4, xfs, btrfs, tmpfs | oui |
| NFS v2 / v3 | non — aucun protocole d'attributs nommés |
| NFSv4.0 / 4.1 | non — les attributs nommés n'existent qu'en 4.2 |
| NFSv4.2 | oui, si le serveur implémente RFC 8276, client Linux ≥ 5.9, fichier régulier dont on est propriétaire |
| CIFS / SMB | variable (EAs côté serveur), souvent non |
| vfat, exfat, sshfs, rclone | non |

La différence de nature avec `-A` : ici la version compte, et **la capacité du
serveur ne se découvre qu'à l'exécution**. Un montage 4.2 négocié sur un serveur
sans attributs nommés échoue quand même ; rsync sort en code 23, que
backupsystemNG traite comme un avertissement non bloquant
(`success_warnings`) — la sauvegarde reste restaurable.

`-X` n'est donc demandé que là où il peut aboutir : il est **retiré
automatiquement** quand la destination est un montage NFS antérieur à 4.2
(`vers=` lu dans les options du montage), ou un système qui ne stocke pas
d'attributs (vfat, exfat, sshfs, rclone). Sur v3 et v4.0/4.1, c'est un
aller-retour par fichier pour un `EOPNOTSUPP` garanti. La décision est écrite
dans le journal.

### SELinux : recalculer plutôt qu'archiver

Sur une distribution étiquetée (Fedora, RHEL, CentOS), perdre l'étiquette
`security.selinux` d'un fichier ne dégrade pas les permissions : il casse le
service qui s'en sert. Le client NFS ne transporte pas `security.*`, même en
4.2 — une sauvegarde vers un NAS perd donc les étiquettes, quelle que soit la
version négociée.

Les étiquettes ne sont **pas** archivées fichier par fichier : ce serait des
centaines de milliers de lignes, et la politique sait les recalculer. Ce qui est
archivé, c'est ce qu'elle ne sait pas reconstruire :

```
meta/selinux/status.txt     mode (getenforce), version de politique, date
meta/selinux/semanage.txt   règles locales — fcontext personnalisés, booléens,
                            ports étiquetés (semanage export, quelques lignes)
```

À la restauration, si la machine cible est étiquetée, backupsystemNG rappelle
la commande de relabeling ; avec `SELINUX_RELABEL="true"` il exécute lui-même
`restorecon -R` sur l'arborescence restaurée. Les règles locales ne sont jamais
importées d'office : `semanage import` modifie la politique du système entier,
c'est une décision d'administrateur.

Pour une restauration de la partie `system` dans une racine système, il y a mieux
que `restorecon` : poser le fichier `.autorelabel` à la racine de la cible. Au
démarrage suivant, l'unité `selinux-autorelabel.service` relabelle tout le
système **avec la politique de la cible** et ses propres `file_contexts` — alors
qu'un `restorecon -R` lancé depuis la machine vivante applique *sa* politique.
backupsystemNG le pose donc, mais seulement quand les conditions sont réunies :

```
la source était étiquetée        meta/selinux/status.txt présent dans le snapshot
la cible est une racine système  elle porte etc/ et usr/
ce n'est pas le système courant  une restauration dans / exige un geste manuel
la cible sait le lire            usr/lib/systemd/system/selinux-autorelabel.service
```

Sinon il le dit : un marqueur posé sur une cible qui ne porte pas `policycoreutils`
ne servirait à rien. En `--dry-run`, le marqueur est annoncé mais pas écrit.

### Ce qui est enregistré même quand la copie ne peut pas le porter

Les capacités de fichier (`setcap`) ne traversent pas un dépôt NFS. Elles sont
donc relevées à part dans `meta/capabilities.txt`. Le parcours est borné aux
emplacements où un exécutable peut vivre — système, `~/.local/bin`, `~/bin` et
répertoires visibles de chaque compte, plus `CAP_ROOTS` — et jamais à l'arbre
entier : `getcap -r /` ne termine pas en deux minutes là où cette liste prend
un dixième de seconde. Les couches d'images de conteneurs et les caches sont
exclus. Bornes d'origine :
`/usr/bin`, `/usr/sbin`, `/usr/lib`, `/usr/libexec`, `/usr/local/bin`,
`/usr/local/sbin`, `/bin`, `/sbin`, `/opt`. Les capacités relevées sont
**rejouées automatiquement** à la fin d'une restauration `system`. `--no-capabilities` s'en passe.

## Codes de sortie

| Code | Signification |
|---|---|
| 0 | succès |
| 1 | échec inattendu (erreur interne, journal ou dépôt volatil) |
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
backupsystem --user tui          # le dépôt du compte : aucune élévation
```

Menus Gum avec glyphes Nerd Font, mêmes actions que la CLI (aucune logique
dupliquée : chaque choix appelle la commande correspondante) :

```
󰒓  backupsystemNG 2.7.1 — machine
╭──────────────────────────────────────╮
│   Sauvegarder                        │  choix des parties, tag, empreintes, dry-run
│   Restaurer                          │  snapshot, partie, source, cible
│   Snapshots                          │  tableau : id, statut, taille, fichiers, latest · en supprimer un
│   Vérifier                           │  structure, empreintes complètes ou échantillon
│   Élaguer                            │  politique du fichier, aperçu avant suppression
│   Archiver                           │  tar.zst + SHA-256
│   Envoyer vers le cloud              │  rclone
│   Planification                      │  état, aperçu, installer, supprimer les timers
│   Initialiser un dépôt               │  destination, transport déduit, identité
│   Configuration                      │  afficher, vérifier, éditer, nouveau, charger
│   Diagnostic                         │  doctor
│   Quitter                            │
╰──────────────────────────────────────╯
```

Détails :

- **Le mode dans l'en-tête** : le titre le nomme et le cadre le suit — bleu pour
  `--user` (le dépôt du compte), rose pour la machine (root). Le curseur des
  menus prend la même couleur, d'une seule source : le cadre et la sélection ne
  se contredisent jamais.
- **Initialiser depuis l'interface** : sur une machine ou un compte sans
  configuration, la TUI ne s'arrête plus sur « configuration file not found » —
  elle propose de la créer, demande le répertoire du dépôt, déduit le transport
  de ce chemin (un volume monté ⇒ `mountpoint`, le disque du système ⇒ `local`,
  même règle que le préflight) et lance `init`. Le même écran est au menu
  (« Initialiser un dépôt »), où il peut aussi faire pointer une configuration
  existante vers un autre dépôt — le garde de la CLI (« remplacer la
  destination ? ») demande toujours avant d'orpheliner l'ancien.
- **Créer un fichier de configuration depuis l'interface** : l'écran
  « Configuration » a gagné « Nouveau fichier… » — un nom (le suffixe `.conf`
  est ajouté), le transport choisi dans une liste (`local`, `mountpoint`,
  `ssh`), puis la destination, testée avant d'ouvrir le fichier : un chemin
  absent, un volume non monté ou un serveur injoignable est refusé avec sa
  cause. Quand la destination répond, ses valeurs sont écrites dans le gabarit
  livré du mode avant l'ouverture de l'éditeur, puis la session propose de
  charger le fichier (réponse « non » par défaut : la session ne se déplace pas
  sans qu'on le dise). Un nom qui existe déjà est refusé au lieu de devenir
  silencieusement « Modifier ». En `--user`, le fichier semé est celui du
  compte : le gabarit machine porte `DATA_ROOT="/home"`, passait
  `config check` et n'échouait qu'au premier `backup`.
- **Un minuteur à la fois** : l'écran de planification liste les minuteurs
  réellement installés pour cette configuration et laisse choisir lesquels
  désarmer et retirer (`x` pour cocher, entrée pour valider) — le retrait de
  toute la planification reste là, une entrée plus bas.
- **Un snapshot se supprime depuis l'écran des snapshots** : après le tableau, il
  propose les snapshots du dépôt, du plus récent au plus ancien, une entrée par
  snapshot même quand les deux arbres le portent, et supprime celui qu'on choisit
  après une seule confirmation. La suppression en masse (`delete backups all`,
  `store`) reste dans la CLI, là où le nom du dépôt doit être retapé.
- **Élévation** : lancée sans root, la TUI se ré-exécute une fois via `pkexec`
  (agent polkit d'Omarchy, empreinte) en conservant `--config`/`--config-dir`.
  En `--user` rien n'est élevé : le processus reste celui du compte, chaque
  commande relancée porte `--user` et la configuration du compte, les écrans
  n'offrent que la famille data, et « Envoyer sur le cloud » ne figure pas au
  menu (`push` exige root).
- **Nerd Font** : les glyphes sont des icônes Font Awesome de la plage PUA,
  stables dans Nerd Fonts v3. `--ascii` ou `BSNG_TUI_PLAIN=1` les remplace par
  des repères texte.
- **Planification** : le menu montre les calendriers du fichier avant de
  demander quoi que ce soit, puis propose de les utiliser ou de les saisir à la
  main (vide = pas de minuterie pour ce travail). Un fichier sans aucun
  calendrier passe directement à la saisie, et un plan qui n'installe ni ne
  retire rien n'est pas suivi d'une question « installer ? ». `Élaguer` suit la
  même règle : la politique vient de la configuration ; quand elle garde tout,
  la TUI le dit et renvoie au fichier au lieu de redemander des chiffres.
- **Langue** : les menus, questions et messages de la TUI suivent
  `TUI_LANGUAGE` (`auto` = la locale, `fr`, `en`). Seule la TUI est traduite :
  la CLI, le journal du run et les pages de manuel restent en anglais, si bien
  qu'un run lancé depuis le menu se lit exactement comme un run lancé depuis un
  terminal. Une clé absente d'une traduction retombe sur l'anglais, jamais sur
  un nom de clé.
- **Annulation** : `Esc` à chaque étape ramène au menu, sans rien exécuter.
- **Sorties longues** (`list`, `doctor`, `schedule show`, aperçu d'élagage) dans
  le pager de Gum.

## Vérification

`verify` contrôle un snapshot sans dépendre de l'état actuel des sources :

```bash
sudo backupsystem verify                              # intégrité (empreintes enregistrées)
sudo backupsystem verify --health                     # structure + lecture d'un échantillon
sudo backupsystem verify --snapshot 2026-11-09T03-00-00+0100
sudo backupsystem verify --sample 200                 # 200 empreintes
sudo backupsystem verify --snapshot all               # tout le dépôt
sudo backupsystem verify --json
```

`--snapshot all` parcourt le dépôt entier — les deux arbres, ou celui que nomme
`--part` —, du plus récent au plus ancien, et se ferme sur un bilan :
`verify all 12 snapshots · 11 verified, 1 failed · 3m12s`. Un snapshot sans
empreintes y est nommé et sauté plutôt que d'arrêter le parcours : un vieux
snapshot ne doit pas rendre la commande inutilisable sur un dépôt qui a de
l'histoire. Le code 10 reste réservé aux snapshots réellement en échec ou
illisibles. Avec `--json`, le parcours rend un seul document : une entrée par
snapshot, plus `count`, `verified`, `failed`, `skipped` et `errors`.

Deux contrôles, et ils ne disent pas la même chose :

- **`verify`** — intégrité. Il compare le snapshot à `checksums.sha256`, écrit
  au moment de la sauvegarde. C'est le seul mode qui détecte une corruption
  silencieuse. **Sans empreintes il refuse** (code 4) et nomme les deux
  remèdes : `backup --checksums` pour en produire, `verify --health` pour le
  contrôle léger. Un repli silencieux sur la lisibilité donnerait un
  « vérifié » qui ne parle pas de la même chose.
- **`verify --health`** — structure et lisibilité : manifeste cohérent,
  `STATUS=success`, parties annoncées présentes, et lecture réelle de fichiers.
  En ssh l'échantillon est tiré sur le serveur (seuls les fichiers retenus
  traversent le réseau) et rapatrié borné : 8 Mio par fichier, 32 Mio au total.
  Le rapport rapporte le compte lu au compte demandé quand l'arbre a moins de
  fichiers que l'échantillon (`files read: 254 of 300 asked`).
  Détecte un disque qui lâche, une NFS qui rend des erreurs, un dossier de
  partie disparu. Ne détecte pas une corruption silencieuse — et le rapport le
  dit : « structure + lisibilité (--health) ».

Les empreintes se règlent par `CHECKSUMS` : `false` (défaut), `random`
(échantillon borné par un budget), `full` (tous les fichiers).
`backup --checksums` force `full` pour un run.

`CHECKSUM_SAMPLE` fixe ce budget : `512M` par défaut, `5G` pour un contrôle
large, `0` pour tout lire. On tire au hasard **jusqu'à épuisement du budget**,
avec un plafond de 32 Mio par fichier — le coût ne dépend donc ni de la taille du
snapshot ni de ce que le hasard trouve, et `verify` annonce le volume couvert et
sa part : « 100 empreintes — 512 Mio sur 41 Gio (1,2 %) ».

Le coût est une lecture intégrale du snapshot, une fois par sauvegarde :

- **local** : de l'ordre de 2 Gio/s (mesuré sur un MacBook Pro Apple Silicon) ;
  un disque mécanique est plus lent, sans changer la nature du contrôle ;
- **point de montage réseau (NFS, CIFS)** : la vitesse du lien, puisque tout le
  snapshot traverse le réseau — à 70 Mio/s, comptez ~14 s par Gio ;
- **transport ssh** : le calcul tourne **sur le serveur**, avec le programme
  `bsng-verify` installé par `prepare-nas.sh` — rien ne remonte, et la lecture
  se fait à la vitesse de son disque. C'est ce qui rend `CHECKSUMS` utilisable
  sans monter le volume.

`doctor` affiche ce coût pour la destination configurée.

Code de sortie `10` si un contrôle échoue, ce qui rend la vérification
utilisable depuis un timer ou un monitoring.

## Restauration : disposition d'origine ou arbre aplati

La sauvegarde est une image **fichier** : rsync traverse chaque point de montage
et fusionne tout dans un seul arbre (aucun `-x`). Une restauration dans un
dossier écrit donc `/boot/efi` sur la racine et fond `/home` ou `/var` dans `/`.

`restore` lit l'`fstab` du snapshot et annonce la disposition avant de restaurer
— puis laisse choisir :

```bash
sudo backupsystem restore --to /mnt/restore --mkdir --part system          # demande
sudo backupsystem restore --to /mnt/restore --mkdir --part system --layout=smart
sudo backupsystem restore --to /mnt/restore --mkdir --part system --layout=flat
```

- `--layout=auto` (défaut) : affiche la disposition, demande, et **monte les
  partitions existantes sous la cible** si vous validez. La restauration se fait
  alors dans la disposition d'origine : `/boot` sur sa partition, l'ESP sur la
  sienne, etc. Sans terminal, il aplatit et le dit.
- `--layout=smart` : **exige** la disposition d'origine. Si un périphérique
  annoncé par l'`fstab` est absent, il refuse (code 4) en le nommant — un
  système à moitié fidèle serait pire qu'un arbre franchement plat.
- `--layout=flat` : assume l'arbre aplati, et l'annonce.

Les partitions montées pour la restauration sont **démontées à la sortie**, y
compris sur Ctrl-C. Un périphérique déjà monté ailleurs (l'ESP du système en
cours, par exemple) fait refuser `smart` : écrire au mauvais endroit serait pire.

Les entrées `swap`, `tmpfs`, réseau et `bind` ne sont pas des partitions à
remonter : elles sont écartées et la restauration ne les touche pas.

### Les scénarios de restauration, et ce que l'outil en fait

| situation | comportement |
|---|---|
| dossier vide, partitions d'origine présentes | `auto` propose de les monter ; `smart` l'exige |
| racine **btrfs** avec sous-volumes | la racine est montée elle aussi (`subvol=@`), les options viennent du montage réel (`meta/mounts.txt`), pas de l'`fstab` |
| partition **recréée** (UUID neuf) | reconnue par le type et la **capacité** : les données du snapshot doivent tenir, pas la taille de la partition d'origine ; l'`fstab` de la destination est réécrit, l'original gardé en `fstab.avant-restauration` |
| planchers de taille | `/boot` : 2 Gio quel que soit le contenu (noyaux à venir) ; ESP sur `/boot/efi` : 250 Mio ; un ESP monté sur `/boot` retombe donc sur 2 Gio. Les distributions diffèrent — `/boot`+`/boot/efi`, ESP seule, ou `/boot` seule : c'est l'`fstab` qui décide, rien n'est supposé |
| chemin `/dev/…` explicite et absent | pas de substitution : il est refusé (conteneur LUKS/LVM à ouvrir, ou `--layout-map`) |
| système d'origine sur **LVM** / **LUKS** / RAID | détecté à la sauvegarde (`meta/storage.txt`, via `lsblk` `TYPE=lvm\|crypt\|raid`), annoncé **avant** la restauration : recréer les volumes (`vgcreate`/`lvcreate`) et activer les conteneurs (`cryptsetup luksFormat` puis `open`) d'abord — l'en-tête LUKS n'est pas dans la sauvegarde, qui ne contient que des fichiers |
| plusieurs partitions assez grandes | refus, avec la liste : l'outil ne devine pas. `--layout-map '/boot=/dev/sdb1'` tranche |
| conteneur **LUKS/LVM fermé** (`/dev/mapper/…` absent) | refus nommant le remède (`cryptsetup open`, `vgchange -ay`) |
| restauration **en place** (`--to / --in-place`) | rien à monter : la disposition est déjà celle du système en cours |
| `--part data` | pas de disposition : des arbres de données ne sont pas des systèmes |
| espace insuffisant dans la cible | refus **avant** d'écrire, avec les deux chiffres (`--force` pour passer outre) |
| disque neuf, sans partitions | hors périmètre : c'est la restauration au disque (repartitionnement), pas encore implémentée |
| restauration interrompue | fichiers déjà écrits conservés, message explicite, montages défaits |

La suite automatique n'éprouve pas un montage **réel** : les tests n'ont pas le
droit de formater un système de fichiers. Recette manuelle, sur une partition de
test :

1. créer une image de 64 Mio, l'attacher en boucle, la formater en ext4, la
   détacher — c'est le seul geste que l'agent ne fait pas ;
2. déclarer ce périphérique `/dev/loopN` sur `/boot` dans l'`fstab` du snapshot ;
3. `restore … --layout=smart`, puis vérifier deux choses : `mount` ne montre plus
   rien sous la cible (tout a été démonté), et le périphérique de test contient
   bien les fichiers de `/boot`.

## Complétions

- **zsh** : `share/completions/_backupsystem` (commandes, options, valeurs closes)
- **bash** : `share/completions/backupsystem.bash` (mêmes valeurs ; `--snapshot`
  propose les identifiants réels, et retombe sur `latest` si le dépôt est
  injoignable)

`make install-completion` installe les deux, aux emplacements attendus
(`share/zsh/site-functions`, `share/bash-completion/completions`).

## Réparer un système restauré : chroot

Une restauration rend les fichiers ; pour agir dessus (réinstaller un amorceur,
remettre un mot de passe, réparer des paquets), il faut un shell **dans** cet
arbre, avec `/proc`, `/sys`, `/dev` et `/dev/pts` en place.

```bash
sudo backupsystem restore --snapshot latest --part system --to /mnt/restore --mkdir --chroot
sudo backupsystem chroot --to /mnt/restore          # y revenir plus tard
sudo backupsystem chroot --to /mnt/restore --shell /bin/sh
```

- les pseudo-systèmes sont montés par l'outil, et **démontés à la sortie** (y
  compris sur Ctrl-C) : on enchaîne ses commandes dans le shell, pas dehors ;
- `/etc/resolv.conf` n'est pas copié : l'arbre reste tel qu'il a été restauré ;
- refus si la cible n'est pas un système (`/bin/sh` absent), si c'est `/`, ou si
  des systèmes de fichiers y sont déjà montés (`--force` pour passer outre) ;
- avertissement si l'architecture restaurée n'est pas celle de la machine.

## Automatisation : systemd, pas de cron

Les unités sont **générées** par la CLI (une seule source de vérité) et
installées en **system-level** dans `/etc/systemd/system` :

```bash
sudo backupsystem schedule install                     # système hebdo 03:00, data quotidien 02:00, élagage après chacun
sudo backupsystem schedule install --daily 03:30       # les deux calendriers de sauvegarde à 03:30
sudo backupsystem schedule install --calendar "Mon,Thu *-*-* 05:15"
sudo backupsystem schedule install --no-prune          # sauvegardes seulement
sudo backupsystem schedule install --archive-calendar "*-*-1,15 04:30"   # + archive et envoi, deux fois par mois
sudo backupsystem schedule install --dry-run           # le plan seul : aucune unité, aucune minuterie activée
sudo backupsystem schedule install --prune-calendar-system ""   # cette minuterie seule éteinte
sudo backupsystem schedule show                        # aperçu des unités, sans rien écrire
sudo backupsystem schedule status                      # état des timers
sudo backupsystem schedule remove                      # désactive et supprime
sudo backupsystem schedule remove --timer backup-data  # … seulement ce minuteur
```

Un travail peut être re-décidé pour un run sans toucher au fichier :
`--backup-calendar-system`, `--backup-calendar-data`,
`--prune-calendar-system` et `--prune-calendar-data` nomment chacun un
calendrier, et une valeur **vide** retire cette minuterie-là seulement.
`--dry-run` affiche le plan sans rien toucher : aucune unité écrite, aucune
minuterie activée.

`schedule remove` seul est « tout ou rien » : toutes les minuteries de cette
configuration sont désarmées et effacées. `--timer NAME` le restreint à celles
qu'on nomme — `--timer backup-data --timer archive`, en forme courte ou en nom
d'unité, avec ou sans `.timer` — et `--dry-run` liste alors ce qui partirait
sans rien toucher. Un nom que cette configuration ne possède pas est refusé
(code 2) au lieu d'être deviné : une faute de frappe ne doit pas retirer le
minuteur de quelqu'un d'autre.

Ce qui est généré : quatre unités, une paire par famille —
`backupsystem-backup-system.{service,timer}`, `backupsystem-prune-system.{...}`,
`backupsystem-backup-data.{service,timer}`, `backupsystem-prune-data.{...}`.
Chaque service porte `--only system` ou `--only data` : une unité ne touche
jamais l'arbre de l'autre. Les calendriers viennent de
`SCHEDULE_SYSTEM_CALENDAR`, `SCHEDULE_DATA_CALENDAR`, `PRUNE_SYSTEM_CALENDAR`
et `PRUNE_DATA_CALENDAR`. Avec plusieurs fichiers de configuration, le nom des
unités porte celui du fichier pour lequel elles ont été installées (`local.conf`
→ `backupsystem-backup-system-local`) ; la configuration par défaut
`backupsystemNG.conf` garde les noms nus, si bien qu'une installation n'écrase
jamais l'autre. En `--user`, tout nom finit par `-user` (voir *Sans root*
ci-dessus) : les deux gestionnaires ne partagent jamais un nom. Une unité
n'existe que si **son** calendrier est
renseigné : laisser `SCHEDULE_DATA_CALENDAR` vide n'installe aucun timer de
sauvegarde data (et retire celui qui existerait), si bien qu'une configuration
qui n'en déclare que quelques-uns n'installe que ceux-là. Une famille désactivée
(`BACKUP_SYSTEM=false` / `BACKUP_DATA=false`) ne reçoit aucune des deux unités :
cette configuration n'écrit pas cet arbre, elle n'a donc rien à y élaguer. `Persistent=true` rattrape un run manqué
après extinction, `RandomizedDelaySec` évite que tout le parc démarre à la même
seconde, `Nice`/`IOSchedulingClass=idle` limitent l'impact.

Une cinquième paire, `backupsystem-archive.{service,timer}`, lance `archive`
puis `push` sur le dernier snapshot des **deux** arbres (une archive par arbre,
chacune envoyée avec son `.sha256`). Elle n'est installée que si
`ARCHIVE_CALENDAR` est posé — par exemple `*-*-1,15 04:30` pour deux fois par
mois — ou avec `--archive-calendar`, et elle exige `ARCHIVE_DIR` et
`RCLONE_REMOTE` ; `schedule install` refuse de l'écrire sinon. Dans l'unité,
`push` ne part que si `archive` a réussi (deux `ExecStart` dans un service
`Type=oneshot` s'arrêtent au premier échec), et la configuration rclone de
l'utilisateur qui a lancé `sudo` est inscrite dans l'unité (`RCLONE_CONFIG`)
quand celle de root ne connaît pas le remote.

Le service référence explicitement le binaire et le fichier de configuration
utilisés au moment de l'installation. Pour un test sans toucher à systemd :
`--unit-dir /tmp/units --no-systemctl`.

La TUI (`backupsystem tui`) expose ces mêmes actions dans un menu
« Planification ».

### Courriel : deux envois, pas un

`EMAIL` et `MAIL_COMMAND` (par défaut `mail` ; `bsng-mail` est fourni, qui sait
passer par un SMTP authentifié) déclenchent **deux** messages :

- **fin de run réussi** — le journal complet, sujet `[hôte] backupsystemNG <id>` ;
- **échec** — sujet `[hôte] backupsystemNG <id> — ÉCHEC`, corps court : code de
  sortie, message d'erreur, chemin du journal et ses 40 dernières lignes.

Le second est le seul qui compte quand le run est lancé par un minuteur : sans
lui, une sauvegarde ratée ne se signalait que par un code de sortie que personne
ne lit. Un courriel non parti n'invalide pas un run réussi ; une alerte non
partie n'invalide pas l'échec — les deux sont signalés par un `WARN` et le code
de sortie ne change pas.

L'envoi demande un **mailer qui fonctionne**, et `EMAIL` seul ne le fournit pas.
`MAIL_COMMAND` le nomme :

- `mail` (défaut du code) n'est qu'une façade : sans MTA — pas de
  `/usr/sbin/sendmail` — il échoue avec `Cannot start /usr/sbin/sendmail`, ce
  qui est l'état normal d'un portable ;
- `msmtp` ne convient **pas** tel quel : l'outil appelle
  `$MAIL_COMMAND -s <sujet> <destinataire>`, l'interface de `mail(1)`, et msmtp
  n'a pas d'option `-s` — il attend un message complet sur stdin. Mettre msmtp
  dans `MAIL_COMMAND` donne `msmtp : option invalide -- 's'` au premier envoi.
  Utiliser `bsng-mail` (même fichier de compte, même gestion TLS), ou envelopper
  msmtp dans un script de trois lignes qui écrit les en-têtes `To:`/`Subject:` :

        #!/bin/sh
        subj=; rcpt=
        while [ $# -gt 0 ]; do case $1 in -s) subj=$2; shift 2;; *) rcpt=$1; shift;; esac; done
        { printf 'To: %s\nSubject: %s\n\n' "$rcpt" "$subj"; cat; } | msmtp -a mailjet "$rcpt"

- `bsng-mail` (installé par `make install`) fait le même travail sans le binaire
  `msmtp` et sans MTA, mais il lui faut **deux** choses : `python3`, et un
  fichier de compte SMTP au format msmtprc (`~/.config/msmtp/config` par défaut,
  ou `BSNG_MAIL_CONFIG`, `/etc/backupsystemNG/mail.conf`, `/etc/msmtprc`) —
  `account`, `host`, `from`, `user`, puis `password` ou `passwordeval`. La
  configuration livrée s'en sert par défaut.

Quelle que soit la commande, un échec est un `WARN`, jamais une sauvegarde
ratée — et le run essaie la commande configurée une fois, puis `bsng-mail`
si elle existe, pour qu'une machine dont `mail` ne sait pas envoyer délivre
quand même ses alertes.

### Annonce de bureau en fin de run

`NOTIFY` met le même verdict à l'écran plutôt que dans une boîte aux lettres :

    NOTIFY="failure"     # défaut : ne parle qu'en cas d'échec
    NOTIFY="always"      # annonce aussi les runs réussis
    NOTIFY="off"         # ne dit rien

`failure` est le bon défaut pour un minuteur : un run qui marche n'apprend rien,
un run qui échoue en silence est ce qu'on découvre trois semaines plus tard.
L'annonce n'est pas un second rapport à tenir à jour — son corps est la ligne de
conclusion du run, celle-là même que `--quiet` laisse dans le journal.

Elle ne dépend pas de la distribution, parce qu'elle ne parle pas à un bureau :
elle passe par le service de notification de la session
(`org.freedesktop.Notifications`), le même contrat sur Arch, Fedora, Debian,
Ubuntu ou openSUSE, sous GNOME, KDE, Sway ou dunst. Le premier client trouvé
fait l'appel — `notify-send`, sinon `busctl` (livré avec systemd, que les
minuteurs exigent déjà), sinon `gdbus`.

La seule chose qui n'est pas automatique : un minuteur tourne en **root**, dans
le scope système, sans bus de session à qui parler. La session graphique est
retrouvée avec `loginctl` et sollicitée en tant que son propriétaire. Sans
session graphique ouverte — serveur, machine déconnectée — il n'y a personne à
prévenir : rien n'est envoyé, et ce n'est pas un échec. `doctor` dit dans lequel
des deux cas tu es.

L'annonce dit aussi où regarder : le fichier de configuration que le run a lu
(il y en a souvent plusieurs dans `/etc/backupsystemNG`, et savoir lequel a
servi évite de modifier le mauvais) et le journal du run. Un clic sur la
notification ouvre l'interface interactive (TUI) dans un terminal, lancée avec
ce fichier de configuration et avec `--user` quand le run était dans ce mode —
dans tous les cas, y compris en `ssh`, où l'interface montre le dépôt distant.
Sur un run en échec, la notification reste affichée jusqu'à ce que tu la
fermes, et un clic ouvre la même interface. Trois exigences à connaître :
`notify-send` (de `libnotify`) pour l'action, puisque `busctl` et `gdbus` ne
savent pas attendre une action, `systemd-run` — le clic est attendu en dehors
du run, parce qu'un minuteur systemd arrête tout son cgroup en s'arrêtant — et
un émulateur de terminal pour héberger l'interface.

Quand `MAIL_COMMAND` passe par `sendmail` (`mail`, `msmtp`, `sendmail`,
`s-nail`), `doctor` voit aussi que `msmtp` cherche `/etc/msmtprc` quand il
tourne en root — là où le `~/.config/msmtp/config` d'un utilisateur est
invisible. Si ce fichier existe et que `/etc/msmtprc` n'existe pas, il propose
de le publier sous `/etc/msmtprc` : **il demande d'abord**. Un lien ne change
pas les droits de sa cible, le fichier reste en `0600` — root le lit (c'est ce
dont la minuterie a besoin), son propriétaire aussi, les autres reçoivent
« permission denied ». Un `/etc/msmtprc` existant n'est jamais touché (un lien
mort est signalé, lui).

`doctor` propose d'envoyer un vrai message de test dès que `EMAIL` est
renseigné : il demande d'abord (`[oui/NON]`), ne demande jamais sous
`--json`/`--quiet`, et n'envoie sans question qu'avec `--yes`. Le résultat est
une ligne à part, le repli compris.

`bsng-mail` lit le compte SMTP déclaré dans
`~/.config/msmtp/config`, sans avoir besoin du binaire `msmtp`. Il suit les
conventions de msmtp sur les points qui comptent : **certificat vérifié**
(`tls_trust_file` s'il est déclaré, CA système sinon), TLS implicite quand
`tls_starttls off` (port 465), refus de s'authentifier sans TLS, et
`passwordeval` préféré à `password` — si le secret est en clair dans un fichier
lisible par d'autres, un avertissement le dit.

## Limites connues

- Les chemins **source** contenant des espaces ne sont pas exprimables dans
  `DATA_PATHS` (séparateur = espace). La destination, elle, peut en contenir.
- Ni démon rsync, ni dépôt CIFS : monter le NAS en NFS, ou passer par
  `--transport ssh` (rsync tourne alors sur le NAS). Un partage SMB réécrit les
  modes et ne stocke pas les propriétaires : il est refusé comme destination —
  voir *Pourquoi un partage CIFS/SMB ne peut pas héberger un dépôt*. `archive
  --output` sur le partage reste possible.
- **Les journaux de restauration ne font pas partie de la rétention** : `prune`
  suit ses snapshots (leur journal part avec eux, et un journal orphelin est
  retiré), mais `restore-*.log` s'accumule jusqu'à `delete logs`.
- `--checksums` relit tout le snapshot à chaque sauvegarde : à réserver aux
  systèmes dont la taille le permet, ou à lancer ponctuellement.
- Les **capacités de fichier** (`setcap`) ne survivent pas sur un dépôt NFS :
  NFS refuse l'attribut `security.capability`, rsync sort alors en code 23
  (avertissement, snapshot marqué `success_warnings`). La sauvegarde les relève
  dans `meta/capabilities.txt` et la **restauration les repose elle-même**
  (`setcap` sur l'arborescence restaurée, chemins préfixés par `--to`) ;
  `--no-capabilities` saute cette étape. L'archive `tar.zst` les conserve de son
  côté (`--acls --xattrs`), donc le chemin archive → restauration reste fidèle.
- `-a`, `--delete`, `--numeric-ids` et `--stats` sont posés **par le code** : les
  clés `RSYNC_ARGS_*` ne portent que les options supplémentaires (`-H` par défaut,
  `-HXS` pour la partie complète). Ne pas y remettre `-a` — sans effet, mais
  trompeur. La partie **spécifique** ne copie pas les xattrs (`-H` contre `-HXS`) :
  ajouter `X` (et `A` pour les ACL) si vous en dépendez. À noter, `config set`
  refuse pour l'instant une valeur commençant par « - » : passer par `config edit`.
- **Les sockets Unix sont copiés, mais ne peuvent pas être archivés.** `rsync -a`
  inclut `--specials`, donc un nœud socket est recréé dans le snapshot — un
  fichier inerte, sur lequel rien n'écoute. Restauré sur une machine vivante, il
  peut faire échouer un `bind()` qui ne supprime pas le chemin d'abord. `tar`,
  lui, ne sait pas stocker un socket : il le saute, et le run le dit en une ligne
  (`sockets skipped · N sockets · tar cannot archive them`). Aucun motif
  d'exclusion ne peut les écarter — rsync filtre des noms, jamais des types — :
  pour les sortir, nommez leurs chemins (`EXCLUDE_DATA`) ou acceptez-les. Les
  FIFO, à l'inverse, sont copiés et archivés.
- La TUI exige `gum` et une police Nerd Font ; `--ascii` s'en passe.

## Règle d'interface : toute action longue s'annonce

Une opération qui peut durer plus d'une seconde **doit** afficher un indicateur
d'activité — le nom de l'étape, et un chrono qui avance. Un terminal figé sans
explication est un défaut, pas un détail : l'utilisateur ne peut pas distinguer
« ça travaille » de « c'est cassé », et il finit par tuer le processus — ce qui,
sur une sauvegarde, coûte le run entier.

Sont donc enveloppés, entre autres : les transferts rsync, le relevé des
exclusions, le calcul des empreintes, le relevé des capacités, la suppression
d'un snapshot, l'archivage et la restauration.

Et l'indicateur ne doit jamais mentir : un transfert dédupliqué ne circule
presque pas en octets, il affiche donc le nombre de fichiers écrits ; quand les
octets restent à zéro, la colonne débit le dit explicitement (« liens »). Une
partie où tout était déjà lié annonce « aucun fichier écrit ».

## Pour contribuer

`./check.sh` passe le linter shell (shellcheck, zéro remontée) puis toute la
suite de tests ; `make test` ne lance que la suite. Les cas montent un bac à
sable complet — source, destination et configuration factices — et éprouvent la
sauvegarde, la déduplication par liens durs, la restauration, les garde-fous, la
rétention, l'archive et les suppressions.

## Licence

GPL-3.0-or-later. Voir `LICENSE`.
