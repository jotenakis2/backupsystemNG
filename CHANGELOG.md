# Journal des modifications

## 2.0.99 — non publiée

### Les listes d'exclusion livrées parlent anglais comme le reste

`exclude-system.txt` et `exclude-data.txt` sont des documents livrés, lus par
l'utilisateur au même titre que `backupsystemNG.conf` : leurs commentaires
étaient restés en français alors que tout le reste de l'interface est en
anglais. Traduits, motifs inchangés (45 et 27 entrées, vérifiées une à une
contre la version précédente).

### L'étiquette des simulations dit ce qu'elle est

Les lignes de `--dry-run` sortaient en `[DRY]`. Elles s'affichent désormais en
`[DEBUG]`, la même largeur d'étiquette que `[INFO]` et `[ERROR]` (7 colonnes,
donc aucune colonne ne bouge), et le journal de run suit dans le même format.

`--verbose` perd son `[DBG]` au passage : deux étiquettes pour la même idée se
lisaient comme un reste. La trace porte donc `[DEBUG]` elle aussi, et les deux
prennent la couleur d'`[INFO]` — c'est un plan ou une trace, pas un
avertissement, et le jaune d'origine le faisait passer pour une alerte.

### Une seule forme d'étiquette par sortie, et plus de message bash brut

`init` lisait la configuration APRÈS avoir déposé ses fichiers : les lignes
« keeping existing » et « file created » sortaient donc avec l'étiquette par
défaut, et tout le reste avec celle de la configuration. Avec
`UI_TAG_STYLE="bracket"`, une même sortie affichait `INFO    keeping existing`
puis `[INFO]  identity created`. La configuration est désormais lue avant le
premier message (lecture tolérante : `init` doit pouvoir tourner sur une
configuration absente ou cassée, la validation stricte venant après).

En transport ssh, un `--dry-run` laissait aussi fuir un message de bash —
« core.sh: ligne N : … Aucun fichier ou dossier de ce nom » — parce que la sonde
d'écriture du journal testait `>>fichier` avant `2>/dev/null` : bash signale
l'échec de la redirection avant d'avoir appliqué la redirection d'erreur. Ordre
corrigé, et l'avertissement « unwritable log » ne s'affiche plus qu'une fois par
chemin (il apparaissait une fois par partie).

### L'aide tient ses colonnes, et se colore sur un terminal

`backupsystem help` était un bloc de texte rembourré à la main. « server-setup »,
12 caractères dans un champ de 12, n'avait plus qu'UNE espace devant sa
description : la colonne tombait un cran plus loin que les autres, et les blocs
d'options dérivaient du même cran. Le rembourrage est maintenant calculé
(`_help`), et un cas mesure la sortie — chaque bloc à une seule colonne de
description, la ligne la plus longue comprise.

L'aide se colore aussi désormais : titres en gras, noms de commandes et
drapeaux en gras bleu, descriptions en discret. Rien de tout cela hors terminal :
`--no-color`, `NO_COLOR`, `TERM=dumb` et un tuyau donnent le même texte qu'avant,
sans une séquence — c'est le cas de test qui le vérifie, pty compris. Les codes
sont posés AUTOUR du nom déjà rembourré, sinon ils compteraient en octets dans
la largeur et décaleraient la colonne sur un terminal.

### Une page de manuel française, et la page anglaise rangée

`backupsystem.fr.1` dit la même chose que `backupsystem.1`, la page anglaise
faisant référence pour les deux. `make install` la dépose dans
`share/man/fr/man1/` — la forme que man-db résout (`--locale=fr`) ; le suffixe
`backupsystem.fr.1` dans `man1/` est ignoré par `man`, vérifié.

Au passage, trois défauts de la page anglaise : les options de `restore`
(`--layout`, `--layout-map`) étaient listées comme des COMMANDES, entre `verify`
et `chroot` ; la section TRANSPORT annonçait encore que `DESTINATION` est
obligatoire en ssh, alors qu'elle peut être vide et que `SSH_PATH` nomme la vue
du serveur ; et `server-setup` manquait à la liste des commandes.

### `server-setup` répare aussi le groupe des journaux

`LOG_GROUP` nomme un groupe qui doit exister sur les DEUX machines : sur le
poste, la configuration le refuse (3) tant qu'il manque ; sur le serveur, c'est
le rsync root qui le pose sur les fichiers du dépôt, et un nom inconnu y échoue
en silence (« Unknown --groupmap name on receiver », code 0) — l'accès promis
n'arrivait alors jamais, sans un mot. `server-setup` le crée désormais des deux
côtés avant d'installer quoi que ce soit, et constate son existence à la fin. Au
passage, deux défauts de la commande : `--apply`, la forme documentée, était
refusée en usage (2) ; et `sudo <cmd1> && <cmd2>` ne donnait root qu'à la
première commande, donc `prepare-nas.sh` (qui exige root) ne tournait pas —
l'installation vit maintenant dans un seul `sudo sh -c`.

En transport local et mountpoint, le groupe n'avait aucun créateur :
`server-setup` ne vaut que pour ssh, et `init` s'arrêtait sur « unknown group »
en renvoyant à un `groupadd` manuel qu'aucune sortie ne donnait. `init` le crée
désormais — il tourne déjà en root — annonce la création en `--dry-run`, et
donne la commande exacte (`sudo groupadd …`) si elle échoue.

Le défaut livré devient `LOG_GROUP="logbkp"` (le gabarit comme le défaut du
code) ; une valeur vide rend le comportement d'origine, `root:root 600`. Un
groupe inconnu est toujours refusé (3), mais le message nomme maintenant le
remède : « as root, 'backupsystem init' creates it; otherwise: sudo groupadd … ».

### En transport ssh, les journaux reviennent au groupe

`LOG_GROUP` ne faisait rien en transport ssh. Les dossiers du dépôt y étaient
créés par `rsync --chmod=D700`, sans groupe ni bit setgid, donc `root:root 700` ;
et `log_share` est un `chgrp` local, qui ne trouvait aucun chemin de ce côté-ci
du transport. Un journal livré en `640 root:<groupe>` restait donc inatteignable :
le fichier était lisible, le dossier ne l'était pas. Le rsync du serveur pose
maintenant groupe et setgid sur les dossiers de méta, de journaux et de
snapshots (2750), les fichiers déposés par `repo_put` (identité, manifestes)
passent en 640, et les arbres par famille restent fermés (700) : le groupe des
journaux n'a rien à faire dans les données.

### Le rapport nomme ce qui n'est pas couvert sous /home

`doctor` annonçait « /home is excluded … nothing backs up /home » dès que
`DATA_PATHS` ne couvrait pas `/home` **lui-même** — y compris quand l'unique
compte l'était (`DATA_ROOT=/home/mbanjieu`, `DATA_PATHS="."`). Une alerte fausse
sur une configuration correcte, et l'habitude de l'ignorer. Le rapport liste
désormais les entrées réellement non couvertes, et se tait quand il n'y en a
aucune.

### Le compteur dit ce qui circule vraiment

En transport ssh, la progression affichait « links » — le repli prévu quand rien
ne circule — pendant qu'un flux de 40 Mo/s sortait de la machine. Le compteur
lisait `write_bytes` de `/proc/<pid>/io`, qui ne compte que les octets envoyés à
la **couche de stockage** : le client ssh n'écrit rien sur un disque, il écrit
dans un socket. Mesuré : `wchar` croissait de 5 Mo/s pendant que `write_bytes`
restait à 0. Le compteur lit désormais `wchar`, qui compte tous les octets passés
à `write(2)`, tuyaux et sockets compris.

### Le rapport dit de quelle vue il parle

`doctor` affichait `destination /media/diskusb/data/backup/ordi` en transport
ssh : un chemin du SERVEUR, présenté comme un chemin local. On cherchait un
montage qui n'a aucune raison d'exister. Les libellés distinguent désormais
`destination · server (ssh)`, `destination · local`, et le cas où `DESTINATION`
recopie `SSH_PATH` — avertissement qui dit la règle au lieu de laisser croire à
une panne. Un serveur injoignable donne « existence not checked », plus
« missing ».

### `server-setup` : préparer le serveur sans quitter le client

Les trois assistants du transport ssh (`bsng-verify`, `bsng-rmtree`, `bsng-lock`)
ne pouvaient s'installer que par un `scp` puis un `sudo` sur le serveur. Une
commande le fait désormais depuis le poste : `backupsystem server-setup` décrit,
`--apply` transfère les quatre fichiers par ssh, lance `prepare-nas.sh --apply`
avec UN seul mot de passe sudo, puis vérifie chaque assistant en interrogeant
sudoers — sans supposer.

Il ne s'exécute pas de lui-même au premier `doctor` : les assistants exigent
root, et le sudoers du serveur n'autorise que des binaires déjà installés.
L'installation initiale demande donc une saisie humaine, une fois.

### `doctor` ne confond plus un assistant installé avec un assistant absent

La sonde exécutait l'assistant sans argument : `bsng-verify` refuse un appel
vide, donc un binaire correctement installé sortait en erreur et `CHECKSUMS`
était déclaré impossible en ssh. La sonde demande maintenant à sudoers
(`sudo -n -l <chemin>`), qui est la vraie question — et non `test -x`, inutile
sur un fichier `0700 root:root` que l'utilisateur ssh n'a pas le droit
d'exécuter.

### Un message capturé ne réécrit plus la ligne qui l'affiche

`doctor` affichait «  ERROR] ssh transport » au lieu de « [ERROR] ssh transport ».
Ce n'était ni le terminal ni la police : le message d'erreur de ssh contient un
RETOUR CHARIOT, et un CR renvoie le curseur en colonne 0 — la fin du message se
réécrivait par-dessus le début de la ligne, étiquette comprise. Tout texte
capturé passe désormais par `ui_one_line` : CR, saut de ligne, tabulation,
caractères de contrôle et séquences ANSI retirés avant affichage.

### Une valeur au guillemet non fermé est refusée

`SSH_OPTS="… -o StrictHostKeyChecking=yes""   # e.g. "-i …"` a un guillemet de
trop : le commentaire était avalé dans la valeur, et le `#` qu'il contient
devenait un **argument** de ssh — « ssh: Could not resolve hostname # », alors
que `config check` déclarait le fichier valide. La ligne est maintenant refusée
et nommée par son numéro, ce qui ramène le diagnostic à un guillemet.

Au passage, `config_split_line` expose son résultat en global au lieu de
l'écrire : une valeur vide (`ARCHIVE_DIR=""`) disparaissait dans la substitution
de commande et passait pour une ligne invalide.

### Deux familles, deux snapshots, schéma 3

`full` devient `system`, `specific` devient `data`, et `meta` cesse d'être une
partie : il est toujours relevé. Un run sans `--only` écrit **deux** snapshots
sous le même identifiant, `snapshots/system/<id>` et `snapshots/data/<id>`,
chacun avec son `latest`, son `manifest.env` et son `meta/`. C'est la
conséquence directe de deux rétentions distinctes : une politique unique ne peut
pas servir un système de plusieurs dizaines de gigaoctets et des données qui
changent tous les jours.

- `--only` n'accepte plus que `system` et `data` ; `--only all` est une erreur
  d'usage qui nomme le remplacement (l'omettre).
- `--part` choisit l'arbre en lecture : `system`, `data`, ou `all` pour les deux.
  Un identifiant présent des deux côtés sans `--part` est refusé en nommant les
  deux arbres.
- Clés renommées : `SOURCES`→`DATA_PATHS`, `EXCLUDE_FULL`→`EXCLUDE_SYSTEM`,
  `EXCLUDE_SPECIFIC`→`EXCLUDE_DATA`, `RSYNC_ARGS_FULL`→`RSYNC_ARGS_SYSTEM`,
  `RSYNC_ARGS_SPECIFIC`→`RSYNC_ARGS_DATA`, `BACKUP_FULL`→`BACKUP_SYSTEM`,
  `RESTORE_DIR_ROOT`→`RESTORE_DIR_SYSTEM`,
  `RESTORE_DIR_SPECIFIC`→`RESTORE_DIR_DATA`, et `BACKUP_DATA` apparaît.
  `FULL_SOURCE` (toujours `/`) et `BACKUP_METADATA` (le relevé est obligatoire)
  disparaissent. Un fichier de configuration qui porte un ancien nom est **refusé**
  en nommant le nouveau — jamais ignoré en silence.
- `latest` et l'élagage sont **par arbre**, `list` affiche la famille, `archive`
  préfixe le nom par elle, et `delete --snapshot REF` supprime le seul snapshot
  demandé (il effaçait tout le dépôt).

### Rétention par famille et planification

`KEEP_LAST`/`KEEP_DAILY`/`KEEP_WEEKLY`/`KEEP_MONTHLY` deviennent
`KEEP_SYSTEM_*` (2/0/4/6) et `KEEP_DATA_*` (3/7/4/6). Une configuration qui
porte encore un ancien nom est refusée en nommant la paire de remplacements ;
les options `--keep-last` et consorts sont refusées de même au profit de
`--keep-system-*` / `--keep-data-*`.

- `prune` fait une passe **par arbre**, avec la politique de cet arbre, sa liste
  ordonnée par `STARTED_UTC` et son propre `latest` réparé. Un snapshot de
  données ne peut pas être supprimé parce qu'un snapshot système a pris sa place
  dans le plan, ni l'inverse.
- `prune --only FAMILY` limite l'élagage à un arbre ; sans `--only`, les deux
  passes ont lieu. `prune --dry-run` montre les deux plans sans rien toucher.
- `schedule` installe **quatre** unités, une paire par famille :
  `backupsystem-backup-system`, `backupsystem-backup-data`,
  `backupsystem-prune-system`, `backupsystem-prune-data`. Chaque service porte
  `--only <famille>`. Les calendriers viennent de `SCHEDULE_SYSTEM_CALENDAR`
  (défaut `Sun *-*-* 03:00:00`), `SCHEDULE_DATA_CALENDAR`
  (`*-*-* 02:00:00`), `PRUNE_SYSTEM_CALENDAR` (`Mon *-*-* 04:00:00`) et
  `PRUNE_DATA_CALENDAR` (`*-*-* 04:30:00`).
- Une famille désactivée (`BACKUP_SYSTEM=false` / `BACKUP_DATA=false`) ne reçoit
  pas d'unité de sauvegarde, et l'installation le dit ; son unité d'élagage
  reste installée, les snapshots existants gardant une politique.
  `schedule remove` retire les quatre unités.

### /home hors du système, `DATA_ROOT` et couverture

La partie système exclut **toujours** `/home` en entier et chaque entrée de
`DATA_PATHS`, par des motifs ancrés (`--exclude=/home`). Une racine de données
hors `/home` en sort donc aussi, et rien n'est copié deux fois.

- `DATA_ROOT` (nouvelle clé, défaut `/home`) : racine **absolue** des arbres de
  données. Refusée si elle vaut `/` ou n'existe pas.
- `DATA_PATHS` (défaut `.`) : entrées **relatives** à `DATA_ROOT`, séparées par
  des espaces ; `.` désigne la racine. Le préfixe `./` et le `/` final sont
  facultatifs (`mbanjieu`, `./mbanjieu`, `mbanjieu/` : même arbre). Sont refusés,
  en nommant l'entrée : chemin absolu, `..`, entrée inexistante, entrée qui sort
  de `DATA_ROOT` une fois les liens résolus, deux entrées dont l'une contient
  l'autre. Une espace dans un nom de dossier est refusée en le disant.
  `DATA_PATHS=""` est une erreur, pas « pas de données ».
- Le snapshot range chaque arbre sous son chemin relatif
  (`snapshots/data/<id>/data/<rel>`) et enregistre sa racine dans
  `meta/root.conf` ; la restauration en déduit sa destination (`--to` reste
  prioritaire) et refuse de deviner quand ce fichier manque.
- `WARN_UNCOVERED_HOME` (défaut `true`) : les comptes de `/home` que ni le
  système ni la famille data ne couvrent sont nommés, une ligne par compte,
  jamais fatal ; `--only system` nomme `/home` et chaque entrée d'un bloc.

### Restauration en deux temps

`restore --part data --to DIR` reconnaît une racine système restaurée (elle porte
`etc/` et `usr/`) et rend aux données leur chemin absolu dans cette racine ; le
répertoire est créé au besoin, puisque le système restauré n'a pas de `/home` par
construction. Sur une cible sans système, `--to` reste littéral.

### Migration

Les snapshots d'une génération antérieure sont refusés à l'ouverture (restaurer,
vérifier, archiver) mais restent listables et supprimables : un dépôt écrit par
une version précédente doit pouvoir être nettoyé avec le nouvel outil.

### Verrou : distant, et `--break-lock`

En transport `ssh`, le verrou n'est plus un `flock` local mais un répertoire créé
par le serveur (`bsng-lock`, `mkdir` atomique) : un flock ne survit pas à un ssh
court. Un répertoire, lui, ne se relâche pas à la mort du run, donc sa reprise est
décidée et non déduite — automatique seulement quand le détenteur est cette
machine et que son pid a disparu, refusée sinon avec l'hôte, le pid et l'heure.

`--break-lock` lève un verrou resté d'un run interrompu ; le message d'erreur dit
quand s'en servir. `prepare-nas.sh` installe `bsng-lock` et sa règle sudo.

### Transport de la destination : trois modes

`DEST_TRANSPORT` valait `local` ou `ssh`, et `local` mélangeait deux situations
très différentes : un disque branché, et un montage réseau. Il prend maintenant
trois valeurs :

- `mountpoint` (défaut) : `DESTINATION` doit être un point de montage, vérifié
  avant le verrou. Un NAS absent est refusé au lieu d'écrire dans le répertoire
  vide qui reste sur le disque racine.
- `local` : chemin de ce système, montage ou pas ; avertissement si la
  destination est sur le système de fichiers racine.
- `ssh` : inchangé.

`--allow-local` et `BSNG_ALLOW_LOCAL` disparaissent : choisir `local` **est**
l'aveu explicite, et `init --transport MODE` l'enregistre avec la destination.
Un `DEST_TRANSPORT=local` dont la destination est un point de montage est
converti une fois en `mountpoint` (même comportement, plus la garde).

### Corrections issues de l'audit du 20/11

- `delete config` ne vide plus le répertoire de configuration : il retire les
  fichiers de l'outil et refuse un répertoire système (`--config /etc/foo.conf`
  vidait `/etc`).
- `--quiet` tient sa promesse : toutes les lignes informatives (`ui_info`,
  `ui_ok`, `ui_warn`, `ui_step`, `ui_dry`, `ui_row`) la respectent ; les erreurs
  restent visibles sur la sortie d'erreur.
- `doctor` diagnostique une configuration invalide au lieu de mourir en code 3
  (`ctx_load soft`).
- `config set` valide la valeur avant de l'écrire : `DESTINATION=/` et
  `NICENESS=99` sont refusés au lieu de casser le run suivant.
- `restore` réduit `-A`/`-X` selon la cible : plus de code 23 sur NFS/CIFS/vfat.
- `restore --part specific --to` refuse plusieurs sources (arbres mélangés).
- Transport ssh : la comparaison d'inodes a un repli par jeton de contenu, pour
  les exports de sous-arbre où les numéros diffèrent par construction.
- Le répertoire des fichiers volatils est vérifié (propriétaire, lien) : un
  `/tmp/backupsystem` pré-créé par un autre compte ne détourne plus l'écriture
  de root.
- `prepare-nas.sh` valide le fichier sudoers temporaire avant de l'installer.
- `snap_resolve` vérifie la forme de l'identifiant (`--snapshot ../../..`
  refusé), `prune` repointe `latest` via `snap_latest`, une suppression qui
  échoue ne tue plus la boucle, `verify` tient compte du code de `sha256sum`,
  `list parts` mesure côté serveur.
- Tests : répertoire de run séparé (`…/backupsystem-test`) et `TMPDIR` privé par
  passe — `18_spinner` ne dépend plus de l'état de la machine.
- Gate : `lib/*.sh`, `share/bin`, `share/nas` sont lintés (shellcheck ne remonte
  pas les diagnostics des fichiers sourcés). Les scripts du NAS le sont sans
  concession de style (`prepare-nas.sh` réécrit pour SC2312) ; pour `lib/`,
  SC2312/SC2249/SC2016 restent tolérés et le disent.
- `run_cmd` sonde le journal avant d'y router la sortie : un dépôt qui disparaît
  en cours de transfert ne tue plus le run en code 1 (`_safe_rm_tree` de
  `delete backups` protégé de la même façon). La classe « un dépôt qui
  disparaît tue le run » est close.
- **Courriel d'échec** : un run raté envoie désormais une alerte (sujet
  « — ÉCHEC », code, message, 40 dernières lignes du journal). Jusqu'ici seule
  la fin d'un run réussi partait : sous minuteur, un échec ne prévenait
  personne. L'envoi est commun aux deux messages (`_send_mail`).
- `init --destination` demande confirmation quand il changerait la destination
  d'un dépôt existant (`--yes` pour les scripts).
- `make uninstall` retire `bsng-mail` (il restait dans `$(BINDIR)`).
- Concurrence : `_dest_other_runs` compare l'argument de configuration
  exactement, plus par sous-chaîne — `bsng.conf` ne capturait plus
  `bsng.conf.bak` ni un chemin de sauvegarde qui contenait le même texte.
- `bsng-mail` : certificat TLS **vérifié** (`starttls()` sans contexte valait
  `CERT_NONE`), TLS implicite quand `tls_starttls off`, refus d'authentification
  sans TLS (un compte sans `tls on` envoyait les identifiants en clair sur le
  port 25), `passwordeval` préféré à `password`, avertissement si le fichier de
  compte est lisible par d'autres.
- `prepare-nas.sh` trouve `bsng-rmtree.sh` dans l'installation
  (`share/backupsystemNG/nas/`) au lieu d'exiger une copie dans le HOME.
- Docs : `EXCLUDE_SIZES` (aucune taille mesurée par défaut), destination des
  scripts serveur, syntaxe `MAIL_COMMAND` dans le gabarit, commentaires de fin de
  ligne (acceptés, contrairement à ce que disait le gabarit).
- Cas 36 et 37 : alerte d'échec, confirmation d'`init --destination`,
  `make uninstall`, et durcissement de `bsng-mail`.
- `make dist` nomme l'archive avec la version ; `clean` la retire.
- Gate : `tests/vm/**` est linté lui aussi (`ls | grep` remplacés par `find`,
  SC2250 seul toléré) — plus aucun script du dépôt hors gate.
- CI GitHub Actions : lint + suite, plus la condition exacte de l'audit (un
  `/tmp/backupsystem` appartenant à root, mode 700, créé avant les tests),
  rendu de la page de man et aller-retour `make install` / `uninstall` dans un
  préfixe jetable.
- Cas 35 étendu : refus d'un répertoire système, préfixe `--snapshot`, `latest`
  résolvant vers un dossier après un run, options de restauration selon le
  système de fichiers de la cible (vfat, NFS 4.1/4.2, ext4).


### Renommages

- `EXCLUDE_HOME` → `EXCLUDE_SPECIFIC`, et `exclude-home.txt` →
  `exclude-specific.txt` : la partie s'appelle « spécifique » et couvre les
  arbres de `SOURCES`, qui ne sont pas forcément sous `/home` (`/srv`, `/opt`).
  L'ancienne clé reste lue comme alias, et `init` reprend le contenu de
  l'ancien fichier sous le nouveau nom — les motifs ajoutés à la main sont
  conservés.

Première version de `backupsystemNG`, réécriture complète de `backupsystem`.

### Modifications

- Le bilan d'une partie compte les fichiers **écrits**, pas les lignes du
  journal de progression : les ~17 lignes de statistiques de rsync (`--stats`)
  étaient comptées comme des entrées, et le mot « entrées » laissait croire au
  nombre d'entrées de la source (« 322 entrées » pour un run qui n'avait écrit
  que quelques centaines de fichiers). Le compteur filtre les lignes de
  transfert (`>f`), et une partie où tout était déjà lié annonce « aucun
  fichier écrit ».
- `meta/shell/<compte>.env` : PATH, `fpath` zsh et `ZDOTDIR` **effectifs** de
  chaque compte, capturés en lançant un `zsh -lic` sous ce compte (ses rc sont
  donc lus), borné à 10 s. `ZDOTDIR` est la position réelle des fichiers de
  configuration — `~/.zshrc` peut ne pas exister, les dotfiles le placent
  ailleurs. Le fichier est sourceable dans zsh ; si la capture échoue ou
  dépasse le délai, il le dit et donne le PATH calculé par l'outil (mêmes
  répertoires que le relevé des paquets).
- `system_users` ne retient plus que root et les uid ≥ 1000 avec un vrai shell
  de connexion : `git` (uid 963, `/usr/bin/git-shell`) et les comptes de
  service n'ont ni session ni environnement à inventorier. Le filtre vaut
  aussi pour les crontabs et les timers `systemd --user`.
- `_pkg_as_user` est une sonde : un outil absent, un `runuser` impossible ou un
  compte sans droits rendent 0 sans sortie. Avec `pipefail`, l'échec du
  producteur faisait tomber le pipeline et le piège ERR signalait « sort -u »
  (code 1) pour un simple compte sans outil.
- Le relevé des outils hors pacman est fait **par compte** : un fichier
  `meta/packages/<outil>-<compte>.list` (`mise-mbanjieu.list`,
  `npm-root.list`…) pour `mise`, `npm`, `cargo`, `rustup`, `pipx`, `pip` et
  `flatpak`, avec la commande de reconstitution en tête. Chaque relevé est
  exécuté **sous ce compte**, depuis son home, avec son `HOME`, son
  `XDG_CONFIG_HOME` et un `PATH` qui inclut `~/.local/bin`, `~/.cargo/bin` et
  les shims de mise. Auparavant il héritait de l'environnement du run : `mise`
  remonte les parents du répertoire courant pour trouver
  `.config/mise/config.toml`, donc il listait les outils de celui qui avait
  lancé la sauvegarde — ou aucun, depuis un timer. `flatpak` est séparé par
  portée : `flatpak-system.list` une seule fois (applications système, communes
  à tous), `flatpak-<compte>.list` seulement pour les applications utilisateur
  du compte — `flatpak list` sans `--user` recopiait N fois les mêmes
  applications système.
- En transport ssh, la bannière du serveur (le motd de PAM) n'apparaît plus sur
  la console. Elle est écrite sur la sortie d'erreur de chaque connexion : les
  transferts la déversaient dans le journal rsync (bruit inoffensif), et la
  livraison des journaux — six rsync à la fin du run — la répétait six fois
  après le récapitulatif. La sortie d'erreur de la livraison est retenue et ne
  s'affiche qu'en cas d'échec, filtrée des lignes de bannière (`#…`) pour que la
  cause réelle reste lisible.
- La ligne de bilan d'une partie porte la cause, pas la commande : « droits
  partiels (ATTR_FAILURES_FATAL désactivé) », « transfert partiel (fichiers
  illisibles ou attributs étendus refusés) », « fichiers disparus pendant la
  copie : <basenames> ». L'avertissement « rsync … : transfert partiel » qui
  doublait cette ligne sur la console disparaît ; le journal garde la version
  complète, avec la source, la destination et les **chemins complets** des
  fichiers disparus (le basename ne permet pas de les retrouver, mais il tient
  sur une ligne à l'écran).
- La largeur réelle du terminal est lue avant `COLUMNS`, qui peut être héritée
  d'un shell parent et ne plus correspondre à la fenêtre : avec une valeur trop
  grande, le repli était sauté et le terminal coupait les longues valeurs à la
  dure, au lieu de les replier sous la colonne des valeurs.
- Les journaux d'un run — journal du run, journal rsync, progression, relevé des
  exclusions, et le journal de restauration — s'écrivent **en local**
  (`/tmp/backupsystem/`, tmpfs) pendant tout le transfert, puis sont livrés au
  dépôt à la fin, sur échec ou sur `Ctrl+C`, avec un indicateur d'activité
  (quelques mégaoctets sur un réseau lent). Sur un NAS, chaque ligne écrite
  pendant le transfert était une opération réseau en concurrence avec rsync ; le
  journal rsync en produit des dizaines de milliers. Si la livraison échoue, le
  message donne le chemin local conservé.
- `Ctrl+C` et `SIGTERM` interrompent proprement : la ligne d'avancement est
  effacée, le snapshot en cours est supprimé, le verrou libéré, et le run sort
  en code 9 (annulé) — sans courriel d'échec. Auparavant le shell sortait sur
  place : aucun message, et le dossier du snapshot restait jusqu'au run suivant,
  qui le nettoyait en silence comme après un crash. Un arrêt de service
  (`systemctl stop`) suit le même chemin, donc un timer arrêté ne laisse plus de
  résidu non plus.
- Le relevé des exclusions ne prétend plus mesurer quand rien n'est mesuré :
  avec `EXCLUDE_SIZES=false` (le défaut), la ligne dit « N entrées écartées » et
  rien de plus — plus de « 0 B » ni de « N entrées non mesurées », qui
  laissaient croire à une mesure. Le fichier `logs/exclusions.txt` liste alors
  tous les noms, sans section « non mesurés » (elle n'a de sens que si quelque
  chose a été mesuré).
- Le relevé de la partie spécifique ne relit plus celui de la partie complète :
  il tourne dans un sous-shell (le suivi le lance en tâche de fond), donc sa
  mise à jour du compteur de lignes lues était perdue et il repartait du début
  du journal rsync. Il recomptait les exclusions de `full`, les recopiait dans
  sa propre section du fichier, et passait à `du` des chemins absents de sa
  racine — d'où le relevé de tailles en échec, donc « 0 B ». Le compteur est
  désormais ancré dans le processus père après chaque relevé.
- Taille apparente et données écrites. La « taille apparente » est maintenant la
  même dans les deux transports : `du --apparent-size` en local (il affichait
  les blocs alloués sous ce nom), « total size is » du rsync serveur en ssh. Le
  récapitulatif ajoute les octets **réellement écrits** par rsync (somme des
  `Literal data` des parties) : sur un dépôt dédupliqué par `--link-dest`,
  c'est le coût du run — un snapshot de 47,8 Gio d'apparence peut n'avoir écrit
  que quelques dizaines de mégaoctets. Une ligne « métadonnées » mesure la
  partie `meta` à part : elle n'écrit pas par rsync (paquets, crontabs,
  services, capacités), donc elle n'apparaissait nulle part et laissait croire
  que le run n'avait presque rien écrit. La ligne « fichiers » sépare de même
  les fichiers de données des métadonnées — `423 022 (+ 512 métadonnées)` — les
  deux s'additionnant pour donner le total du manifeste.
- Le titre de début et de fin de run est en gras + couleur. Aucun caractère
  n'est ajouté : hors TTY ou en `--no-color`, la ligne reste exactement le
  texte d'avant, et le journal (qui passe par `_log_file`) ne reçoit jamais
  d'échappement.
- Le bloc de contexte annonce le transport dans les deux cas : `ssh
  (hôte:chemin)` au lieu du seul `hôte:chemin` qui ne disait pas de quel
  transport il s'agissait, et en local `point de montage (/mnt/…)` — ou
  `local (/)` quand la destination est sur le système de fichiers racine. Une
  ligne vide sépare le titre du bloc.
- Un code d'avertissement est expliqué. Le récapitulatif donne le sens du code
  (`23`, `24`, `linkdest`, `partial`) au lieu du seul numéro, et nomme le
  journal rsync qui porte la ligne exacte de rsync (`file has vanished: "…"`,
  `rsync warning: … (code 24)`). Ces deux informations entrent aussi dans le
  journal du run, qui ne recevait auparavant que l'avertissement brut. Les
  fichiers disparus (code 24) sont nommés par leur **chemin complet** : le
  basename seul ne permettait pas de les retrouver.
- Identifiants de snapshot en heure locale : `2026-11-18T18-07-54+0100` au lieu
  de `2026-11-18T17-07-54Z`. L'identifiant nomme le dossier du snapshot, ses
  journaux et le fichier de progression ; en UTC il fallait convertir de tête à
  chaque lecture. Le décalage est conservé : l'ordre chronologique tient, et les
  deux passages de 02:30 la nuit du changement d'heure restent deux snapshots
  distincts. `STARTED_UTC`/`FINISHED_UTC` du manifeste ne bougent pas (ce sont
  des données, pas de l'affichage) et les identifiants déjà créés en `Z`
  restent acceptés — aucun snapshot n'est renommé.

### Ajouts

- `DEST_TRANSPORT` (`local` | `ssh`) : les données peuvent être écrites par un
  rsync qui tourne sur le serveur, au lieu de passer par le montage. Les
  attributs sont alors posés par des appels système locaux du serveur — plus de
  couche d'identité NFS, donc `-A` et `-X` utilisables et `chown`/`chgrp`
  fiables — et le coût par fichier des petits fichiers disparaît. Le montage
  local reste nécessaire pour les manifestes, journaux, verrou et `latest` ;
  un jeton écrit localement puis relu par ssh vérifie que les deux vues
  désignent la même arborescence avant le premier octet.

- `ATTR_FAILURES_FATAL` (défaut `true`) : un refus de propriété par la
  destination (`chown`/`chgrp` en `EINVAL`, cas d'un export NFS qui n'accepte
  pas les identifiants numériques) n'est plus classé « snapshot cohérent au
  mieux ». Un snapshot qui ne rend pas les droits ne restaure pas un système
  qui démarre : le run échoue (`EX_BACKUP`), le snapshot est supprimé et le
  message nomme le nombre d'entrées refusées. Le code 23 de rsync ne distingue
  pas les deux causes — le journal, si, et c'est lui qui décide désormais.
  Mesuré sur un run réel : 30 594 `chgrp` et 39 865 `chown` refusés, publiés
  en `success_warnings` avant ce correctif.

- Suppression parallèle des arborescences (`rm_tree`, `lib/util.sh`) : un
  `rm -rf` sur un dépôt réseau coûte deux allers-retours **par entrée** (lecture
  d'attribut puis `UNLINK`) et NFS ne supprime pas en lot, donc un snapshot
  interrompu de 100 000 fichiers immobilisait le début du run suivant plusieurs
  minutes. Huit flux `xargs -0 -P 8` en vol, `-depth` pour ne jamais retirer un
  dossier avant son contenu, repli séquentiel si `xargs` manque, refus de `/` et
  du chemin vide. Appliqué aux quatre sites : snapshot interrompu, échec de
  sauvegarde, `prune`, `delete`/`delete part`.
- Messages accordés et nommés : plus aucun « (s) » dans la sortie — un helper
  `plural` gère l'accord (0 et 1 au singulier, pluriels irréguliers comme
  « journaux »), et la ligne des artefacts de compilation **nomme** les
  répertoires écartés (`2 répertoires — code/app/target, code/lib/target`) au
  lieu de les compter, parce qu'un compte ne dit pas ce qui sort de la
  sauvegarde.
- Clé `LOG_GROUP` : les journaux passent au groupe demandé en `640` et le
  répertoire des journaux en `2750` (setgid, donc les fichiers créés ensuite
  héritent du groupe), y compris les copies déposées dans le snapshot et le
  fichier de progression. Les membres du groupe lisent un run sans être root.
  Vide par défaut : rien ne change (`600`, propriétaire du run). Un groupe
  inexistant est refusé à la validation (`config check` → 3) plutôt que de
  produire un `chgrp` raté en silence.

- Recouvrement `FULL_SOURCE` ⊃ `SOURCES` : le code calcule désormais
  `--exclude=/<chemin relatif>/*` pour la partie complète au lieu de laisser
  l'utilisateur tenir une ligne `/home/*` dans `exclude-full.txt` (elle a
  disparu du gabarit ; une ligne existante reste sans effet, elle double une
  exclusion déjà posée). L'exclusion s'applique **toujours** : un snapshot
  complet ne contient jamais un arbre déjà couvert par une partie spécifique,
  ce qui rend son contenu prévisible. Un `backup --only full` ne sauvegarde donc
  rien de ces arbres — le run le dit désormais (avertissement + `WARNINGS=` au
  manifeste), au lieu de le faire en silence comme la ligne statique.
  Le manifeste porte `FULL_EXCLUDES=specific` et `restore --part full` avertit
  que la partie est complémentaire.
- `-a` (archive), `--delete`, `--numeric-ids` et `--stats` sont désormais posés
  par le code, plus par la configuration : `RSYNC_ARGS_*` ne porte que les options
  supplémentaires. Laisser `-a` à l'utilisateur garantissait le piège — une valeur
  sans lui fait échouer rsync immédiatement (`--delete does not work without
  --recursive`), et c'est exactement ce qui a cassé une configuration réelle. Les
  valeurs existantes qui contiennent encore `-a` restent valides (doublon inoffensif).
- `LOG_GROUP` couvre aussi `manifest.env` et `manifest.json` : ils portent le
  statut, les parties et les codes d'avertissement du run, et restaient en 600
  alors que le journal du même snapshot était lisible en 640. Les données
  (`full/`, `specific/`) restent privées : partager les journaux n'est pas
  partager la sauvegarde.
- Capacités de fichier : le relevé couvre désormais les binaires du poste
  (`~/.local/bin`, `~/bin`, répertoires visibles de chaque compte) et les
  chemins listés dans la nouvelle clé `CAP_ROOTS`, avec exclusion des couches
  d'images de conteneurs et des caches. Coût mesuré : 0,1 s pour 16
  répertoires contre plus de 120 s pour un `getcap -r /` interrompu.
- SELinux : `meta/selinux/status.txt` (mode, version de politique) et
  `meta/selinux/semanage.txt` (règles locales : fcontext, booléens, ports)
  sont relevés quand le système est étiqueté. Les étiquettes de fichier ne sont
  pas archivées : la politique les recalcule. À la restauration, `restorecon`
  est rappelé, et exécuté si `SELINUX_RELABEL="true"` ; les règles locales sont
  nommées mais jamais importées d'office. Une restauration de la partie `full`
  dans une racine système confie le relabeling à la cible : le marqueur
  `.autorelabel` y est posé, mais seulement si la source était étiquetée, que la
  cible n'est pas le système en cours et qu'elle porte
  `selinux-autorelabel.service` — un marqueur inerte serait un faux espoir.
- `-X` n'est plus demandé quand il ne peut pas aboutir : la version NFS
  négociée est lue sur le montage (`vers=`) et, sous 4.2, `-X` est retiré — les
  attributs nommés n'existent qu'en 4.2 (RFC 8276), donc v3 et 4.0/4.1 payaient
  un aller-retour par fichier pour un `EOPNOTSUPP`. Même retrait sur vfat, exfat,
  sshfs et rclone. Le journal nomme le type, la version et la raison.
- `-A` (ACL POSIX) disparaît des options par défaut (`-aHXS`) : sur un poste de
  bureau il n'y a rien à copier (0 entrée avec ACL mesurée sur `/home`, `/etc`,
  `/srv`, `/opt`, `/var`), et sur une destination réseau le refus est
  structurel — NFS transporte son propre modèle d'ACL, jamais les POSIX — donc
  chaque fichier payait un aller-retour pour un `EOPNOTSUPP` et rsync sortait en
  code 23. Qui a réellement des ACL et une destination locale peut remettre `A` ;
  le code le retire alors tout seul si la destination est réseau, en le
  journalisant.
- Relevé des paquets hors pacman dans `meta/packages/`, avec la commande de
  reconstitution en tête de chaque fichier : `mise.list` (les configurations de
  mise demandent « latest », donc aucune version n'y est écrite — ce relevé est
  la seule trace), `npm.list`, `cargo.list`, `rustup.list`, `pip.list`,
  `pipx.list` quand ils portent quelque chose. Un `README` classe les
  gestionnaires par reproductibilité (pipx/pip/npm, pacman, rustup, puis
  cargo/go qui recompilent). `restore` nomme ce relevé.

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
- Sortie en deux colonnes pour tout ce qui est libellé + valeur : exclusions par
  partie, artefacts de compilation, capacités de fichier, outils mise/npm/cargo,
  minuteries systemd, règles SELinux, capacités refusées, empreintes, `-A`/`-X`
  retirés, et les avertissements qui portent un chemin ou un compte (snapshot
  interrompu, journal inécrivable, référence `--link-dest` introuvable,
  suppression incomplète). Les listes d'exclusions sont annoncées par partie
  (`(full)`, `(specific)`) : une seule ligne laissait croire qu'elles étaient
  communes. Une phrase entière reste une phrase. La colonne des libellés passe à
  48 caractères pour que le plus long tienne sans être tronqué ; le détail des
  exclusions (`logs/exclusions.txt`) quitte la ligne et reste dans le journal.
- Indicateur d'activité pendant les transferts (`ui_run_with_spinner`) : une
  ligne préfixée du tag `[INFO]` pour rester alignée avec le reste de la sortie,
  qui avance une fois par seconde avec le nombre d'entrées, le volume écrit, le
  débit et la durée, en largeurs fixes pour qu'elle ne tremble pas. Pas de glyphe
  animé : la ligne bouge déjà par ses valeurs et son chrono, et redessiner dix
  fois par seconde pour faire tourner une frame n'ajoutait rien.
  Elle s'efface en `--quiet`, `--json`, `--progress`, hors TTY (cron, systemd,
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
