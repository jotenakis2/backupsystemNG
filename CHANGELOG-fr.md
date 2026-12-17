# Journal des modifications

[English](CHANGELOG.md) | Français

## 2.7.1 — 2026-12-17

- **`list` dit quel dépôt il a lu.** Le tableau des snapshots commence désormais
  par deux lignes `[INFO]` : le transport et sa cible (le point de montage en
  local, l'hôte en ssh), puis le chemin de la destination. Deux dépôts — ou
  deux transports — ne rendent plus le même tableau sans le dire.
- **`push` dans l'interface propose les archives chiffrées.** Le menu d'envoi ne
  listait que les fichiers `.tar.zst` : une archive chiffrée avec age
  (`.tar.zst.age`) — celle que la ligne de commande privilégie — n'y
  apparaissait jamais. Le menu lit désormais la même liste que Afficher et
  Tester : claires et chiffrées, de la plus récente à la plus ancienne.

## 2.7.0 — 2026-12-15

- **Le menu Archive de l'interface : afficher, créer, tester.** L'entrée
  Archiver ouvre désormais un menu à trois actions au lieu de créer
  directement : *Afficher les archives* montre les archives du répertoire de
  sortie, *Créer une archive* reprend le parcours d'avant, et *Tester une
  archive* décompresse celle choisie dans `~/.cache/testbsng` pour prouver
  qu'elle se restaure (la clé privée age est demandée si l'archive est
  chiffrée).
- **`list archives` et `archive --test FILE [--key FILE]`.** La CLI gagne les
  deux commandes derrière ces écrans : `list archives` montre les fichiers
  d'archive du répertoire de sortie (taille, date, chiffrement, `--json`
  compris), et `archive --test FILE` en décompresse une dans
  `~/.cache/testbsng` — vidé au préalable — avec `--key FILE` nommant la clé
  privée age d'une archive `.age`.

## 2.6.0 — 2026-12-15

- **Les conclusions d'archive et de push disent où ils sont allés.** Un run
  `--quiet` de `archive` ou `push` se termine désormais avec le même contexte
  que `backup` et `prune` : le transport, la destination et le fichier de
  configuration lu. Deux runs sur deux dépôts — ou depuis deux fichiers de
  configuration — ne laissent plus la même ligne dans `journalctl`.
- **La notification de bureau d'un run réussi reste trente secondes.** L'action
  « Open the interface » porte le fichier de configuration lu par le run et
  n'est utilisable que tant que la notification est affichée ; la notification
  de succès reste donc affichée trente secondes au lieu de huit. Un échec reste
  toujours jusqu'à ce qu'on le ferme.

## 2.5.1 — 2026-12-14

- **Les conclusions de run dans le journal disent où ils sont allés.** Un run
  `--quiet` laisse une seule ligne dans `journalctl` ; elle nomme désormais
  aussi le transport, la destination et le fichier de configuration lu. Deux
  runs sur deux dépôts — ou depuis deux fichiers de configuration — ne
  produisent plus la même ligne. En `ssh`, la destination s'écrit `hôte:chemin`
  pour que le serveur ne soit pas deviné à partir du seul chemin.
- **Créer un fichier de configuration demande le transport et contrôle la
  destination.** « Nouveau fichier… » dans l'interface demande maintenant le
  transport (`local`, `mountpoint`, `ssh`, sous forme de liste), puis la
  destination — en `ssh`, au format `utilisateur@hôte:/chemin`. Elle est testée
  avant toute création : le répertoire doit exister, un `mountpoint` doit être
  porté par un volume monté, et en `ssh` le serveur doit répondre et voir le
  répertoire. En cas d'échec la cause s'affiche et aucun fichier n'est créé ;
  en cas de succès les valeurs choisies sont écrites dans le gabarit semé avant
  l'ouverture de l'éditeur. `config edit` accepte `--transport`, `--destination`,
  `--ssh-host` et `--ssh-path` pour un fichier neuf seulement (refusés sur un
  fichier existant).
- **Un clic sur la notification ouvre l'interface.** Un clic sur la notification
  de bureau de n'importe quel run — réussi ou en échec, local ou `ssh`, backup,
  prune ou archive — ouvre l'interface interactive dans un terminal, lancée avec
  le fichier de configuration exactement lu par le run, et avec `--user` quand
  le run était en mode compte. Les anciennes cibles du clic (journal en échec,
  snapshot local) disparaissent : l'interface montre le dépôt, y compris distant
  en `ssh`. L'action exige toujours `notify-send`, `systemd-run` et un émulateur
  de terminal.

## 2.5.0 — 2026-12-12

- **Un fichier de configuration se crée depuis l'interface.** L'écran
  « Configuration » ne savait que lire : « Modifier » vise le fichier en
  service, et « Charger » refuse un chemin absent. « Nouveau fichier… » demande
  un nom (le suffixe `.conf` est ajouté, sinon le fichier serait invisible à
  « Charger »), le sème depuis le gabarit livré, ouvre l'éditeur et propose de
  le charger pour la session — « non » par défaut. Un nom qui existe déjà est
  refusé plutôt que de devenir « Modifier » en silence. En `--user`, le fichier
  semé vient maintenant du gabarit du COMPTE : celui de la machine porte
  `DATA_ROOT="/home"`, un `LOG_GROUP` et la famille système, donc il passait
  `config check` et n'échouait qu'au premier `backup`.
- **Un dépôt s'initialise depuis l'interface.** La TUI n'avait aucune entrée
  `init`, et sans fichier de configuration elle s'arrêtait avant le menu
  (« configuration file not found ») : au premier lancement, le lanceur de
  bureau ouvrait un terminal, affichait cette erreur et se refermait. Un écran
  « Initialiser un dépôt » ne demande que la destination : le transport se
  déduit du chemin avec la règle du préflight (un volume monté qui n'est pas le
  disque du système ⇒ `mountpoint`, sinon `local`), et `init` écrit ensuite la
  configuration et l'identité du dépôt qui manquaient à l'interface. Fichier
  absent au démarrage, l'écran est proposé avant le menu ; fichier présent mais
  invalide, le refus d'avant, avant de prendre la main, tient toujours.
- **`config edit` accepte une commande d'éditeur avec ses arguments.** Omarchy
  livre `EDITOR="omarchy-launch-editor --inline"` ; la valeur entière était
  cherchée comme un nom de commande unique, d'où « editor not found :
  omarchy-launch-editor --inline » alors que cet éditeur était installé. Le
  programme est désormais le premier mot de `$EDITOR`, le reste lui est
  transmis, et un refus ne nomme que la commande réellement absente.
- **Un run en échec s'ouvre depuis sa notification.** L'annonce de bureau nomme
  désormais le fichier de configuration que le run a lu — il y en a souvent
  plusieurs dans le répertoire de configuration — et le journal du run, et elle
  porte une action qui ouvre ce journal dans un terminal, à la fin du fichier
  où se trouve le verdict (ou avec la visionneuse par défaut du bureau quand
  aucun émulateur n'est trouvé). Un run en échec reste aussi affiché jusqu'à ce
  qu'on le ferme. L'action n'est proposée que si le journal est sur cette
  machine et lisible par le compte de la session : un journal resté sur un
  serveur, ou fermé à ce compte, est nommé mais pas cliquable, et
  `busctl`/`gdbus` ne savent pas attendre une action — ils annoncent sans. Le
  clic est attendu en dehors du run (`systemd-run --user`), parce qu'un
  minuteur systemd arrête tout son cgroup.

## 2.3.8 — 2026-12-04

- **Une vue par machine, contrôlée strictement.** Un dépôt atteint en `ssh` (le
  serveur répond `/dev/sdb1` et son UUID) et en NFS (le client répond
  `serveur:/export`, sans UUID) est un seul dépôt vu de deux endroits.
  L'empreinte n'est plus stockée une fois pour le dépôt : l'identité du dépôt
  garde ce qui lui appartient (schéma, uuid, créateur), et chaque machine
  enregistre sa vue dans `.backupsystem/views/<hôte>.json`.

  Première visite d'une machine : sa vue est enregistrée, et un avertissement la
  nomme. Ensuite le contrôle est strict — une vue qui change est un refus, quel
  que soit le transport. Cela remplace la tolérance de transport de la 2.3.7,
  qui laissait passer un export substitué au même chemin.

  La migration est automatique : un dépôt créé avant les vues garde son empreinte
  dans `identity.json`, et la machine qui l'a créé la recopie dans sa vue au
  premier contact — `identity.json` n'est jamais réécrit, un binaire 2.3.x peut
  donc toujours lire la destination.

## 2.4.0 — 2026-12-05

- **Sockets : copiés comme nœuds inertes, jamais archivés, comptés une fois.**
  `rsync -a` inclut `--specials`, donc un socket est recréé dans le snapshot — un
  fichier inerte sur lequel rien n'écoute, qui peut faire échouer un `bind()` si on
  le restaure sur une machine vivante et que le service ne supprime pas le chemin.
  `tar` ne sait pas stocker un socket : il le saute, et écrivait une ligne par
  socket dans le journal. Le run finit maintenant sur une seule ligne —
  `sockets skipped (data) · 3 sockets · tar cannot archive them` — et le journal
  garde les siennes. Aucun motif d'exclusion ne peut les écarter (rsync filtre des
  noms, jamais des types) ; le README le dit.

- **L'écran d'archive ne propose plus un chemin du serveur.** En transport ssh, le
  champ de sortie était pré-rempli avec `DESTINATION` — le chemin du dépôt **tel
  que le serveur le voit**, inexistant ici — et même une destination locale
  recevait la racine du dépôt, où un tarball n'a rien à faire (le snapshot suivant
  le recopierait). Le champ ne propose plus que `ARCHIVE_DIR` ; en ssh, la
  question dit que le répertoire est LOCAL et nomme l'hôte ; une réponse vide est
  refusée avec la clé à renseigner. `archive help` et les manuels le disent
  désormais aussi : le tarball est local, le snapshot est rapatrié d'abord.
  Et un répertoire de sortie que le compte ne peut pas écrire est refusé **avant**
  le premier geste, en nommant le répertoire, son propriétaire et le compte —
  mesuré sur un `/mnt/archives` de root, où le run annonçait « creating archive »,
  n'ouvrait même pas son journal, puis échouait sur « cannot fetch snapshot », en
  accusant le rapatriement d'un problème de droits.

- **`delete data REF` supprime la partie de CE snapshot, pas tout l'arbre.** La
  référence était ignorée : `delete data 2026-…` répondait « deleting part (data
  tree) data · from 2 snapshots » — le sens de MASSE de la cible — et proposait
  de vider cet arbre dans tous les snapshots. Avec une référence (positionnelle
  ou `--snapshot`), `system` et `data` désignent maintenant cette partie de ce
  snapshot, exactement `delete backups REF --part TREE` ; sans référence, elles
  gardent le sens de masse. Une référence sur une cible qui n'en prend pas
  (`logs`, `restore`, `config`, `store`) est refusée au lieu d'être ignorée — la
  leçon que `delete backups latest` avait déjà donnée. Les deux cibles sont
  désormais dans `delete help` et les manuels, et `--dry-run` ne finit plus sur
  « part deleted » / « restore directories emptied » quand il n'a rien supprimé.

- **`delete` rend sa sortie en deux colonnes.** `INFO deleting snapshot … from the
  data tree` coupait le bloc aligné où elle tombait : toutes les lignes de
  `delete` — et de `delete logs`, `restore`, `store`, `config` — passent
  maintenant par la grille (sujet court, puis le fait), et `check.sh` fige la
  dette restante fichier par fichier, dans les deux sens : elle ne peut que
  diminuer.

- **La TUI peut supprimer un snapshot.** L'écran des snapshots ne faisait que
  lister : l'élagage était la seule façon de libérer de la place, et l'élagage ne
  dit pas « celui-là ». Il propose maintenant les snapshots du dépôt — du plus
  récent au plus ancien, une entrée par snapshot même quand les deux arbres le
  portent — et supprime celui qu'on choisit après une seule confirmation (la TUI
  demande, la CLI reçoit `--yes`, comme pour tout geste destructeur d'ici). La
  suppression en masse reste dans la CLI, où le nom du dépôt doit être retapé.

- **Les minuteurs se retirent un par un.** `schedule remove` était « tout ou
  rien » : toutes les minuteries de la configuration partaient, et le seul moyen
  d'en retirer une était de vider son calendrier et de réinstaller — ce qui ne dit
  rien de l'unité d'archive ni de celle des releases. `--timer NAME` (répétable,
  forme courte `backup-data` ou nom d'unité, avec ou sans `.timer`) retire
  exactement celles-là, `--dry-run` liste ce qui partirait, et un nom que la
  configuration ne possède pas est refusé en code 2 au lieu d'être deviné.
  L'écran de planification de la TUI liste les minuteurs réellement installés et
  laisse choisir lesquels partent (`x` pour cocher, entrée pour valider) ; le
  retrait de toute la planification reste une entrée plus bas.

- **L'arbre data relève les minuteurs du compte.** Le `meta/` de la partie data
  portait les crontabs et les versions d'outils des comptes, jamais leurs
  minuteurs systemd : un snapshot `--user` — un home, restauré seul — ne pouvait
  donc pas dire ce qui se réveille à 02:05, alors que les unités sont dans
  l'arbre. Le bus du compte y est relevé maintenant aussi
  (`meta/systemd/timers-user-<compte>.list`, et `.units` avec leur contenu),
  quand ce bus répond : seule une session vivante en a un, et le résumé ne
  prétend pas avoir vu ce qu'il n'a pas pu interroger.
- **Les minuteurs du compte le disent dans leur nom.** En `--user`, les unités
  portaient les noms nus (`backupsystem-backup-data.timer`) — les mêmes que
  celles de la machine, dans un autre gestionnaire : ni `systemctl`, ni un
  journal, ni un `ps` ne disait laquelle on regardait. Elles finissent maintenant
  par `-user`, et `schedule install` / `schedule remove` effacent les noms
  d'avant : un compte planifié par une version antérieure garderait sinon deux
  minuteurs pour la même famille — deux sauvegardes, deux verrous, deux fois
  l'espace.
- **Un snapshot `--user` porte le tag `USERDATA`.** Tout instantané du mode le
  reçoit en queue de son identifiant (après le `--tag` éventuel) : « celui-ci
  vient du dépôt d'un compte » se lit dans `list`, dans une archive ou côté
  serveur.
- **Le journal rsync stocké garde ses lignes, pas ses trames de progression.**
  Avec `--info=progress2`, le journal ramassait une trame par mise à jour :
  1 032 919 trames, 79,7 Mio de texte pour 37 lignes utiles, 9,99 Mio une fois
  compressé — par snapshot. Seule la dernière trame de chaque ligne est stockée
  (1 084 octets pour ce même run) ; l'affichage en direct, lui, reçoit toujours
  toutes les trames.
- **L'en-tête de la TUI dit son mode.** Deux interfaces identiques au pixel près
  pour deux dépôts différents — celui du compte et celui de la machine —, c'est
  comme ça qu'on restaure le mauvais snapshot. Le titre porte `· --user` et le
  cadre passe au bleu (39) ; le mode machine garde son rose (212). Le curseur
  des menus prend la même couleur (`_tui_accent`, une seule source) : un menu
  rose sous un cadre bleu trahirait le mode deux fois, à tort.
- **Le snapshot `--user` emporte son propre mode d'emploi.** Le `RESTORE.md` écrit
  dans chaque snapshot décrivait la restauration d'une machine entière —
  LVM/LUKS/RAID, fstab, chargeur — et se contentait de prévenir que ces sections
  ne valaient pas pour un dépôt de compte. Le document est maintenant rendu selon
  son mode : un snapshot `--user` reçoit un manuel complet à lui (arbre data,
  `backupsystem --user restore`, règles de cible, liste de contrôle), et les
  sections machine n'y sont tout simplement pas écrites.
- **La TUI tourne en `--user`.** Elle exigeait root et se relançait par `pkexec`
  — alors que toutes les commandes qu'elle ouvre sont accessibles au compte. En
  `--user` elle n'est plus qu'un lanceur : chaque commande relancée porte
  `--user` et la configuration du compte, les écrans de sauvegarde et de
  restauration n'offrent que la famille data, celui de planification ne demande
  que les calendriers data du compte, et `push` (qui sort du home) ne figure
  pas au menu.
- **Le squelette du dépôt n'a plus besoin de posséder sa racine.** En `--user`,
  le squelette était créé par un seul rsync visant la racine du dépôt
  elle-même. Quand cette racine appartient à l'administrateur du serveur,
  rsync tente d'y poser droits, propriétaire et dates : refus (code 23), et le
  run s'arrêtait sur `cannot create the repository skeleton` — alors que les
  dossiers venaient d'être créés. Le squelette s'écrit maintenant un dossier de
  premier niveau à la fois, `--user` ne réclame plus propriétaire, groupe ni
  dates, et le message de rsync est affiché au lieu d'un code nu.
- **`init` garde la grille.** La phrase « no local view of the destination in
  ssh » traversait le rapport en deux colonnes où elle s'insérait ; elle devient
  une ligne `local view (ssh)` — `none: the repository lives on the server` —
  comme les autres faits de l'initialisation.
- **Un échec de verrou dit pourquoi.** `bsng-lock` rapporte la raison que le
  système donne quand il ne peut pas créer — ou retirer — le verrou (`File
  exists` d'un lien mort, montage en lecture seule, retrait refusé) au lieu d'un
  seul `cannot create the lock`. Et le client reprend la ligne `[ERROR] …` de
  l'assistant dans son message fatal : sous `--quiet` (les unités systemd) elle
  n'est jamais affichée, et un run arrêté au préflight n'a pas encore de journal
  — `remote lock failed (code 1)` était donc la seule trace qui restait.
- **Un dépôt, plusieurs transports : c'est l'identité qui fait foi.** Un dépôt
  initialisé en `ssh` enregistre le disque *du serveur* (`/dev/sdb1`, avec son
  UUID) ; le même dépôt atteint en NFS montre au client un export
  (`serveur:/export`, sans UUID). Ces deux vues ne peuvent jamais concorder, et un
  `init --reinit` ne fait que déplacer le problème vers l'autre machine. Quand la
  vue courante est un système de fichiers réseau et que le device diffère, le
  contrôle avertit désormais — en nommant les deux vues — au lieu de refuser :
  l'identité lue sur ce chemin est déjà la preuve que c'est le même dépôt. Un
  disque local avec une autre empreinte reste refusé.

- **Un export réseau peut être monté n'importe où.** L'identité du dépôt
  enregistre le système de fichiers qui le porte, et pour un système sans UUID
  (NFS, CIFS) cela voulait dire le device *et* le point de montage. Sur un export
  partagé, le point de montage ne regarde que le client : `/mnt/nas` sur le
  portable et `/media/NAS` sur la seconde machine désignent le même export, et la
  seconde était refusée sur « wrong mount point … expected /mnt/nas, found
  /media/NAS » — un dépôt que seule la machine qui l'avait initialisé pouvait
  écrire. Le device (l'export) doit toujours correspondre, et sur un système de
  fichiers local le point de montage reste contrôlé : un disque retrouvé monté
  ailleurs veut dire qu'on regarde autre chose. `doctor` suit la même règle et
  nomme l'export reconnu. Un automontage (`.automount` de systemd, autofs) est
  une porte, pas un système de fichiers : il est désormais réveillé une fois
  puis relu avant tout refus sur « virtual filesystem (autofs) », et seul un
  automontage qui reste autofs après un accès est refusé — en le disant,
  parce que cela veut dire que l'export ne répond pas.

- **`schedule` se replie sur cron là où systemd est absent.** Les minuteurs
  demandent un systemd ; Devuan, une partie de Gentoo, Alpine et les conteneurs
  n'en ont pas, et l'outil y tournait sans que rien ne le déclenche jamais.
  `schedule install` écrit maintenant un bloc géré dans le crontab que la machine
  utilise réellement — `/etc/crontabs/root` (busybox crond),
  `/etc/cron.d/backupsystemNG` (Debian, Devuan, Gentoo) ou
  `/var/spool/cron/crontabs/root` — et `remove`, `show`, `status` suivent.
  `--backend systemd|cron|auto` force le choix ; `auto` préfère ce qui est
  *installé* à ce qui est seulement disponible, donc une machine qui a les deux
  reste là où le run vit déjà. Le calendrier est traduit, pas approximé :
  `*-*-* 02:00:00`, `Sun *-*-* 03:00:00`, `Mon..Fri *-*-* 04:30:00`, `Mon,Wed`,
  `*:0/20` et les raccourcis `daily`/`weekly`/`hourly`/`monthly` sont acceptés ;
  tout le reste est refusé en le nommant, entre guillemets, parce qu'une entrée
  cron qui sonne à la mauvaise heure ne le dit pas. L'attente aléatoire de systemd
  devient un décalage fixe par machine (cron ne tire pas au lancement), pour qu'un
  parc ne frappe pas la destination à la même seconde. Mesuré sur Alpine 3.23
  (musl, busybox) : installation, sauvegarde avec empreintes complètes, `verify`,
  et le bloc cron.

- **`doctor` ne prétend plus qu'un second disque est celui du système.** L'identité
  écrite par `init` porte un champ `kind`, et ce champ recopiait le transport :
  `DEST_TRANSPORT=local` donnait `kind=local`, que `doctor` lisait comme « backup on
  the same filesystem as / ». Une destination sur son propre disque, simplement
  déclarée `local` (déclaration qui ne dit que « je n'exige pas de volume monté »),
  recevait donc un avertissement faux — alors que la ligne `filesystem` juste
  au-dessus comparait les UUID et disait vrai. La relation se mesure maintenant sur
  les systèmes de fichiers réels : même disque → l'alerte, avec le périphérique et
  le point de montage nommés ; disque propre → une ligne `ok` qui le nomme. `kind`
  n'est plus lu.
- **Un compte personnel sauvegarde son home sans root.** `--user` est un mode
  explicite et fermé : il ne tourne que sous le compte, lit sa configuration dans
  `${XDG_CONFIG_HOME:-~/.config}/backupsystemNG` au lieu de `/etc`, n'écrit que
  la famille data (`--only data` est implicite, `--only system` est une erreur
  d'usage), exige que `DATA_ROOT` soit le home du compte avec chaque entrée de
  `DATA_PATHS` qui y résout, et que le dépôt porte la marque `mode=user`. Chaque
  condition est vérifiée avant la première écriture, et refusée en la nommant.
  `init`, `config`, `backup`, `list`, `verify`, `archive`, `delete`, `prune`,
  `restore` et `doctor` fonctionnent dans le mode ; `schedule`, `chroot`,
  `server-setup`, `push` et `tui` exigent toujours root, parce qu'ils écrivent
  des unités système ou pilotent des opérations privilégiées. Un dépôt créé
  ainsi appartient au compte pour de bon — root ne l'écrit jamais, `--user`
  n'ouvre jamais un dépôt de machine, et il n'existe aucune conversion dans un
  sens ou dans l'autre. L'identité du dépôt gagne `mode` et `owner_uid`, lues
  comme `system` quand elles manquent : les dépôts existants ne bougent pas.
- **La restauration en mode `--user`.** Famille data uniquement : `--part
  system` et `--part all` sont refusés (l'arbre système, ses montages et le
  relabeling SELinux sont l'affaire de root), `--in-place` est refusé, et la
  cible doit être inscriptible par le compte et hors du dépôt — y restaurer
  écraserait les snapshots qu'on lit. Les fichiers restaurés appartiennent au
  compte : un run `--user` ne peut pas donner un fichier à root, et le transfert
  retire propriétaire et groupe au lieu d'annoncer une fidélité qu'il n'a pas.
- **Le transport ssh fonctionne en mode `--user`.** Le rsync distant tourne sous
  le compte ssh (`rsync`, jamais `sudo rsync`), et les trois assistants —
  `bsng-verify`, `bsng-rmtree`, `bsng-lock` — sont poussés dans `~/.local/bin`
  du compte à chaque run, par chemin absolu, empreintes comparées : un `make
  install` côté client ne peut plus laisser de copie périmée. La racine
  autorisée vient de l'appelant (`BSNG_VERIFY_ROOT`, `BSNG_RMTREE_ROOT`,
  `BSNG_LOCK_ROOT`) au lieu de `/etc/bsng-rmtree.root`, qui n'existe pas pour un
  compte. Aucune règle sudoers, aucun `server-setup`, aucun export NFS : la
  seule permission côté serveur est l'écriture du compte dans SSH_PATH. `doctor`
  contrôle cet accès et les empreintes des assistants au lieu de chercher des
  règles sudo.
- **`schedule` en mode `--user`.** Les unités du compte vont dans
  `${XDG_CONFIG_HOME:-~/.config}/systemd/user` et sont pilotées par
  `systemctl --user` : minuteurs data seulement (une unité système dans un dépôt
  de compte échouerait chaque nuit), chaque `ExecStart` portant `--user` pour
  que le minuteur tourne dans le mode, et aucun ordre sur les cibles système.
  `schedule status` interroge le gestionnaire du compte : il ne présente plus un
  minuteur système homonyme comme celui du compte. Tourner compte déconnecté
  demande `loginctl enable-linger`, ce que la documentation dit clairement.
- **Le reste du mode cesse de faire semblant.** `prune` sans `--only` élaguait
  une famille `system` qu'un dépôt de compte n'a pas (et affichait « nothing to
  prune (system) »), `delete system` répondait « no snapshot » pour un arbre que
  le mode n'écrit jamais, et `update --check` écrivait son état sous `/var/lib`,
  où le compte ne peut pas écrire. L'élagage est data-only dans ce mode,
  `--only system` est une erreur d'usage, `delete system` est refusé, et l'état
  de version vit dans `${XDG_STATE_HOME:-~/.local/state}/backupsystemNG`.
- **Le mode d'emploi du snapshot suit le mode.** `RESTORE-fr.md` rendu pour un
  dépôt `--user` le dit en tête, décrit la restauration de compte (`--part
  data`, cible, propriétaires) et la voie `rsync` nue qui y correspond, et ne
  prétend plus qu'un arbre système se trouve à côté. Le mode d'emploi d'un
  snapshot système ne change pas.

## 2.3.1 — 2026-12-04

- **`init` monte un dépôt ssh en une seule commande.** `--ssh-host` et
  `--ssh-path` écrivent `SSH_HOST` et `SSH_PATH` pendant le même appel, dans
  l'ordre qu'exige la validation — destination, compte, racine, puis transport —
  donc `sudo backupsystem init --transport ssh --ssh-host backup@nas.lan
  --ssh-path /srv/backup` fonctionne sur une machine qui n'a encore aucune
  configuration. Jusqu'ici il fallait une initialisation locale provisoire puis
  trois `config set`, et le manuel présentait ce détour comme si un montage
  local était nécessaire en transport ssh. Il ne l'est pas : rien n'est monté,
  `DESTINATION` n'est pas consulté, et `init` écrit l'identité et les
  répertoires du dépôt sur le serveur par le canal ssh.

## 2.3.0 — 2026-12-03

- **Une commande qui échoue ne se lit plus comme une réponse vide.** `set -e`
  arrête un script sur erreur, mais bash ne le fait pas traverser une
  substitution de commande : un relevé mort à mi-chemin rendait une chaîne vide,
  et l'appelant la prenait pour une lecture. Une liste de paquets coupée entre
  deux fichiers, un snapshot dont `latest` ne résolvait rien, une crontab « qui
  n'existe pas » pouvaient ainsi finir dans une copie qui a l'air complète. Les
  sous-shells héritent désormais du réglage : l'échec arrête le run et nomme sa
  vraie cause, au lieu de produire en silence une copie incomplète.

- **La TUI choisit son fichier de configuration.** Le sous-menu configuration
  gagne une entrée « Charger » : elle propose le fichier par défaut, les autres
  `.conf` du même répertoire, et la saisie d'un chemin. Le choix vaut pour la
  session — l'en-tête nomme le fichier en service, les commandes suivantes
  portent `--config`, et la langue de l'interface suit. Un fichier que le
  contrôle refuse ne prend pas la main : le diagnostic est affiché et le fichier
  qui fonctionnait reste chargé. Le menu se redessine aussi sur un écran propre :
  après trois allers-retours, l'en-tête ne quitte plus l'écran.

- **La liste des snapshots lit le manifeste, et le dit pendant qu'elle lit.** Sur
  un dépôt joint en ssh, le tableau restait figé sur son titre une minute : il
  demandait un `du` distant pour chaque snapshot et résolvait `latest` à chaque
  ligne. Elle lance maintenant le même relevé que la CLI — taille lue dans le
  manifeste, un seul `latest` par arbre — derrière une ligne « lecture des
  instantanés dans le dépôt » : l'écran dit ce qu'il attend.

- **« Appuyez sur Entrée » répond de nouveau après une sauvegarde.** L'invite lit
  le terminal lui-même, et non l'entrée standard qu'un run terminé a pu
  consommer ; le premier plan est repris quand il appartient à un groupe de
  processus disparu. Un `gum` resté d'un menu est retiré avant l'invite, sans
  quoi il lit la touche à notre place. L'en-tête porte en outre la même marque
  que le titre d'un run, avec les mêmes replis quand le terminal ne peut pas la
  dessiner.

- **L'aide et les manuels placent les options de chaque verbe sous ce verbe.**
  L'aide générale listait les verbes, puis reléguait toutes les options dans un
  bloc à la fin : pour savoir ce que prend `backup`, il fallait lancer
  `backup help`, et rien ne le disait. Chaque verbe affiche désormais ses
  options, alignées et d'une troisième couleur. Les manuels suivent, une option
  par ligne avec sa phrase (67 options, les deux langues), les exemples portent
  `sudo`, la section `meta/` dit ce que le répertoire contient plutôt que ce
  qu'il n'est pas, et VOIR AUSSI nomme les programmes que l'outil lance
  réellement : rsync, tar, zstd, age, rclone, systemd.

## 2.2.1 — 2026-12-01

- **Restaurer un seul fichier ne parle plus de disposition ni de chargeur.** Une
  restauration de chemin — `--only etc/ssh/sshd_config` — copie ce fichier sous
  la cible : rien n'est monté, donc rien ne peut s'aplatir, et aucun arbre
  amorçable n'est produit, donc aucun chargeur ne manque. L'outil affichait
  pourtant tout le tableau des systèmes de fichiers, posait « The restore will
  be FLAT : /home, /boot… deviennent de simples répertoires » avec `non` pour
  réponse par défaut, puis avertissait que « GRUB/systemd-boot » n'avait pas été
  restauré. Ni l'un ni l'autre n'avait d'objet, et les deux ne pouvaient
  qu'arrêter ou décourager une restauration déjà exacte : une restauration de
  chemin dit maintenant où le fichier arrive et y va. Restaurer un arbre entier
  annonce toujours la disposition, avertit toujours avant d'aplatir, et nomme
  toujours le chargeur.

- **Une suppression n'annonce plus un succès quand le dépôt est injoignable.**
  `delete older-than`, `delete part` et `delete logs` demandaient leur liste au
  dépôt d'une façon qui perdait l'échec : sur un lien mort, la liste revenait
  vide et la commande répondait « no snapshot older than 3d » ou « nothing to
  rotate » avec un code 0. Un script qui enchaînait croyait la place libérée. Le
  statut du listing est désormais vérifié, et le refus dit que rien n'a été
  supprimé.

- **Trois replis silencieux d'une restauration parlent maintenant.** Quand les
  options de montage d'une cible NFS étaient illisibles, la copie partait sans
  `-X` — capacités et attributs étendus restaient sur le poste — et la
  restauration était annoncée fidèle. Quand l'espace libre ne pouvait pas être
  mesuré, « target, size and space ready » s'affichait quand même, et le manque
  n'apparaissait que des heures plus tard, en plein transfert. Et une table de
  systèmes de fichiers qui échouait en route donnait une liste de points de
  montage tronquée : la restauration reconstruisait moins de systèmes de
  fichiers que l'original en annonçant « the original layout ». Les trois se
  disent au lieu de se supposer.

- **Un échantillon de fichiers tronqué ne passe plus pour un échantillon
  complet.** L'échantillon aléatoire (`--sample`) et celui des sommes de
  contrôle se construisent en parcourant les fichiers ; quand ce parcours
  échouait en route, la liste raccourcie restait cohérente avec elle-même et
  `verify --checksums` validait une couverture incomplète. Le statut du parcours
  est vérifié : le mode échantillon prévient qu'il peut être plus court que
  demandé, et le calcul des sommes échoue au lieu de certifier une liste
  partielle.

- **`prepare-nas.sh` ne se termine plus en échec après avoir fait son
  travail.** Il lisait l'adresse du serveur par `hostname -I`, option que
  certaines versions refusent (l'inetutils 2.8 d'Arch sort 64). Sous `set -e`,
  ce code terminait le script — après les sections utiles : l'installation
  semblait cassée alors que les réglages étaient faits. Il retombe sur la table
  de routage, puis dit que l'adresse est inconnue au lieu d'en imprimer une
  vide.

## 2.2.0 — 2026-12-01

- **Le message « configuration file not found » nomme désormais la commande
  qu'on peut réellement taper.** Sur une installation système,
  `/etc/backupsystemNG` appartient à root : l'ancien conseil — `(run
  'backupsystem init')` — envoyait le premier venu sur un `permission denied`,
  puis sur une seconde erreur qui n'expliquait rien. Le conseil porte maintenant
  `sudo` quand le répertoire de configuration n'est pas inscriptible par
  l'appelant, et le perd quand `--config-dir` désigne un endroit qui lui
  appartient : il est juste dans les deux cas au lieu d'un seul. Un répertoire
  qui existe mais dans lequel on ne peut pas entrer — `/etc/backupsystemNG` en
  750 pour un simple utilisateur — était rapporté comme un fichier absent, ce
  qui envoyait recréer une configuration déjà en place : le message nomme
  maintenant le répertoire et ne propose plus `init`. `config set` sur un
  fichier absent donne le même conseil, au lieu d'un chemin nu.
- **`make install` installe aussi `bsng`**, un lien relatif vers
  `backupsystem`. Les outils générés portent déjà ce préfixe (`bsng-mail`,
  les scripts du NAS) et la documentation écrit `bsng` : le nom court qu'on
  tape vraiment fonctionne. Un lien plutôt qu'un second binaire, donc une
  seule version à tenir. Les deux complétions y répondent.
- **Un snapshot porte désormais de quoi reconstruire un groupe de volumes LVM.**
  Le relevé de stockage disait qu'une entrée reposait sur LVM ; il ne disait pas
  comment le groupe était fait, et c'est précisément ce qui décide du succès de
  `vgcfgrestore`. Quand `vgs` annonce des groupes, la partie métadonnées gagne
  `meta/lvm/vgs.txt`, `pvs.txt` et `lvs.txt` — UUID compris — plus une copie du
  fichier de métadonnées du VG, celui-là même qui est déjà dans l'arbre système
  et que personne ne penserait à aller y chercher. `restore` nomme ce dossier
  quand il existe, et RESTORE.md déroule `pvcreate --uuid … --restorefile`,
  `vgcfgrestore`, `vgchange -ay` : l'UUID du PV est la pièce qui échoue sans un
  mot autrement. Rien n'est écrit quand `vgs` ne répond rien, parce qu'un relevé
  vide se lirait « pas de LVM » au lieu de « rien à décrire ».
- **L'outil a une marque et un lanceur.** `share/icons/backupsystemNG.svg` :
  deux carrés décalés — le snapshot précédent tracé, celui qu'on écrit plein —,
  la même idée que le `⧉` des titres, avec des PNG de 32 à 256 px pour qu'une
  barre n'ait pas à redimensionner. `backupsystemNG.desktop` ouvre la TUI :
  `Terminal=true` parce qu'une TUI sans TTY est une fenêtre qui se referme
  aussitôt, et `sudo` parce que la configuration vit dans `/etc` en 750.
  `make install` pose les deux, `uninstall` les reprend.
- **Les notifications et les pages portent la marque.** La notification de
  bureau passe désormais le nom de l'icône et l'indication `desktop-entry` :
  un échec s'annonce comme backupsystemNG, pas comme une cloche générique — de
  même pour les deux autres clients D-Bus. Les README s'ouvrent sur le logo au
  lieu d'un `#` nu, et les trois chemins (`notify-send`, `busctl`, `gdbus`) sont
  vérifiés par le cas 109 pour que l'indication ne disparaisse pas en silence.
- **RESTORE.md commence par les trois questions qui décident de la
  restauration** — je restaure quoi, le stockage existe-t-il, où est le
  snapshot — et place le travail sur les volumes en premier, parce que rien ne
  peut s'écrire sur un groupe LVM qui n'existe pas encore. LUKS et RAID ont
  droit à leur paragraphe honnête (l'UUID de la grappe n'est *pas* relevé :
  `mdadm --assemble --scan`, ou reconstruction à la main depuis
  `meta/storage.txt`), `meta/` est décrit partie par partie, et le document
  finit sur une liste de contrôle de huit lignes, dont chacune a déjà cassé une
  restauration quelque part.
- **Les grappes RAID sont décrites, pas seulement détectées.** Quand `mdadm`
  annonce des grappes, la partie métadonnées gagne `meta/raid/arrays.txt` — la
  ligne exacte imprimée par `mdadm --detail --scan`, celle qu'attend
  `mdadm.conf`, UUID de la grappe compris — plus la géométrie de chaque grappe
  (niveau, nombre de membres, taille de chunk) et le `mdadm.conf` de la machine.
  `restore` nomme ce dossier quand la pile de stockage montre une grappe. Les
  superblocs restent sur les disques : des disques neufs imposent toujours
  `mdadm --create`, et RESTORE.md dit désormais dans laquelle des deux
  situations on se trouve, et ce que chacune fait à l'UUID de l'fstab.
- **Un minuteur peut désormais se faire entendre sur le bureau.** `NOTIFY` prend
  trois valeurs : `failure` (défaut) ne dit rien quand un run réussit et
  l'annonce quand il échoue, `always` annonce aussi les runs réussis, `off` se
  tait. C'est un problème de minuteur, pas de terminal : un run qui marche
  n'apprend rien, un run qui échoue en silence se découvre des semaines plus
  tard. L'annonce n'est pas un second rapport à tenir à jour — son corps est la
  ligne de conclusion du run, celle-là même que `--quiet` laisse dans le journal.
- Elle ne dépend pas de la distribution parce qu'elle ne parle pas à un bureau :
  elle appelle `org.freedesktop.Notifications` sur le bus de session, le même
  contrat sur toutes les distributions et tous les bureaux. Trois clients, le
  premier trouvé : `notify-send`, puis `busctl` (livré avec systemd, que les
  minuteurs exigent déjà), puis `gdbus`.
- La partie qui n'est pas automatique, et qui est donc écrite : un minuteur
  tourne en **root**, dans le scope système, sans bus de session. La session
  graphique est retrouvée avec `loginctl` (type wayland/x11, active, non
  distante) et sollicitée en tant que son propriétaire via
  `/run/user/<uid>/bus`. Sans session graphique ouverte, rien n'est envoyé et
  rien n'échoue : il n'y a personne à prévenir.
- Rien de tout cela ne peut faire échouer un run : chaque envoi est borné par
  `timeout`, et le code de sortie est déjà décidé quand l'annonce part.
  `doctor` dit dans laquelle des trois situations on est (mode coupé, mode actif
  avec client et session, mode actif sans personne à qui parler).
- **Les titres portent la marque du produit, `⧉`** — deux carrés accolés : les
  deux arbres, `system` et `data`. Elle n'est affichée que si le terminal peut
  la dessiner : le glyphe n'est pas dans toutes les polices (mesuré : cinq
  familles sur la machine de l'auteur, dont aucune n'est celle du terminal), et
  là où aucune ne l'a, le terminal dessine un carré vide à chaque titre — un
  défaut permanent, pire que pas de glyphe. Donc : locale UTF-8, un vrai
  terminal (ni `dumb`, ni `linux` — la console noyau n'a aucun repli de police),
  et une police qui fournit le caractère, demandée à fontconfig (8 ms, une fois
  par run). Sans fontconfig, pas de glyphe. Le journal ne le porte jamais : la
  décoration reste réservée à l'écran.
- L'envoi s'accroche là où chaque commande se termine déjà : le piège EXIT de
  la sauvegarde, celui de `prune`, celui d'`archive`. Une simulation n'annonce
  rien, et un run annulé volontairement (code 9) non plus — interrompre un run
  n'est pas un incident.

## 2.1.2 — 2026-11-29

### Le dépôt naît fermé, et ce n'est plus un réglage

`UMASK` était une clé de configuration, donc une promesse : « backups may contain
secrets ». Mesuré, elle tenait à moitié — le contenu copié garde les modes de sa
source (`rsync -p`), le transport ssh écrit depuis le serveur, et 38 chemins sur
87 étaient de toute façon figés par un mode explicite. Ce qu'elle gouvernait
réellement — 49 chemins — était le pire endroit pour un doute : les fichiers de
`meta/` (crontabs, environnements de shell, listes de paquets, `root-files.list`),
`changes.txt.gz`, `exclusions.txt`, le verrou, les racines `snapshots/{system,data}`
et l'archive — un `tar` de tout le système en 644 avec `UMASK="0022"`.

- le masque devient un invariant : chaque commande crée désormais ses fichiers
  fermés (umask 0077), sans condition ; aucune configuration ne peut plus
  l'affaiblir ;
- la clé disparaît du gabarit, des deux README et de la complétion ; `config get
  UMASK` répond « unknown key » ;
- une configuration d'avant 2.1.2 qui porte encore la ligne est **lue**, la valeur
  ignorée, et l'avertissement dit ce qui la remplace (« the repository is always
  created with umask 0077 ») : un minuteur qui meurt sur sa configuration ne
  sauvegarde plus, donc la ligne n'est pas refusée. Comme tout avertissement il est
  muet sous `--quiet` — c'est `config check` ou `doctor` qui le montre ;
- cas 99 : un run lancé sous `umask 0000` produit un dépôt en 700/600 quand même,
  l'archive en 600, et une ancienne ligne `UMASK="0022"` n'ouvre rien.

### Les racines de restauration portent le nom de leur partie

Les défauts étaient restés sur l'ancien vocabulaire : `RESTORE_DIR_SYSTEM`
pointait sur `/mnt/restore-root` et `RESTORE_DIR_DATA` sur `/mnt/restore-home`,
alors que les parties s'appellent `system` et `data` partout ailleurs — chemins,
manifestes, messages, complétions.

- défauts : `/mnt/restore-system` et `/mnt/restore-data` ; le gabarit les nomme
  désormais avec un commentaire (l'aide de `config show` en dérive) ;
- une valeur écrite explicitement dans une configuration n'est **pas** touchée :
  seuls les défauts changent, et une machine déjà réglée garde ses chemins ;
- les deux README, `docs/design-v3.md` et les cas 03, 12, 55, 56 suivent.

### Ce que le code croyait des droits d'un snapshot

Deux croyances fausses, mesurées sur un vrai dépôt :

- l'outil forçait `2700` sur `<id>/system` et `<id>/data`. La copie qui suit donne
  à la racine de chaque arbre le mode de sa **source** (`/` en 555, `/home` en
  755) : ce mode forcé ne servait à rien, et il aurait été nuisible s'il avait
  pris effet — un `/` restauré en 2700 au lieu de 555 n'est pas utilisable.
  Retiré, avec le commentaire qui l'annonçait. La porte d'un snapshot, c'est le
  dossier `<id>` : 700, 2750 avec `LOG_GROUP`.
- `meta/` : la partie system sortait en 2700 par accident (setgid hérité d'un
  parent à 2750, `mkdir` ordinaire) pendant que la partie data sortait en 2750
  (écrite à la livraison) — donc le groupe des journaux pouvait **lister** les
  noms de `root.conf`, `summary.env`, `cron`, `packages` d'un côté et pas de
  l'autre. Une dernière étape de fermeture, après la livraison, ferme les deux :
  700, 2700 dès qu'un groupe est déclaré.
- quatre commentaires qui attribuaient le verrou au contenu (« les arbres sont en
  2700 root ») nomment maintenant `<id>`, qui est le vrai verrou.
- cas 99 : le contenu garde le mode de sa source, `<id>` et `logs/` passent à
  2750 avec `LOG_GROUP`, et les deux `meta/` à 2700.

### Un snapshot emporte son mode d'emploi et sa configuration

Un arbre de sauvegarde qui ne dit ni comment se remonter ni avec quels réglages
il a été pris n'est utilisable que par la machine qui l'a écrit — c'est-à-dire
par celle qui vient de mourir. Deux fichiers arrivent donc à la racine de chaque
snapshot, à côté du manifeste :

- `RESTORE.md`, **rendu depuis le gabarit livré** (`share/templates/RESTORE.md`,
  installé par le Makefile) : la voie sans l'outil (`rsync -aHAX`, celle d'un
  système de secours) et la voie avec `restore`, les deux jeux de commandes pour
  les deux arbres, l'ordre system → data, et une section **Before you boot** qui
  insiste sur ce qui reste à faire avant le premier démarrage — fstab et UUID
  (`blkid`), chargeur (réinstaller, régénérer, `root=`), initramfs si le support
  change, en-tête LUKS absent de la sauvegarde, relabellisation SELinux. Le
  gabarit est la source unique : le document ne peut pas raconter autre chose que
  ce que `restore` fait sans que le gabarit change aussi ;
- `run-config.env`, la configuration **résolue** (défauts compris) en liste
  blanche : `DATA_ROOT`, `DATA_PATHS`, motifs d'exclusion, `RSYNC_ARGS_*`,
  empreintes, rétentions, calendriers sont recopiés ; `DESTINATION`, `SSH_*`,
  `EMAIL`, `RCLONE_REMOTE`, `AGE_KEY` partent en `<set>` — un relevé, pas une
  fuite de configuration vers chaque archive poussée dans un nuage ;
- le mode d'emploi existe **dans les deux langues**, comme les README :
  `RESTORE.md` et `RESTORE-fr.md`, chacun renvoyant à l'autre, rendus depuis
  `share/templates/RESTORE.md` et `RESTORE-fr.md` ;
- un échec d'écriture est un avertissement, jamais l'échec d'un snapshot ;
- cas 101 : les trois fichiers sont présents dans les deux arbres, les deux
  gabarits sont entièrement remplis, et aucune valeur sensible n'apparaît.

### Tous les avertissements passent à la grille

Un avertissement s'écrivait en une phrase pleine largeur, sans la colonne de
libellé qui aligne le reste du bloc — « WARN setcap missing: file capabilities
not reapplied (…) » à côté de « WARN flattened restore … ». Les 51 avertissements
du code prennent désormais la même forme à deux colonnes : un sujet court dans
la colonne 1, le fait dans la colonne 2 (`WARN capabilities · setcap missing: not reapplied`).
Aucun changement de comportement, aucun code de sortie touché, et les phrases
que les cas de test éprouvent sont conservées mot pour mot dans la valeur.

### `--only` restaure aussi depuis l'arbre data

`--only` (un fichier, un dossier) n'existait que pour la partie system : la
garde répondait « the path is relative to the root of the system snapshot » et
`--part data` était refusé — alors que récupérer un fichier d'un home est le cas
le plus courant, et que le commentaire de `restore_target` annonçait déjà qu'une
restauration partielle en data était légitime. Le chemin nommé est maintenant
relatif à la racine de l'arbre lu (`/` pour system, `DATA_ROOT` pour data),
l'arborescence est recréée sous `--to`, et `--in-place` écrit au chemin
d'origine (la racine enregistrée dans le snapshot, jamais celle de la
configuration d'aujourd'hui).

- cas 100 : fichier et dossier dans les deux arbres, droits conservés, chemin
  absent = code 4, `..` refusé, `--only` sans `--part` refusé en nommant les deux
  arbres, et un fichier effacé revient à sa place par `--in-place`.

### Le journal des modifications existe en deux langues

La documentation du dépôt suivait déjà la règle « anglais par défaut, français
à côté » pour les README ; le journal des modifications, lui, n'existait qu'en
français — or c'est le document qu'un lecteur anglophone ouvre pour savoir ce
qui a changé.

- `CHANGELOG.md` est désormais **l'anglais**, `CHANGELOG-fr.md` le français ;
  les deux se renvoient l'un à l'autre en tête, comme `README.md`/`README.fr.md` ;
- l'historique **entier** est traduit, pas seulement les versions récentes : les
  deux fichiers portent les mêmes 122 titres dans le même ordre, et le même
  nombre de puces (contrôlé avant publication) ;
- les identifiants, commandes, chemins, clés de configuration et noms de
  fichiers restent intacts dans la version anglaise ; seuls les espaces
  réservés entre chevrons et les messages dépendant de la locale sont traduits ;
- `make install` les dépose tous les deux dans `share/doc/backupsystemNG/`.

### Le dossier `meta/` est fermé de la même façon partout

`meta/` porte les relevés qui décrivent la machine attaquable (crontabs,
environnements de shell, listes de paquets, `root.conf`). Il était censé être
fermé — « 2700, le setgid garde le groupe cohérent » — mais le propriétaire
dépendait du transport : en local, `mkdir -p` sous un parent setgid héritait du
groupe des journaux ; en ssh, la création passe par un `rsync` depuis un
répertoire temporaire qui appartient à root, et c'est cette propriété que le
serveur recevait. Mesuré sur le NAS : le snapshot du 29/11 à 12:02 sortait avec
`meta/` en `root:root` et ses enfants en `root:logbkp`, les seuls de tout le
dépôt dans ce cas.

- la politique « fermé » du dépôt pose désormais **700 `root:root`**, dans les
  deux transports, et le setgid disparaît : sous un dossier où le groupe n'a
  aucun droit, il ne servirait qu'à étiqueter des fichiers que root seul lira ;
- la partie data gagne au passage : son `meta/` était en `700 root:logbkp` (le
  groupe pouvait en lister les noms), il est maintenant fermé comme celui de
  system ;
- hors root (cas de test lancé en utilisateur), le `--chown` n'est pas demandé :
  il ferait sortir le rsync en erreur, et le dépôt appartient de toute façon à
  qui l'écrit ;
- cas 99 et 48 : les deux `meta/` sont éprouvés en 700, et le README dit
  explicitement que `meta/` est exclu de `LOG_GROUP`.

### Une veille des releases, qui ne touche jamais à rien toute seule

Mettre à jour un outil qui tourne en root par minuteur demande de répondre à deux
questions séparément : « y a-t-il plus récent ? » et « est-ce que je l'installe ? ».
La première est automatisable, la seconde non.

- `schedule` installe un minuteur quotidien qui lance `backupsystem update --check` :
  la version de la dernière release est comparée à celle des modules, et la
  réponse est écrite dans `/var/lib/backupsystemNG/update-check.env` (644 : une
  alerte doit s'afficher même pour un utilisateur non root) ;
- **chaque** commande affiche alors une ligne, juste après son titre, quand une
  version plus récente existe — `WARN update · 2.1.3 is available …`. Aucune
  commande ordinaire ne fait de réseau : la vérification est datée, et un run de
  sauvegarde ne dépend jamais de GitHub ;
- `sudo backupsystem update` annonce la version, demande confirmation (défaut
  **non**), télécharge la release officielle, refuse une archive qui ne porte pas
  la version qu'elle annonce, construit la mise en scène, contrôle que le binaire
  étagé répond la bonne version, puis copie sur `PREFIX`. Pas de downgrade, pas
  d'installation pendant qu'un run tourne, pas d'installation sans root (le refus
  nomme la commande exacte) ;
- **rien sous `/etc`** : ni la configuration, ni les gabarits. Les nouvelles clés
  arrivent dans `share/templates/`, où `config check` les nomme ;
- `UPDATE_CHECK="off"` retire la ligne d'avertissement *et* le minuteur ;
- cas 102 : la comparaison est numérique (`9.9.9` > `2.1.1`), l'avertissement suit
  le titre une seule fois et se tait sous `--quiet`, `--json` et `UPDATE_CHECK=off`,
  une release plus ancienne est signalée comme telle, et l'installation refusée
  ne télécharge rien.

### La destination ne rentre jamais dans son propre snapshot

`init` refuse déjà une configuration qui se copierait elle-même,
mais la racine « / » en est exemptée : une sauvegarde système voit fatalement le
disque qui porte la destination, et c'est l'exclusion qui l'en écarte.

- en transport `mountpoint` ou `local`, la destination est désormais exclue par un
  motif **ancré sur la racine du transfert** (`/backup/` sous `/srv`, le chemin
  absolu quand la racine est `/`) — un `--exclude=/srv/backup` ne correspond à
  rien quand la racine est `/srv` ;
- ce motif est posé **avant** la liste `EXCLUDE_SYSTEM`/`EXCLUDE_DATA` : rsync
  retient la première règle qui correspond, donc une liste utilisateur qui
  ré-inclut la destination ne peut pas la faire rentrer ;
- quand il s'applique, le run le dit en deux colonnes : `INFO destination excluded
  (forced) · /backup/` ;
- cas 103 : motif ancré, barre finale sur la racine, préfixe trompeur (`/srvx`),
  chemin relatif complet, et silence quand la destination est hors de la racine.

### Le journal parle la même langue que l'écran

Trois écritures coexistaient : les lignes de succès étaient rangées en `[OK]`
dans le journal alors que les trois affichent `[INFO]` à l'écran. Relire un run
après coup obligeait donc à traduire mentalement « INFO à l'écran, OK au
fichier ».

- l'étiquette du journal est désormais **celle de l'écran** : `[INFO]` partout où
  la ligne s'affiche `[INFO]` — `preparation`, `system/data metadata backup`,
  `snapshot created`, les bilans d'élagage et de suppression ;
- la couleur verte continue de dire « réussite » à l'écran, le niveau `OK`
  disparaît du journal (il n'avait aucun lecteur : ni test, ni résumé, ni `doctor`) ;
- ce qui reste distinct, c'est ce qui doit l'être : `[WARN]`, `[ERROR]`, `[DEBUG]`.

### Les fichiers volatils d'un run se lisent dans le groupe

Les compteurs de progression, la sortie brute et les journaux d'archive vivent dans
`${TMPDIR}/backupsystem` (tmpfs, donc rien ne survit au redémarrage) — mais le
répertoire était posé en **2710** : le groupe pouvait le traverser, pas le lister.
Or les noms de ces fichiers portent l'identifiant du run, qu'on ne devine pas de
l'extérieur : `logbkp` avait donc des droits théoriques sur des fichiers
introuvables.

- le répertoire passe en **2750**, comme `.backupsystem` du dépôt : le groupe liste
  et lit les fichiers en 640 ;
- sans `LOG_GROUP`, il retombe à **700 exact** — un simple `chmod 700` laissait
  survivre le setgid d'un passage précédent, et le répertoire restait en 2700
  sans groupe à qui parler ;
- cas 20 : mode du répertoire volatil, groupe, et mode/groupe d'un fichier du run.

### L'aide d'une commande, pas l'aide de tout

`backupsystem --help` faisait défiler toutes les sections pour retrouver une option :
`--layout` de `restore`, `--health` de `verify`. Chaque commande a maintenant la sienne.

- `backupsystem <commande> help` — et `help <commande>`, et `<commande> --help`, qui
  disent exactement la même chose ;
- `backup help` montre `BACKUP`, la famille de données et le verrou ; `restore help`
  montre `RESTORE` ; `verify help` montre `VERIFICATION` ; `archive` et `push`
  partagent `ARCHIVE / CLOUD` ; `prune` et `schedule` leurs sections respectives ;
- une commande sans section propre (`list`, `delete`, `doctor`, `config`, `tui`,
  `update`, `version`, `server-setup`) affiche son entrée et ce qu'elle fait, jamais
  les options d'une autre ;
- **demander l'aide n'exécute rien** : l'aiguillage est posé avant le dispatch des
  commandes (`backup help` lançait une sauvegarde), et avant `version` ;
- une seule source : la page complète porte des marqueurs invisibles, et la page
  d'une seule commande est découpée dessus. Aucune reconnaissance de texte, donc
  aucun pari sur la casse d'un titre ;
- `backupsystem help` sans argument reste la page complète, inchangée au caractère
  près (vérifié par `diff` avant/après) ;
- une commande inconnue (`help nope`) reste une erreur d'usage (code 2) ;
- l'aide d'`init` nomme les clés que ses options écrivent : `--destination` →
  `DESTINATION`, `--transport` → `DEST_TRANSPORT` (rien quand l'option est omise),
  `--reinit` n'écrit aucune clé ;
- `config help` sépare enfin les deux besoins : la **liste** des clés et leur **type**
  ne lisent pas le fichier (il est en 600 root, et découvrir qu'une clé existe ne
  doit pas être un privilège) ; seule la **valeur courante** l'exige, et son absence
  se dit (`not read: … is not readable — sudo for the value`) au lieu de faire
  échouer la commande ;
- `restore help` explique `--source` : l'entrée de données à restaurer seule,
  donnée en absolu (`/home/alice`) ou relativement à `DATA_ROOT` (`alice`), et ce
  qui se passe sans elle (toutes les entrées enregistrées) ;
- `restore help` explique `--layout-map` : le périphérique imposé, point de
  montage par point de montage, quand le fstab du snapshot nomme un UUID disparu
  et que plusieurs partitions conviendraient — cela fixe le rapport et ce qui est
  monté, jamais les données écrites ;
- `restore help` se ferme sur un paragraphe `LAYOUT` qui résume la disposition d'un
  coup d'œil (arbre aplati, `auto`/`smart`/`flat`, ce qui fait accepter une
  partition, l'ambiguïté, le démontage en sortie), au lieu de laisser le lecteur
  recoudre cinq options.

## 2.1.1 — 2026-11-29

### La conclusion nomme l'arbre

Un run minuté ne laisse qu'une ligne dans `journalctl` — l'argv de l'unité n'y
est pas — et elle ne disait pas si le snapshot écrit était `system` ou `data` :
deux runs de la même nuit se ressemblaient, et il fallait rouvrir l'unité
systemd pour savoir lequel avait tourné.

- `backup (data) <id> success: …`, et `backup (system, data) …` quand les deux
  arbres du run ont été écrits ;
- la mention est aussi sur le `dry run` et sur la conclusion d'**échec** : elle
  est calculée dès la résolution des familles, donc un run qui meurt sur un
  dossier du dépôt nomme encore ce qu'il devait écrire ;
- `prune` la portait déjà (`prune (data): …`), `archive` aussi : la sortie
  `--quiet` est maintenant homogène d'un bout à l'autre ;
- les deux README et les pages de manuel reprennent la ligne réelle du binaire.

## 2.1.0 — 2026-11-28

### Archives chiffrées, et un envoi qui dit ce qu'il envoie

`archive` savait produire un `tar.zst` que n'importe qui pouvait lire — y compris
le fournisseur d'un nuage, dernier endroit où l'archive atterrit. `age` chiffre
désormais en une seule passe : `tar` envoie son flux zstd dans `age`, donc le
clair ne touche jamais le disque, et l'empreinte porte sur le fichier chiffré.

- `AGE_KEY` nomme un fichier de clés **publiques** (destinataire `age1…` ou clé
  SSH ed25519/RSA, une par ligne — plusieurs clés = plusieurs portes) ; la
  validation refuse un chemin relatif, un fichier illisible et une clé PRIVÉE ;
- `push` envoie `.age` quand il existe, et `UNENCRYPTED_PUSH` (allow|warn|refuse,
  défaut warn) décide de ce qu'il fait d'une archive en clair ;
- `archive --no-encrypt` laisse une archive en clair malgré `AGE_KEY`, pour un
  run seulement, et le dit ;
- `doctor` annonce le chiffrement et son nombre de destinataires ;
- restaurer une archive chiffrée reste manuel (`age -d -i` puis `tar -xf`) : la
  clé privée n'est pas sur la machine qui sauvegarde.

### Les dépendances disent quelle FONCTION elles servent

Une seule liste mêlait le socle et les outils d'une fonction : un `zstd` absent
faisait échouer `doctor` alors que seule `archive` en dépend, et `rclone`
n'y figurait pas du tout — `push` échouait seul, sans diagnostic.

- `dependencies · core` est fatal (45 commandes) ; chaque autre ligne nomme une
  fonction (`archive`, `push`, `tui`, `schedule`, `restore layout`, `chroot`,
  `system metadata`, `filesystem probe`, `btrfs metadata`, `selinux restore`,
  `ssh transport`, `throttling`, `backup --go-snapshot`, `bsng-mail`) et dit ce
  qui est perdu ;
- les lignes d'une fonction non atteignable depuis la configuration courante
  sont omises plutôt qu'averties ;
- `make audit-deps` (tools/audit-deps.py) confronte la liste au code : 0
  déclarée sans appel, 0 appelée sans déclaration. Il a trouvé douze oublis
  (`basename`, `cksum`, `comm`, `gzip`, `mountpoint`, `xargs`, `bash`, `mount`,
  `umount`, `blkid`, `lsblk`, `chroot`) et une fausse dépendance (`nproc`).

### Le courriel : un repli, un test, et la bonne interface

- `mail` sans MTA échoue (« Cannot start /usr/sbin/sendmail ») ; `_send_mail`
  essaie la commande configurée puis, une seule fois, `bsng-mail`, qui parle
  SMTP depuis le compte msmtp de l'utilisateur (repli sous `sudo`, où `HOME`
  vaut `/root`) ;
- `doctor` propose un envoi de test dès que `EMAIL` est renseigné : il demande,
  jamais sous `--json`/`--quiet`, et `--yes` en réponse non interactive ;
- quand le mailer remet à `sendmail`, `doctor` propose de publier le compte
  trouvé sous `/etc/msmtprc` (msmtp ne lit que ce fichier en root), avec accord
  et sans jamais écraser ;
- `MAIL_COMMAND` suit l'interface de `mail(1)` (`-s <sujet> <destinataire>`) :
  `msmtp` seul ne convient pas, `doctor` le dit au lieu de laisser échouer un
  envoi.

### `doctor` : une seule grille, et des niveaux vérifiés

- la colonne des libellés est calculée sur le contenu (plancher 28, plafond 40)
  au lieu d'être figée ; les lignes DEBUG passent par la même grille que le
  reste ; le verdict aussi ;
- un niveau inconnu (`_doc_row INFO`) ajoutait une ligne que le rendu ne savait
  pas afficher : elle disparaissait sans un mot. Les niveaux sont validés, et
  un niveau inconnu sort en erreur ;
- la question du test de courriel se pose APRÈS l'arrêt du chrono : posée
  pendant, elle était effacée par le dessinateur, qui continuait à tourner.

### ssh : ce qui échouait en silence

- `delete logs`, `delete store` et la restauration des étiquettes SELinux
  interrogeaient le montage local : en ssh, ils sortaient en 0 sans rien faire.
  Ils interrogent le dépôt ;
- `verify --quiet` et `prune` rapportaient « unexpected failure » sur un code
  documenté (le piège ERR transformait 4/5/10 en 1) ;
- une racine autorisée plus LARGE que `SSH_PATH` fonctionne : `doctor` le dit en
  avertissement au lieu d'annoncer que chaque sauvegarde échouera.

### Divers

- `list` proposait `--files`/`--parts`, refusés en 2 : la complétion suit
  maintenant les options réelles ;
- la TUI nomme `gum` comme dépendance, et l'annonce quand elle manque.


### Un partage CIFS/SMB n'est pas un dépôt

SMB2/3 ne transporte aucune métadonnée POSIX : le serveur attribue chaque objet à
l'utilisateur de la session et stocke les modes de son `force create mode`, pas
ceux que rsync a posés. Mesuré sur un partage Samba 4.x, un fichier créé en 0640 :
0666 sans option, 0766 avec `modefromsid`, 0666 de nouveau avec
`vfs objects = acl_xattr` (et aucun `security.NTACL` écrit) — alors que le client
relit 0640 dans les trois cas. Aucune sonde lancée sur cette machine ne distingue
donc un bon partage d'un mauvais, et une restauration rendrait des clés privées
lisibles par tous.

- `init` REFUSE la configuration sur CIFS/SMB, et le préflight refuse de
  nouveau avant le premier octet (un montage peut changer après l'init) ;
- `doctor` signale un échec, il ne se contente plus d'un avertissement ;
- `dest_supports_xattrs` ne compte plus CIFS comme porteur d'attributs ;
- restaurer vers CIFS retire `-o`/`-g` (`--no-owner --no-group`) et le dit, au
  lieu de compter des propriétaires non restaurés ;
- `archive --output` sur le partage reste la bonne façon d'y déposer quelque
  chose : les métadonnées vivent dans l'archive.

### Les échecs ne passent plus pour des succès

- **ssh** : l'empreinte du système de fichiers est comparée à celle enregistrée
  (la branche ssh rendait 0 sans rien comparer ; mesuré : identité OLD-UUID
  contre un serveur qui répond NEW-UUID, run en 0) ;
- **fin de transfert** : l'arbre de la famille doit exister dans le nouveau
  snapshot. Mesuré, arbre remplacé par un dossier vide en cours de route :
  « snapshot created · 0 file » et manifeste `success`, les fichiers transférés
  atterrissant à côté. Le snapshot n'est plus signé, le run sort en 5 ;
- **`backup --sample N`** : sans fichier éligible (tous au-dessus de 10 Mio), il
  refuse au lieu de lancer une copie intégrale qui portait le tag `sample` ;
- **`restore --part data`** : un arbre absent, ou un snapshot sans `DATA_PATHS=`,
  sort en 4 (avant : rc 0 et « restore finished » sans avoir rien restauré). Le
  repli qui relisait les entrées construisait `snapshots/data//chemin/absolu` ;
- **`prune`** : une suppression ratée ne compte plus comme supprimée, sort du
  total d'espace libéré, et fait échouer la commande en 5 (avant : bilan
  « 1 snapshot deleted », rc 0, snapshot toujours là). `return 5` était en prime
  converti en « unexpected failure (code 1) » par le piège ERR.

### La racine autorisée des aides serveur vient de la configuration

Les trois aides du transport `ssh` (`bsng-lock`, `bsng-verify`, `bsng-rmtree`)
avaient `/media/diskusb/data/backup` comme valeur de repli **codée en dur**, et
`prepare-nas.sh` un compte par défaut (`${SUDO_USER:-olivier}`) : c'était le
chemin d'une installation particulière, pas une valeur neutre. Chez quelqu'un
d'autre, les aides confinaient à un dossier inexistant — soit tout était refusé
avec un message parlant d'un chemin inconnu, soit l'écriture était autorisée
sous une arborescence qui n'était pas la sienne.

- `prepare-nas.sh` exige `--root` (ou `BSNG_RM_ROOT`) et `--user` (ou
  `SUDO_USER`), valide que la racine est **absolue et différente de `/`**, et
  `server-setup` lui transmet `SSH_PATH` et le compte de `SSH_HOST`.
- Les trois aides **refusent de tourner** sans racine déclarée : code 4 avec un
  message qui nomme `/etc/bsng-rmtree.root` et la commande de réparation. Un
  chemin de repli, même « raisonnable », ne peut pas être correct pour tout le
  monde.
- L'usage reste prioritaire sur la configuration : un appel fautif rend 2, pas 4.
- `config_validate` refuse `SSH_PATH=/` — qui vidait le confinement de
  `bsng-rmtree` (racine vide, motif `/*` acceptant tout) — et les chemins
  relatifs.
- `server-setup` compare désormais `/etc/bsng-rmtree.root` à `SSH_PATH` : un
  dépôt déplacé, ou le fichier effacé, réinstalle au lieu de répondre
  « nothing to do » alors que chaque verrou échoue ensuite en 4.
- `doctor` sonde le même fichier et avertit au lieu de donner un feu vert.
- La commande d'installation distante n'est plus protégée deux fois : `%q` par
  mot **puis** une paire d'apostrophes se refermait sur une apostrophe du chemin
  (`/srv/a'b`) et le serveur répondait « unexpected EOF ».


### `backup --sample N` : un instantané de test en quelques secondes

Éprouver les transports (local, nfs, ssh), `verify`, `list`, `restore`,
`prune`, `archive` ou `push` demandait un run complet — des heures sur un poste
de bureau. `backup --sample N` n'écrit qu'un **instantané de test** : au plus N
fichiers ordinaires par arbre, tirés au hasard, chacun de moins de 10 Mio.

C'est un vrai snapshot — manifeste, métadonnées, arbre dense par `--link-dest` —
donc tout ce qui le lit ensuite fonctionne sans aménagement. Trois choses le
distinguent d'une sauvegarde, et aucune n'est silencieuse :

- l'identifiant porte le tag `sample` (`2026-11-27T19-17-55+0100-sample`, ou
  `…-essai-sample` avec `--tag essai`) ;
- la console écrit `WARN sample mode (data tree) 10 files drawn at random, each
  under 10 MiB — TEST snapshot, not a backup` ;
- le drapeau force les empreintes complètes (`--checksums`), sans quoi `verify`
  refuserait l'instantané (« has no checksums »).

Le tirage écarte les fichiers de plus de 10 Mio, ne traverse pas un montage
(`-xdev`) et remet les chemins relatifs à leur source, ce qu'attend
`rsync --files-from` — avec `--from0`, la liste étant séparée par des NUL : sans
lui, rsync lit des lignes et n'en copie qu'une (mesuré : 10 tirés, 1 copié).

CLI seulement : la TUI ne le propose pas. `--sample 0` ou `--sample abc` sont
refusés (rc 2), et le drapeau l'est aussi sur les commandes qui ne l'emploient
pas.


### La saisie d'un calendrier est guidée et vérifiée

Le champ s'appelait « type something » : `vdfklfdkldsd` était accepté, la
commande composée avec, et le refus n'arrivait qu'après « Installer la
planification ? ». Trois changements :

- une ligne de syntaxe, une seule fois, avant les cinq questions :
  « syntaxe systemd, par ex. « Mon..Fri *-*-* 03:00:00 » ou « *-*-1,15 04:30 »
  — vide = pas de minuterie » ;
- chaque valeur est validée à la frappe, avec le **même juge que la CLI**
  (`systemd-analyze calendar`) : le refus arrive là où l'erreur se corrige, avec
  l'expression citée et le renvoi à `systemd.time(7)` ;
- la valeur fautive reste dans le champ, donc on la corrige au lieu de la
  retaper de zéro. Vide passe sans reproche : c'est « pas de minuterie ».


### Un plan vide proposait de sortir, pas de faire

Deux fois le même manque, après le retrait des questions inutiles : quand le
plan était vide, la TUI rendait la main sans rien proposer, alors qu'un menu
interactif est justement là pour éviter d'aller éditer un fichier à la main.

- **Planification** : un fichier sans aucun calendrier affiche son plan (tout
  « not installed ») puis demande **« Aucun calendrier dans le fichier : en
  saisir à la main ? »** — et la saisie des cinq calendriers suit, valeurs vides
  par défaut. Un plan non vide garde sa question « Utiliser ces calendriers ? ».
- **Élagage** : quand la politique garde tout, la TUI le dit (« rien à élaguer :
  la politique du fichier garde tous les instantanés ») et propose d'ouvrir la
  configuration pour la changer, au lieu de rendre la main sur une pause muette.


### La planification ne demande plus d'installer un plan vide

Même défaut que l'élagage, un cran plus loin : après avoir montré les
calendriers, « Installer la planification ? » était posée même quand le plan
n'installait **aucune** minuterie.

`schedule install --dry-run --json` rend le plan en une ligne —
`{"unit_dir":"…","timers":4,"removals":0,"units":[…],"remove":[…]}` — et la TUI
lit ces deux chiffres. `timers` nul **et** `removals` nul : rien à poser, rien à
retirer, retour au menu. Les deux, parce qu'un plan vide n'est pas toujours sans
effet : sur un dossier qui porte déjà des unités, il en retire — et là la
question reste légitime. Comme pour `prune`, `--json` exige `--dry-run`.

Deux corrections au passage : `ui_kv` respecte maintenant `--json` (le bloc en
deux colonnes de `schedule install --json` sortait avant l'objet, ce qui rendait
la sortie imparable) ; et la TUI ne coupe plus la sortie du binaire avec
`head -1` — le SIGPIPE qui en résultait, joint à `pipefail`, terminait la TUI.


### La TUI n'élague pas quand il n'y a rien à élaguer

Après l'aperçu, la TUI demandait **« Appliquer ces suppressions ? »** même quand
le plan était vide — une question à laquelle il n'y avait rien à répondre, et un
« oui » qui lançait un élagage sans objet.

`prune --dry-run --json` rend désormais le plan en une ligne par arbre —
`{"family":"data","policy":{…},"snapshots":3,"kept":1,"to_delete":2,
"to_delete_ids":[…]}` — et la TUI lit ce chiffre : `to_delete` nul sur tous les
arbres, pas de question, retour au menu (l'aperçu vient d'expliquer pourquoi,
arbre par arbre). Le chiffre plutôt que la phrase : reconnaître « nothing to
prune » dans une grille casse au premier changement de libellé, ce que ce
chantier vient justement de faire.

`--json` décrit un plan : sans `--dry-run`, la commande refuse et le dit.


### Planning : on montre les calendriers du fichier, puis on choisit

L'entrée « Planification → Installer » demandait trois valeurs tapées au clavier
avec des défauts codés en dur (`02:00`, `Sun *-*-* 04:00:00`) — donc sans jamais
montrer les calendriers du fichier, et en proposant des horaires que la
configuration ne contenait pas. La TUI affiche maintenant le plan du fichier
(`schedule install --dry-run` : une ligne par travail et par famille), puis
demande **« Utiliser ces calendriers ? »**. Sur non, elle reprend les cinq
calendriers un par un, avec la valeur du fichier comme défaut, et un champ laissé
**vide** veut dire « pas de minuterie pour ce travail ».

Le préalable était que la CLI sache le dire : `--prune-calendar` écrasait les
deux familles, `--no-prune` les deux aussi, et rien ne retirait la seule
sauvegarde d'une famille. Quatre drapeaux nommés entrent donc —
`--backup-calendar-system`, `--backup-calendar-data`,
`--prune-calendar-system`, `--prune-calendar-data` — où une valeur vide retire
cette minuterie-là. Le bloc d'installation nomme la vraie source (« not
installed (--prune-calendar-system is empty) », et non la clé du fichier quand
la réponse vient d'un drapeau), et une expression refusée est citée sous le nom
du drapeau qui l'a portée.

Deux corrections trouvées en chemin : `schedule install --dry-run` écrivait bien
aucune unité mais **activait les minuteries** (daemon-reload puis
`enable --now`) — la simulation ne touche plus à systemd et le dit ; et le bilan
d'une simulation ne dit plus « schedule installed » mais « schedule (dry run) ».

La ligne `Command:` de la TUI cite désormais les arguments tels qu'on pourrait
les retaper : un argument vide s'écrit `''`, les valeurs à espaces sont entre
guillemets.


### Les lignes de `prune` dans la grille, et la confirmation de `--yes`

Trois lignes restaient en prose au milieu d'un bloc en deux colonnes :

    INFO    nothing to prune in the system tree (no snapshot)
    INFO    2 orphan logs deleted in /media/NAS/backup/.backupsystem/logs
    INFO    Delete 1 snapshot from /media/NAS/backup/nfs/<hôte>/snapshots/data? → yes (--yes)

Les deux premières sont devenues des lignes de la grille — `nothing to prune
(system)` / `no snapshot` (ou `retention satisfied`), et `orphan logs deleted` /
`2 · <dossier>`. La troisième était le plus gênant : elle se lit comme une
question posée et laissée sans réponse, alors que c'est l'enregistrement d'une
réponse venue du drapeau. `ui_confirm` écrit désormais

    INFO    confirmed (--yes)     Delete 1 snapshot (data tree)

— la décision en libellé, la question sans son `?` en valeur, et sans le chemin
complet qui remplissait la colonne pour redire la destination déjà annoncée en
tête de bloc.


### `prune` sans `--only` n'élague que les familles actives

Une configuration qui ne sauvegarde plus le système (`BACKUP_SYSTEM=false`)
entendait quand même, à chaque `prune` sans `--only` :

    INFO    nothing to prune in the system tree (no snapshot)

Deux choses fausses d'un coup : la ligne parle d'un arbre que cette
configuration n'écrit plus, et elle décrit comme un simple constat une passe qui,
si des snapshots système existaient, les aurait supprimés — une suppression que
personne n'a demandée en passant le drapeau à `false`.

`prune` sans `--only` ne parcourt donc plus que les familles actives, comme
`backup`, la TUI et `schedule install`. `--only system` reste la façon explicite
de faire le ménage dans une famille éteinte, et le dit alors franchement. Les
deux familles éteintes ensemble : refus d'usage nommé (`BACKUP_SYSTEM and
BACKUP_DATA are both false`), pas un run à vide. L'aide, les deux pages de
manuel et les deux README le disent.


### La TUI n'élague plus avec une politique tapée au clavier

L'entrée « Prune » demandait quatre nombres par arbre — huit questions pour
recopier des `KEEP_*` que `prune` lit déjà dans le fichier de configuration. Un
chiffre tapé là ne survivait pas au run suivant, alors que la configuration est
l'état : la TUI applique donc le fichier, comme la CLI.

    Aperçu des suppressions :     ← prune --dry-run --yes, la politique du fichier
    Appliquer ces suppressions ?  ← si l'aperçu a réussi
    prune --yes

Deux conséquences voulues : l'aperçu affiche la politique réellement appliquée
(ligne `policy (system)` du binaire), et un aperçu en échec — politique vide
pour un arbre, dépôt illisible — n'est plus suivi de « appliquer ? » : le refus
est déjà dit, la question n'aurait plus de sens. `_tui_run` et `_tui_paged`
publient leur code de retour dans `TUI_LAST_RC` pour ce seul usage.


### `verify --sample` ne dit plus « all recorded files »

Le mode affiché venait du seul manifeste (`CHECKSUMS=full`), pas du contrôle
réellement fait : un `verify --sample 200` sur un instantané aux empreintes
complètes annonçait

    check    SHA-256 checksums: 200 (all recorded files)

trois cents empreintes en moins. Le rapport lit maintenant ce qui a été fait :

    SHA-256 checksums: 200 of 454 (sample)      # --sample 200
    SHA-256 checksums: 454 (all recorded files) # sans --sample

Le total est celui de `checksums.sha256` (454), pas le nombre de fichiers du
manifeste (446) : c'est la liste qu'on a tirée au sort. Un `--sample` plus grand
que la liste lit tout, et s'annonce donc comme complet — c'est la lecture qui
décide, pas le drapeau. Le JSON suit (`"mode":"checksums-sample"`).


### TUI en français, CLI inchangée

La TUI parle désormais la langue de `TUI_LANGUAGE` (`auto` suit `LANG`, `fr` et
`en` forcent) : menus, questions, confirmations et messages sont traduits. La
CLI, le journal du run et les pages de manuel restent anglais — un run lancé
depuis le menu se lit donc exactement comme un run lancé depuis un terminal, au
lieu de mélanger deux vocabulaires dans le même écran.

Les textes sont des données, pas du code : `share/backupsystemNG/tui/en.conf` et
`fr.conf`, une paire `CLÉ=texte` par ligne, lues **sans eval**. Une clé absente
d'une traduction retombe sur l'anglais (et non sur le nom de la clé), donc une
traduction incomplète reste utilisable.

Le préalable était de découpler les choix de leurs libellés : la TUI reconnaissait
un choix en comparant le texte rendu par gum (`case ${choice#*  } in "System")`),
ce qui tombait en silence dès que le libellé changeait. `_tui_choice_index` rend
maintenant la **position** de la ligne choisie, et les huit menus décident sur ce
nombre — le cas 85 refuse le retour d'une comparaison de texte.

Mesuré sur le binaire, faux `gum` en travers du chemin : `TUI_LANGUAGE=fr` →
« Sauvegarder … Quitter », `TUI_LANGUAGE=en` → « Backup … Quit », `auto` +
`LANG=fr_FR.UTF-8` → français, `auto` + `LANG=C` → anglais. Une traduction
amputée d'une clé rend l'anglais pour cette clé et garde le reste traduit.


### Le compteur d'attente s'arrête avec son processus

`ui_ticker_start` surveillait `$PPID` : dans un sous-shell bash, `$$` garde la
valeur du shell principal et `$PPID` celle du **grand-parent**. Le compteur
observait donc le processus qui a lancé le CLI — le shell, ou la TUI — et non le
CLI lui-même : une commande terminée (ou tuée) laissait son compteur dessiner
toutes les secondes tant que ce parent vivait. Constaté dans la TUI :
`INFO reading (data tree) 31s`, 32s, 33s… pendant des minutes après la fin de
la commande.

Le garde est désormais `$$`, le PID du CLI : il disparaît avec lui. Mesuré avec
un CLI qui meurt à 2 s et un parent qui vit 6 s — deux trames (0s, 1s) et rien
ensuite, au lieu d'une boucle jusqu'à la mort du parent.

Reste la course d'une seconde : le compteur dessine APRÈS son `sleep`, donc si
le CLI meurt pendant ce sommeil, la trame suivante arrivait après le verdict et
y restait collée. Il revérifie maintenant la vie du CLI avant chaque trame, et
n'efface sa trame en sortant que si le CLI vit encore — sinon l'effacement tardif
emportait la ligne que le père venait d'écrire. C'est ce qui faisait disparaître
l'invite « Press Enter to return to the menu… » de la TUI après `verify` : elle
était posée, puis effacée par la trame du compteur, et la TUI attendait une
touche sans rien demander. Mesuré : CLI mort à 2,5 s, invite écrite juste après,
parent vivant 6 s → trames 0s/1s/2s, aucune après le verdict, invite intacte.


### TUI : une action qui échoue ne ferme plus la TUI

`backup --only system` sur une configuration où `BACKUP_SYSTEM=false` est un
refus d'usage (code 2) : la TUI composait la commande, le refus s'affichait…
puis la TUI **se terminait** sur

    ERROR   unexpected failure (code 2, line …): return "${rc}"

`_tui_run` et `_tui_paged` rendaient le code de la commande à `main`, qui porte
le piège ERR : un code non nul y passait pour un défaut imprévu et sortait. Ils
rendent maintenant 0 — l'échec est déjà dit par `backup: failed (code 2)` — et
le menu revient.

Et la question « What should be backed up? » ne propose plus une famille
désactivée : les choix sont construits depuis `BACKUP_SYSTEM` / `BACKUP_DATA`,
une seule famille active est annoncée et utilisée directement, aucune ne fait
refuser la commande avec un message. La ligne `Command:` n'a plus de double
espace quand aucun `-c` n'est passé.


### TUI : la liste s'affiche, les commandes montrées sont complètes, verify ne ment plus

Trois constats de la passe de validation.

`gum table` servait à **afficher** la liste des snapshots : c'est un sélecteur
interactif (flèches, ENTER) qui redessine en boucle et ne rend la ligne choisie
qu'à la touche — l'en-tête s'affichait seul, puis les lignes sortaient en CSV
après ENTER. La liste est maintenant un tableau en texte aligné, dans le pager,
sans rien à choisir.

La ligne `Command:` annonçait `backupsystem backup --tag test`, sans le
`-c /etc/…` réellement utilisé : elle montre désormais la ligne complète
(`backupsystem ${TUI_ARGS[*]} …`), backup, restore et schedule.

`verify` proposait « Integrity: SHA-256 checksums » sur un snapshot antérieur
aux empreintes : la commande refusait (code 4) et la TUI affichait en plus
« unexpected failure … return "${rc}" ». Deux corrections : le menu lit la
présence de `checksums.sha256` (même critère que `verify`) et ne propose que le
contrôle de lisibilité quand il manque ; et `cmd_verify` sort par `exit` avec
son code documenté (4, 10) au lieu de `return`, qui réveillait le piège ERR du
point d'entrée.

Enfin, un compteur d'attente en cours est arrêté par `die` / `_on_err` : sa
dernière trame ne survit plus au verdict.


### `BACKUP_<famille>=false` supprime aussi l'unité d'élagage

`schedule install` n'installait pas la sauvegarde d'une famille désactivée, mais
laissait son **élagage** en place : « les snapshots existants gardent une
politique ». Faux dans le cas qui compte : une configuration secondaire comme
`nfs.conf` (`BACKUP_SYSTEM=false`) n'écrit jamais l'arbre system de SON dépôt —
il n'y a donc aucun snapshot à y faire vieillir, et l'unité tournait pour rien.
Pire, la ligne de résumé accusait le calendrier :

    prune system    not installed (PRUNE_SYSTEM_CALENDAR is empty)

alors que la raison est la famille elle-même. Désormais :

    backup system   not installed (BACKUP_SYSTEM=false)
    prune system    not installed (BACKUP_SYSTEM=false)

et une paire précédemment installée est retirée. Le calendrier d'élagage devient
sans effet pour une famille désactivée, quel qu'il soit.

Conséquence à connaître : si une famille a été sauvegardée puis désactivée dans
le même dépôt, ses anciens snapshots ne sont plus élagués automatiquement —
`delete backups` les retire à la main, ou une configuration dédiée avec
`BACKUP_<famille>=true` garde la politique.


### `archive --skip-existing` : une archive déjà écrite n'arrête plus l'unité

L'unité planifiée lance `archive --quiet` puis `push --quiet`. Si l'archive du
snapshot existait déjà — run manuel la veille, reprise après un échec —,
`archive` s'arrêtait sur « archive already present (use --force) » : l'unité
échouait, et la seconde `ExecStart` n'étant pas atteinte, **rien n'était
envoyé**.

`--skip-existing` garde l'archive en place (information en deux colonnes, aucune
réécriture) et rend 0, donc l'envoi a lieu. C'est ce que porte désormais l'unité
`backupsystem-archive` ; en interactif, le refus reste le comportement par
défaut, et `--force` réécrit comme avant.


### `schedule` dans le même cadre que les autres commandes

`install`, `remove` et `status` ouvrent et ferment sur les titres horodatés, et
leurs faits passent en deux colonnes :

    INFO    unit written          /etc/systemd/system/backupsystem-backup-system.service
    INFO    timer enabled         backupsystem-backup-system.timer
    INFO    schedule installed    4 timers · /etc/systemd/system

L'ancienne ligne d'étape `>>> installing the systemd schedule` devient un
`INFO`: plus rien dans la sortie ne porte l'étiquette `>>>`, et `ui_step` a
disparu avec elle.

Aucun timer installé (`0 timers` — tout est vide ou désactivé dans cette
configuration) : les deux lignes de conseil `Check:` et `Next runs:`
disparaissent, il n'y a ni état ni prochaine exécution à regarder.

La sortie de `systemctl` n'apparaît plus au milieu du bloc (« Created symlink
… » quatre fois) : elle est capturée, rendue par `--verbose`, et montrée
intégralement en cas d'échec — c'est alors le seul texte qui compte. Et
`schedule remove` n'essaie plus de désarmer un timer qui n'a jamais été
installé : au lieu du « Failed to disable unit: … does not exist » de systemctl,
une ligne le dit (`timer not installed`), et le bilan compte ce qui a été retiré
(`4 timers · 8 unit files · …`) au lieu de ce qu'on a essayé de retirer. `show`
reste sans titre : sa sortie **est** le texte des unités, comme `config show`.

### `schedule` ne lit plus les défauts à la place d'une configuration illisible

Le fichier de configuration est en 600 root. `schedule show` lancé sans `sudo`
sur une configuration existante mais illisible ne la lisait pas : il retombait
sur les calendriers **par défaut** (Sun 03:00, 02:00, Mon 04:00, 04:30…) et les
présentait comme le plan de cette configuration — y compris
« archive: not installed (ARCHIVE_CALENDAR is empty) » pour une clé qui valait
`*-*-1,15 04:30`. Les défauts ne valent plus que pour une configuration
**absente** (installer avant `init`, cas légitime) ; un fichier présent mais
illisible est refusé, code 3, avec son chemin :

    ERROR   configuration file unreadable: /etc/backupsystemNG/local.conf

### Deux configurations ne se volent plus leurs unités systemd

`schedule install` écrivait `backupsystem-backup-system.service` quel que soit le
fichier de configuration. Installer le planning d'une seconde configuration
réécrivait donc celui de la première — le service pointe le fichier reçu à
l'installation — et les snapshots d'une destination cessaient d'être pris
pendant que l'autre passait deux fois.

Le nom du fichier donne désormais le suffixe : `local.conf` →
`backupsystem-backup-system-local.service`, `backupsystem-archive-local.timer`.
La configuration par défaut (`backupsystemNG.conf`) garde les noms nus, donc une
installation existante n'est pas réécrite. `schedule show`, `status` et `remove`
appliquent la même règle — retirer le planning de `local.conf` ne touche pas
celui de la conf par défaut — et l'installation affiche le suffixe retenu.

### `schedule install` n'applique que les calendriers renseignés

Un calendrier vide n'est plus une configuration refusée : c'est « pas de timer
pour ce travail ». `config set SCHEDULE_DATA_CALENDAR ""` est accepté, et
`schedule install` n'écrit que les unités dont le calendrier est posé — en
retirant celles qui ne le sont plus. Une configuration qui ne déclare que
l'archive n'installe donc que la paire archive :

    sudo backupsystem config set SCHEDULE_SYSTEM_CALENDAR ""
    sudo backupsystem config set SCHEDULE_DATA_CALENDAR ""
    sudo backupsystem config set PRUNE_SYSTEM_CALENDAR ""
    sudo backupsystem config set PRUNE_DATA_CALENDAR ""
    sudo backupsystem config set ARCHIVE_CALENDAR "*-*-1,15 04:30"
    sudo backupsystem schedule install

`schedule show` dit, pour chaque unité absente, pourquoi elle l'est
(`not installed (SCHEDULE_DATA_CALENDAR is empty)`), et `config check` reste
`valid`. Les expressions non vides sont toujours vérifiées par `systemd-analyze`
avant d'être écrites. `BACKUP_SYSTEM=false` garde le pas sur le calendrier, et
`--daily` / `--calendar` / `--prune-calendar` / `--archive-calendar` restent des
drapeaux explicites qui, eux, s'appliquent même si la conf est vide.

Cas 08 : le refus « calendrier vide » devient le retrait de l'unité, l'autre
famille restant intacte.

### `schedule` : un couple « archive + push », deux fois par mois

Une cinquième paire d'unités, `backupsystem-archive.{service,timer}`, archive le
dernier snapshot des **deux** arbres puis envoie les deux archives (avec leurs
empreintes) sur le remote rclone :

    sudo backupsystem schedule install --archive-calendar "*-*-1,15 04:30"

`ARCHIVE_CALENDAR` porte le calendrier dans la configuration ; vide, la paire
n'est pas installée — elle suppose `ARCHIVE_DIR`, `RCLONE_REMOTE` et `rclone`,
qu'une machine peut n'avoir ni l'un ni l'autre. `schedule install` refuse de
l'écrire si l'un des trois manque, ou si le remote est inconnu : un échec à
l'installation, pas à 4 h 30 du matin. `--no-archive` retire une paire déjà
installée, comme `--no-prune` pour l'élagage.

Le service porte deux `ExecStart` (`archive --quiet`, puis `push --quiet`) : en
`Type=oneshot`, systemd s'arrête au premier échec, donc `push` ne part jamais
sur une archive qui n'a pas été écrite (mesuré, pas supposé). Et il inscrit la
configuration rclone de l'utilisateur qui a lancé `sudo` quand celle de root ne
connaît pas le remote :

    Environment=RCLONE_CONFIG=/home/<user>/.config/rclone/rclone.conf

puisque l'unité, elle, tourne sans `SUDO_USER`. `archive` et `push` écrivent
enfin chacun une ligne de conclusion : un run minuté laisse donc une trace par
arbre dans `journalctl`.

### En ssh, `archive` ne prend plus le chemin du serveur pour un dossier local

Sans `ARCHIVE_DIR` ni `--output`, `archive` retombait sur `DESTINATION` — qui, en
transport ssh, nomme un chemin **du serveur**. Le refus annonçait donc
« output directory missing: /data/backup/ordi », un chemin distant présenté comme
local, et `push` cherchait ses archives au même endroit.

Les deux commandes refusent maintenant, avec les deux clés à poser :

    no archive directory: set ARCHIVE_DIR in the configuration or pass --output DIR
    — the archive is a local file, and in the ssh transport DESTINATION names a
    path on the server.

L'archive n'est jamais écrite sur le serveur : `tar` et `zstd` tournent ici, et
c'est ce fichier local que `push` envoie ensuite par rclone. `push --archive
FILE` reste utilisable sans dossier de sortie — il n'a rien à y chercher. Le
repli sur la destination reste en place en transport `local`, où elle est un
vrai chemin de cette machine.

### `push` envoie les deux arbres, et trouve le remote de l'appelant

Deux refus pour une seule commande. Sans `--part`, `push` s'arrêtait sur
« snapshot latest exists in both trees » : une commande de LECTURE demandait
l'arbitrage que `archive`, `verify` et « delete backups » savent rendre seuls.
Il envoie désormais une archive par arbre (l'arbre qui n'a pas d'archive est
nommé, sans que l'envoi de l'autre soit refusé), et `--part` reste le filtre.

    INFO    uploading archive (system)    laptop-system-<id>.tar.zst → cloud:
    INFO    uploaded archive (system)     4.6 GiB · 38s
    INFO    uploading archive (data)      laptop-data-<id>.tar.zst → cloud:
    INFO    uploaded archive (data)       27.3 GiB · 3m12s

Et sous `sudo`, rclone lisait `/root/.config/rclone/rclone.conf` : le remote de
l'utilisateur qui a lancé la commande était invisible, d'où « unknown rclone
remote: cloud: (configured: ) » pour un remote qui existe. Le fichier de cet
utilisateur (`getent passwd "$SUDO_USER"`) n'est adopté que si le fichier par
défaut ne connaît pas le remote demandé, et jamais quand `RCLONE_CONFIG` est
déjà posé : une variable explicite gagne.

Le journal du run suit les archives, comme celui de `archive`
(`<hôte>-push-<horodatage>.log`), et la sortie `-v` de rclone y va au lieu de
percer la ligne d'attente.

L'empreinte `…tar.zst.sha256` voyage avec son archive ; si son envoi échoue, un
`[WARN] checksum not uploaded` le dit — le `|| true` l'avalait, et la copie
distante cessait d'être vérifiable sans que rien ne le signale.

### `archive` ne rapatrie plus le snapshot dans `/tmp`

En transport ssh, `archive` copiait le snapshot dans un `mktemp -d` avant de le
passer à `tar`. Sur une machine dont `/tmp` est un tmpfs, cette copie tient dans
la mémoire : un arbre système de plusieurs gigaoctets saturait la RAM, et le run
mourait au milieu du transfert.

    rsync: [receiver] write failed on "/tmp/tmp.tFqVJ6sAhB/.../usr/lib/libnss_files.so.2":
    No space left on device (28)

Le transit vit désormais **dans le dossier de sortie**, à côté de l'archive
(`.backupsystem-stage-<arbre>-<id>`) : il est effacé en fin de course, et aussi
sur un `die` ou un Ctrl-C. Avant le premier octet copié, l'espace libre y est
comparé à la taille du snapshot (plus 10 % pour l'arrondi aux blocs) ; un refus
nomme les deux nombres :

    not enough space in /mnt/archives to stage the system snapshot: 16.4 GiB needed, 4.9 GiB free.

Quand l'espace suffit au transit mais pas aux deux copies à la fois (le transit
disparaît après le `tar`, donc seulement au pic), une ligne `[WARN] tight space
for the archive` le dit sans refuser. Et une simulation ne rapatrie plus rien du
tout : elle transférait le snapshot pour rien.

Le bloc est en deux colonnes, avec un chrono sur les trois étapes muettes —
rapatriement, `tar`, empreinte :

    INFO    creating archive (system)              /mnt/archives/<hôte>-system-<id>.tar.zst
    INFO    snapshot fetched (system)              14.6 GiB · 03m12s
    INFO    archive created (system)               4.9 GiB · 05m41s

Le journal du run suit les archives : il vivait dans `/tmp/backupsystem`, un
tmpfs vidé au redémarrage, donc la seule trace d'un run de 27 Gio disparaissait
au moment précis où on la cherche. Il s'écrit maintenant à côté de l'archive
(`<hôte>-archive-<horodatage>.log`) ; une simulation garde le sien dans le
répertoire de run volatil et n'écrit rien dans le dossier de sortie.

L'empreinte porte le NOM de l'archive, pas son chemin absolu : `sha256sum -c`
marche depuis le dossier qui contient les deux fichiers, y compris après une
copie ailleurs. Même règle que `checksums.sha256` du dépôt, relatif lui aussi.

### Un run minuté laisse une ligne dans journalctl

`backup --quiet` et `prune --quiet` étaient silencieux **à l'écran comme au
journal** : sous `journalctl -u …`, un run réussi et un run qui n'a rien fait se
ressemblaient, et seul le code de sortie distinguait une panne. Chaque run
silencieux finit donc par une ligne — la seule que `--quiet` ne coupe pas ; un
run interactif, lui, affiche déjà le bloc de synthèse et ne la répète pas :

    backupsystemNG: backup 2026-11-26T18-08-37+0100 success: 676 478 files · 52.1 GiB · 03m04s
    backupsystemNG: prune (system): 2 snapshot deleted · 18.2 GiB recorded · 00m41s

L'échec et la simulation en ont une aussi (`FAILED (code 4)`, `dry run, nothing
written`), et `prune` conclut même quand la rétention ne supprime rien.

### En transport ssh, `SSH_PATH` est la seule racine

Deux modèles coexistaient : `DESTINATION` = montage local et `SSH_PATH` = chemin
serveur, avec un `SSH_PATH` vide qui signifiait « les deux chemins sont
identiques ». Ce mode supposait un montage local que le transport ssh n'a plus.

Désormais, en ssh, `SSH_PATH` est la seule racine et `DESTINATION` est ignoré
(ni lu, ni validé) ; un `SSH_PATH` vide est refusé :

    SSH_PATH is empty: with the ssh transport it names the destination
    (DESTINATION is ignored)

Ce qui reste vérifié au préflight : le serveur atteint cette racine et
`SSH_RSYNC_PATH` y fonctionne. L'ancien contrôle comparait l'inode des deux vues
puis écrivait un jeton d'un côté pour le relire de l'autre — il n'y a plus deux
vues, donc plus rien à comparer.

`SSH_OPTS="-i /chemin/clé"` suffit : `IdentitiesOnly`, `StrictHostKeyChecking` et
`UserKnownHostsFile` (déduit du dossier de la clé) sont ajoutés par le code,
sans jamais écraser une option écrite à la main.

### `mountpoint` : un volume au-dessus suffit

`DESTINATION="/media/NAS/backup"` était refusé quand le volume est
`/media/NAS` : la règle exigeait que la destination **soit** le point de
montage, et un dépôt dans un sous-dossier du volume n'avait d'autre issue que
`DEST_TRANSPORT=local` — c'est-à-dire renoncer à la garantie.

Ce qui est exigé maintenant : un volume monté à la destination ou au-dessus, et
un système de fichiers **autre** que celui du système (c'est l'UUID qui tranche,
un sous-volume btrfs étant un point de montage sur le même disque). `doctor`
applique la même règle et nomme le volume trouvé.

### `delete store` : le dépôt, sans la configuration

    backupsystem delete store -c /etc/backupsystemNG/nfs.conf

efface l'arbre de cet hôte et `.backupsystem/` (identité, verrou, journaux), après
recopie du nom du dépôt. Le fichier de configuration reste ; `delete all` reste
le geste qui emporte les deux. Et `delete all` — ou `delete config` — n'efface
plus que **son** fichier : `exclude-system.txt`, `exclude-data.txt` et
`mail.conf` sont partagés par toutes les configurations du répertoire.

### Journal, arbres et droits

- les journaux d'un run restent dans l'arbre de leur partie ; `delete logs` ne
  demande plus confirmation pour un dossier vide, et le relevé d'exclusions est
  écrit **par arbre** (`system` n'annonce plus les entrées de `data`) ;
- `snapshots/{system,data}` sont en `2750 root:<groupe des journaux>` : en 0700,
  aucun membre du groupe ne pouvait atteindre `<id>/logs/backup.log`. Le contenu
  d'un snapshot reste fermé, et la passe rsync corrige les dossiers existants ;
- `identity.json` est écrit en 640 (groupe des journaux) : un `chmod 600` local
  le dégradait, et ne s'exécutait pas en ssh — d'où deux modes pour le même
  fichier selon le transport.

### `delete` ne se trompe plus de cible

`delete backups latest --part data` effaçait le dépôt **entier** : la référence
positionnelle était ignorée, et « sans `--snapshot` » signifie « tout le
dépôt ». Trois garde-fous, maintenant :

- `delete backups REF` lit la référence écrite à la suite de la commande ;
- un argument en trop est une erreur d'usage ;
- la suppression de **tous** les snapshots se demande par son nom —
  `delete backups all`, ou `delete all` qui emporte aussi les journaux et la
  configuration — et exige que le nom du dépôt soit recopié. `--yes` ne
  franchit pas cette barrière : c'est le seul geste du programme qui ne se
  rattrape pas.

### Les assistants du serveur étiquettent leurs erreurs

`lock already held: …`, `suspicious path: …`, `no file could be hashed …`
arrivaient nus au milieu d'une console où chaque autre ligne porte son étiquette :
rien ne disait si c'était une erreur du run, un avertissement, ou une remarque.
Les trois assistants (`bsng-lock`, `bsng-rmtree`, `bsng-verify`) préfixent
désormais leurs messages d'échec par `[ERROR]`, et perdent leur préfixe de
programme — l'étiquette dit la gravité, le texte dit ce qui s'est passé.

Les messages qui portent une valeur séparent libellé et valeur par une
TABULATION : le poste les rend dans la même grille à deux colonnes que ses
propres lignes, au lieu de recopier une phrase brute au milieu de colonnes
alignées. Une ligne sans tabulation (texte de sudo, message libre) passe
telle quelle.

### Complétion zsh : les options d'un verbe se complètent APRÈS le verbe

`backupsystem backup --go<TAB>` ne proposait rien, alors que
`backupsystem --go<TAB>` complétait : le fichier lisait le verbe dans `words[2]`
**après** `_arguments`, qui retire de `words` le mot qu'il a consommé. Le
sous-parseur recevait donc `--go` comme nom de verbe, ne trouvait aucun bloc, et
zsh retombait sur les fichiers. Aucun verbe n'était concerné — `verify --he` et
`restore --lay` non plus. Le verbe est désormais lu avant l'appel, et le cas 80
vérifie la complétion en tapant vraiment les touches.

### `backup --go-snapshot`

La sauvegarde peut s'ouvrir sur elle-même : le shell démarre dans le snapshot
qui vient d'être écrit, après le titre de fin et seulement si le run a réussi.
En transport ssh la session est ouverte sur le serveur (même clé, mêmes options
que le run), en local c'est un `cd`. Sans terminal — un minuteur — la ligne dit
que rien ne s'ouvre, sans changer le code de sortie.

La commande distante part en UN argument : ssh recolle les siens avec des
espaces, et un `&&` livré nu était interprété par le shell du serveur hors de
l'élévation. La forme retenue garde en plus le répertoire courant, ce que la
variante « login » ne fait pas.

La session prend le **terminal de contrôle** (`/dev/tty`), pas nos descripteurs :
sans lui, l'élévation n'a pas de quoi demander son mot de passe et la console
reste sur la bannière du serveur, sans main. Le verrou, lui, est relâché avant
l'ouverture : une exploration peut durer, le minuteur suivant ne doit pas la
trouver tenue.

### Deux erreurs bash sur un run réel

Un run de sauvegarde des deux familles écrivait sur la sortie d'erreur, sans
échouer pour autant :

    cmd_backup.sh: ligne 205: 082 : valeur trop grande pour la base
    cmd_backup.sh: ligne 2840: system : variable sans liaison
    [WARN]  logs not copied to the repository

Le compte de fichiers écrits se lisait au premier séparateur de milliers
(« 1.082 » en français, « 1 082 » avec une espace) : le motif ne retenait que
chiffres et virgules et rendait « 082 », que bash relisait ensuite en octal. Le
compte ne garde plus que les chiffres, et le zéro de tête est retiré à la
source : tous les appelants manipulent un entier décimal.

La seconde venait d'une table `local -A` (les snapshots de référence) lue
depuis une AUTRE fonction : un tableau absent redevient indexé, et le crochet
devient une expression arithmétique où la famille — `system` — est un nom de
variable. La ligne était morte (le classement des écritures lit les indicateurs
de rsync) ; elle est supprimée et la table est globale, comme `DEL_FILE`.

Le journal d'un run écrit désormais `[INFO]` partout où il disait `[OK]` : à
l'écran la couleur suffit à distinguer une réussite, mais un journal qui mélange
deux vocabulaires oblige à les connaître tous les deux pour le relire.

Le cas 78 tient les deux : lecture du compte dans trois notations, et stderr
vide sur une sauvegarde des deux familles.

### Les scripts du serveur parlent anglais

`prepare-nas.sh` et les trois assistants (`bsng-verify`, `bsng-rmtree`,
`bsng-lock`) affichaient leurs messages en français au milieu d'une console
anglaise — « à jour, inchangé », « mis à jour », « chemin hors de la racine
autorisée », « verrou déjà tenu ». Leurs erreurs remontent pourtant sur la même
console que le reste des runs. Tous les messages visibles passent en anglais ;
les commentaires restent en français, comme dans `lib/`.

Les cas 47 et 49 suivent (deux assertions portaient sur le texte français).

### `server-setup` ne cache plus la demande de mot de passe

L'installation des assistants passe par `ssh -t` : sudo demande son mot de passe
sur le terminal distant. La sortie traversait un filtre qui jetait les lignes de
bannière du serveur (`/^#/d`) — et ce filtre gardait l'invite
« [sudo] password for alice: » dans son tampon, parce qu'elle n'a **pas de
retour à la ligne** : rien ne s'affichait, et la commande restait figée à
attendre une saisie que personne ne voyait. Reproduit hors de l'outil : un
producteur qui écrit une invite sans fin de ligne puis attend, passé dans
`sed -u`, ne rend rien tant qu'il est vivant.

Le filtre est retiré : la bannière du serveur s'affiche, et l'invite avec elle.
Une ligne prévient avant la session (« the server may print its banner, then
asks for the sudo password: type it here »).

### `server-setup` compare le CONTENU des assistants, pas leur présence

Les assistants du serveur (`bsng-verify`, `bsng-rmtree`, `bsng-lock`) évoluent
avec l'outil, et `server-setup` ne regardait que la règle sudo : un assistant
installé des mois plus tôt répondait comme le neuf, et la commande annonçait
« nothing to do » — version dépassée comprise. Constaté en vrai : l'assistant
d'empreintes ne savait pas rendre le volume couvert, et rien ne le signalait.

La règle ne dit rien du fichier : `server-setup` compare maintenant les
empreintes SHA-256 de la copie locale et de la copie installée (rapatriée par
`sudo rsync`, seul privilège autorisé — les assistants sont en `0700 root`, et
un `sha256sum` sous l'identité ssh répond « permission non accordée », ce qui
laisserait croire que tout va bien). Il annonce
`outdated on <hôte>: verify rmtree lock (the installed copy differs from …)`
avant de réinstaller. `--force` garde son rôle : réinstaller sans discuter.
Quand le serveur ne sait pas répondre (pas de `sha256sum`, vieux ssh), on ne
bloque pas : la présence suffit, comme avant.

### `verify` : un seul rapatriement, et le volume couvert calculé sur le serveur

Même maladie que `list`, mesurée : `verify` ouvrait **17 sessions ssh pour un
seul snapshot** — le manifeste était relu quatre fois (une par clé : statut,
parties, fichiers, taille), les empreintes deux fois, et le volume couvert
demandait un listing complet de l'arbre (600 000 entrées) pour n'en mesurer que
deux mille.

- un **rapatriement unique** (identité + un manifeste par snapshot) alimente un
  cache de manifestes ; plus aucune clé n'ouvre sa propre session. Le cache est
  en FICHIERS, pas en variables : une affectation faite dans une substitution de
  commande (`text=$(…)`) ne revient jamais au parent, et le cache texte existant
  ne servait donc à rien pour les lectures de `verify` ;
- le volume couvert est **rendu par l'assistant du serveur** (`COVERED=`), qui
  lit déjà les fichiers pour les hacher : deux sessions de moins par snapshot.
  Un assistant plus ancien n'a pas cette ligne, et `verify` retombe alors sur le
  calcul local, borné aux chemins empreints (`rsync --list-only --files-from`)
  au lieu de l'arbre entier ;
- un fichier d'empreintes **vide** n'est plus confondu avec un fichier
  d'empreintes : il vaut « aucune empreinte », et `verify` refuse avec les deux
  remèdes au lieu d'échouer sur `sha256sum -c`.

La résolution de `latest` ne coûte plus rien : en transport ssh,
`repo_get_latest` rend toujours 1 (pas de lien lisible), et le repli relisait
**un manifeste par snapshot** — sept sessions, cinq secondes, avant le moindre
contrôle. Le lien de la copie rapatriée (ou le plus récent `STARTED_UTC`) est
mis en cache par arbre, et `snap_latest` le consulte d'abord. Mesuré : 17 → 8
sessions pour un snapshot, 40 → 24 pour un parcours de quatre.

Le mode `--health` ne rapatrie plus l'arbre avant d'en lire un échantillon : le
tirage se fait **dans l'assistant du serveur** (action `sample`, qui tourne en
root) et seuls les noms retenus traversent le réseau. Lister 600 000 entrées
pour en garder cent transférait des mégaoctets et laissait la commande muette
plusieurs secondes après l'en-tête d'arbre — les cinq à huit secondes
constatées. Conséquence : l'échantillon ne contient plus de liens symboliques du
tout, et la mention « symlink(s) not read » disparaît.

Deux fautes corrigées dans la foulée, constatées en vrai : un `find` lancé sous
l'identité ssh ne lit pas les arbres en `2700 root` (« permission non
accordée »), d'où `cannot read the repository` et des `unreadable:` vides ; et
la liste était tirée **même en contrôle d'intégrité**, qui n'en a aucun besoin.
L'assistant tire l'échantillon dans `checksums.sha256` quand ce fichier existe :
cent `stat` au lieu d'un parcours des six cent mille entrées de l'arbre sur un
disque USB (trente secondes d'attente constatées, pour cent fichiers lus). Il ne
parcourt l'arbre que pour un snapshot sans empreintes. Sa sortie est
« <taille><TAB><chemin> » ligne par ligne — jamais de NUL : le client la lit par
substitution de commande, qui supprime les NUL, et toutes les lignes se collaient
en une seule (rsync cherchait alors un fichier nommé « manifest.env418 titre… »).

Deux constats de terrain valent d'être notés : `rsync 3.5.1-g04355d27` refuse
`--list-only` accompagné de `--files-from` (erreur d'usage), ce qui interdit de
demander au serveur la seule liste des fichiers retenus — d'où le tirage confié
à l'assistant ; et un assistant plus ancien ne connaît pas l'action `sample`, il
répond son mode d'emploi, et ces lignes partaient telles quelles dans `--files-from` — rsync
cherchait alors un fichier nommé « manifest.env418 titre… ». La liste est
désormais VÉRIFIÉE (`<taille><TAB><chemin>`) avant d'être utilisée ; si elle ne
l'est pas, `verify` retombe sur le listing complet, lent mais correct.

`list`, `verify`, `doctor`, `prune` et `delete` s'encadrent désormais d'un titre de début et de fin,
comme `backup` et `restore` : la version, l'horodatage de départ, puis celui
d'arrivée après une ligne vide. Ces commandes n'annonçaient aucun cadre, et un
run enchaîné dans un terminal ne se distinguait plus du précédent. `--json` et
`--quiet` restent inchangés : `log_title` les filtre déjà.

Les journaux rsync des snapshots sont écrits **compressés** (`logs/rsync.log.gz`)
et compressés sur le poste avant l'envoi : mesuré sur un run réel de 600 000
fichiers, 4,1 Mio deviennent 190 Kio, et le réseau ne porte plus que le dixième.
`gzip -n` laisse le tampon reproductible — sans lui, l'horodatage et le nom
donnent deux archives différentes pour un contenu identique. Le chemin annoncé
dans le récapitulatif suit (`.gz`), et la lecture se fait par `zcat`/`zgrep`.

Les comptes affichés portent leur séparateur de milliers partout : `plural()`
formate le nombre (« 675 748 files written », « 2 529 entries excluded ») et la
ligne `check` de `verify` suit (« SHA-256 checksums: 2 529 »). Le formateur vit
désormais dans `util.sh`, la couche basse, puisque `plural` en dépend.

La colonne STATUS de `list` se dimensionne sur le contenu : un statut
`success_warnings (linkdest)` faisait 28 caractères et débordait les 22 prévus,
décalant SIZE, PARTS et MARKER. Le plancher reste 22, pour que l'en-tête garde sa
place sur un dépôt sans avertissement.

Une entrée de `DATA_PATHS` absente du snapshot de référence n'ajoute plus
`--link-dest` : rsync n'avait rien à lier, signalait « link-dest arg does not
exist », recopiait l'arbre et le run finissait en `success_warnings` pour un cas
parfaitement normal — la première sauvegarde d'une nouvelle entrée. La ligne dit
maintenant `no reference for <entrée> in <snapshot>: first backup of this entry`.

Les sauvegardes système capturent désormais le RÉPERTOIRE `/home` (vide, avec
ses droits et son propriétaire) au lieu de l'exclure entièrement : le motif est
`/home/*`, pas `/home`. Un système restauré sans `/home` n'est pas conforme au
FHS, et la première commande qui en a besoin — `useradd -m`, `systemd-tmpfiles`,
un service qui écrit son état — échoue pour une raison étrangère à la
restauration. Le contenu de `/home` reste dans la famille data.

Sortir de `chroot` ne produit plus « unexpected failure (code 2) » : le code
était celui de la session qu'on venait de quitter (un `exit 2` tapé dedans), et
un `return` non nul au niveau du dispatch déclenchait le piège ERR. La session
est désormais close par un avertissement quand son code n'est pas zéro, et seuls
125, 126 et 127 — les codes de `chroot(1)` lui-même — sont traités comme une
panne de l'outil.

Les confirmations destructrices affichent `[yes/NO]` : le défaut était déjà
« non » sur une simple Entrée, mais le libellé `[yes/no]` laissait croire
l'inverse — sur une suppression de dépôt, la question mérite d'être lue.

Le volume « data written » du bilan ne se lit plus au premier séparateur de
milliers : rsync sépare selon la LOCALE (virgule en anglais, point en français),
et le motif d'extraction ne retenait que les virgules — `6.000.000` se lisait
« 6 », d'où un bilan à 6 B pour six mégaoctets transférés.

`delete backups --snapshot REF` sans `--part` supprime désormais le snapshot des
**deux** arbres au lieu de refuser : un identifiant appartient à un RUN, et le
même run écrit `system` et `data` sous cet identifiant — réclamer `--part`
obligeait à deux commandes pour défaire un seul run. Une seule confirmation
nomme les deux chemins, le `--dry-run` affiche les deux suppressions, et `latest`
désigne le dernier snapshot de chaque arbre (le même identifiant sur un dépôt
normal). `--part` restreint toujours à un arbre.

La simulation de `delete` dit ce qui sera VRAIMENT lancé : sur un dépôt ssh, le
chemin distant n'existe pas sur le poste et ce n'est pas un `rm` local qui
efface, mais l'assistant du serveur en root. Elle affiche donc
« on backup@hôte: sudo /usr/local/sbin/bsng-rmtree /srv/backups/… » au lieu
d'un « rm -rf » sur un chemin absent ; en transport local, rien ne change.

Le bilan de `prune` distingue deux chiffres : la **somme des tailles
enregistrées** des snapshots supprimés et l'**écart d'espace libre** du disque de
destination. Les liens durs de `--link-dest` font que les blocs partagés avec un
snapshot conservé ne disparaissent pas avec celui qu'on supprime : « 145 GiB
reclaimed » sur une somme d'apparences annonçait un gain que le disque n'a jamais
vu. Quand l'espace libre n'est pas lisible, seul le chiffre enregistré reste.

Une ligne vide sépare désormais les deux arbres (politique, liste, suppressions,
bilan de chacun), comme `verify` sépare ses familles.

La suppression d'un snapshot par `prune` n'affiche plus de colonne de débit :
`rm` n'écrit rien, et « 0 B written · 0 B/s » à côté d'un chrono qui tourne se
lit comme une progression bloquée à zéro. Le chrono seul dit que ça avance.

`doctor` gagne un chrono pendant le relevé : ses lignes ne partent qu'à la fin
(largeur alignée) et le relevé ouvre plusieurs sessions ssh, d'où plusieurs
secondes muettes puis tout d'un coup. Le travail reste au premier plan — il
remplit des variables du shell courant — seul un dessinateur d'arrière-plan
compte les secondes ; il s'arrête de lui-même si le parent disparaît, pour qu'un
`die` ne laisse pas un compteur tourner sur le terminal.

Une ligne blanche parasite est supprimée au passage : la bannière de `pam_motd`
(des lignes `#`) était filtrée, mais la ligne VIDE qui la suit était rejouée
telle quelle après la ligne d'avancement — elle apparaissait entre
`family: system` et le bloc, en mode `--health` seulement (là où le
rapatriement de l'échantillon passe par la ligne d'avancement, donc par ce
filtrage).

En affichage, l'attente est ANNONCÉE : le contrôle des empreintes côté serveur
(hachage de centaines de mégaoctets sur le disque du NAS) et le rapatriement de
l'échantillon en mode `--health` passent sous une ligne d'avancement
(`checksums (system)`, `readability sample (system)`). Sans elle, la commande
restait muette plusieurs secondes entre l'en-tête d'arbre et son bloc.

Une ligne vide sépare les blocs d'arbres (`family: system` puis
`family: data`) et précède le bilan — le passage d'un arbre à l'autre ne se
devine plus à un simple en-tête.

Mesuré au banc, avec 1 s de latence par session : 17 → 11 sessions pour un
snapshot, 40 → 28 pour un parcours `all` de quatre snapshots (et 2 de moins par
snapshot dès que l'assistant est réinstallé).

Au passage, une faute que le banc a attrapée avant toi : le cache de manifestes
prérempli depuis les chemins du DÉPÔT (transport local) était nettoyé en fin de
run — il supprimait les manifestes du dépôt. Le cache ne préremplit plus que
depuis la copie rapatriée, et seuls les fichiers qu'il a créés sont effacés.

### `list` : une seule session, et la taille vient du manifeste

Sur un dépôt distant, afficher un seul snapshot demandait plusieurs secondes :
la taille de chaque ligne était **remesurée** par un `rsync --list-only --stats`
sur tout l'arbre (2,7 s mesurées sur 209 000 fichiers, donc bien davantage sur un
arbre système), et les autres colonnes coûtaient trois sessions ssh de plus par
ligne — une par champ lu au manifeste, plus une par snapshot pour le classement
par date.

`list` rapatrie maintenant **une fois** ce qu'il affiche : un `rsync` aux filtres
bornés en profondeur rapporte l'identité du dépôt, le lien `latest` de chaque
arbre et un `manifest.env` par snapshot, dans un répertoire volatil. Tout le
reste se lit sur disque, et l'identité se vérifie sur cette copie — sans session
supplémentaire. Les filtres sont bornés (`/*/`, `/*/snapshots/*/*/manifest.env`) :
un `--include='*/'` descendrait dans les 600 000 répertoires des snapshots, une
minute par appel.

La colonne `SIZE` affiche `SIZE_BYTES`, la taille mesurée par la sauvegarde et
déjà écrite au manifeste : plus aucune exploration d'arbre pour afficher une
liste, et le chiffre est celui du bilan du run. Il exclut le bordereau du
snapshot (`manifest.env`, `checksums.sha256`, `meta/`), ce qui est la définition
utile — et il s'accorde avec le total de `verify`. Un manifeste ancien sans la
clé affiche `-` au lieu d'une taille fausse.

Une seule étape d'attente, aussi : le rapatriement, la vérification d'identité
et la lecture des manifestes se font sous le même chrono (`reading the
repository`). Séparés, ils laissaient un silence de plusieurs secondes entre
deux lignes d'avancement. Et les quatre champs de montage qui identifient le
volume (`TARGET`, `UUID`, `SOURCE`, `FSTYPE`) arrivent d'une seule session au
lieu de quatre : ils viennent de la même table, et quatre `findmnt` séparés
coûtaient la moitié de l'attente sur un NAS. Un `list` distant ouvre donc deux
sessions : celle-là, et le `rsync` de rapatriement — plus aucune ligne du
tableau n'interroge le serveur.

### `--health` dit pourquoi il a lu moins que demandé

`verify --health --sample 300` répondait `files read: 254`. Le compte était
juste mais muet : deux choses réduisent l'échantillon, et aucune n'était dite.
Depuis que les liens symboliques ne sont plus lus comme des fichiers (ils
n'ont pas de contenu propre, et `cat` en suivait la cible), ils sont comptés
dans la sélection mais pas dans les lectures. Et le rapatriement ssh est borné à
8 Mio par fichier et 32 Mio au total : un échantillon de gros fichiers est coupé
avant le compte demandé.

Le rapport le dit désormais sur la même ligne :
`files read: 254 of 300 asked · 46 symlink(s) not read`, avec
`32 MiB budget reached` quand c'est le plafond qui a coupé. Aide et README
portent la même précision.

### La part couverte par les empreintes s'affichait « 0 B »

En mode échantillon, `verify` additionne les tailles des fichiers réellement
empreints pour annoncer la part contrôlée. La jointure croisait
`checksums.sha256` — chemins écrits `./x` — avec la liste du dépôt — chemins
`x` : aucune ligne ne correspondait, et la ligne annonçait
`0 B of 36.3 GiB (0.0 %)`, ce qui se lit comme un dépôt cassé. Les deux côtés
sont normalisés ; la ligne dit maintenant `covering 512.0 MiB of 36.3 GiB
(1.4 %)`. Une couverture réelle mais infime s'écrit `<0.1 %` plutôt que
`0.0 %`, et un zéro authentique annonce `covered volume not measurable` au lieu
d'un `0 B` sec.

### `verify --snapshot all` : le dépôt entier, d'un coup

`verify` ne répondait que sur un snapshot nommé (`latest`, un identifiant, un
préfixe). La question qu'on se pose après une alerte disque, ou avant de faire
confiance à une restauration, est l'inverse : « l'ensemble tient-il debout ? ».

`--snapshot all` parcourt donc tous les snapshots — les deux arbres, ou celui que
nomme `--part` —, du plus récent au plus ancien, et se ferme sur un bilan
chiffré : `verify all 12 snapshots · 11 verified, 1 failed · 3m12s`. Trois
décisions à l'appui :

- un snapshot sans empreintes est **nommé et sauté** au lieu d'arrêter le
  parcours (code 4 réservé au cas d'un snapshot unique) : sinon le premier
  snapshot antérieur à `--checksums` rendrait la commande inutilisable sur un
  dépôt qui a de l'histoire ;
- un snapshot réellement en échec **n'arrête pas** les suivants — le parcours va
  au bout, le bilan les sépare, et le code reste 10 ;
- `--json` rend **un seul document** (une entrée par snapshot, plus `count`,
  `verified`, `failed`, `skipped`, `errors`), au lieu d'une suite d'objets que
  rien ne peut relire.

Une seule étape d'attente, aussi : le rapatriement, la vérification d'identité
et la lecture des manifestes se font sous le MÊME chrono (`reading the
repository`). Séparés, ils laissaient un silence de plusieurs secondes entre
deux lignes d'avancement. Et les quatre champs de montage qui identifient le
volume (`TARGET`, `UUID`, `SOURCE`, `FSTYPE`) arrivent d'une seule session au
lieu de quatre : ils viennent de la même table, et quatre `findmnt` séparés
coûtaient la moitié de l'attente sur un NAS. Un `list` distant ouvre donc deux
sessions : celle-là, et le `rsync` de rapatriement.

Le code de sortie du parcours passe par `exit`, pas par `return` : un retour
non nul depuis une fonction déclenche le trap ERR du point d'entrée, qui
annonçait « unexpected failure (code 10) » et sortait en 1 — le code 10 était
masqué par son propre rapport.

### `verify --health` ne prenait pas les liens pour des fichiers illisibles

Sur un arbre système réel, `verify --health` annonçait dix fichiers illisibles
sur cent échantillonnés : `usr/lib/libmm-glib.so`,
`etc/ssl/certs/vTrus_ECC_Root_CA.pem`, des icônes, `git-fetch-pack`… Tous étaient
des **liens symboliques**. En transport ssh l'échantillon est rapatrié puis lu
avec `cat`, qui suit le lien : dès que la cible n'est pas dans l'échantillon
(ou vit hors du snapshot, comme un lien absolu), le lien sain passait pour
illisible. La branche locale ne les voyait pas (`find -type f`) — les deux
chemins échantillonnent maintenant la même chose : des fichiers à lire.
Vérifié sur cinq liens du système vivant, puis au banc (cas 48) : un lien
absolu, un lien sortant et un lien relatif dans l'arbre sauvegardé, zéro échec.

### L'intégrité ne dépend plus de la locale du serveur

`checksums.sha256` était contrôlé sans `LC_ALL=C`, dans l'assistant du serveur
comme dans la branche locale. Sous une locale française, `sha256sum` écrit
`motd : ÉCHEC` au lieu de `motd: FAILED` : le filtre ne retenait plus la ligne,
et le diagnostic se réduisait à un code de sortie — le fichier fautif n'était
plus nommé. Les deux chemins forcent maintenant `LC_ALL=C`, et la branche locale
capture aussi la sortie d'erreur de `sha256sum` (un `2>&1` posé **après** la
substitution de commande ne capturait rien : les lignes partaient à la console).
Le cas 49 éprouve l'assistant sous `fr_FR.UTF-8` quand la machine en a une.

### `list` dit ce qu'il attend

Sur un dépôt distant, `list` vérifie l'identité du dépôt puis lit un manifeste
par snapshot pour les classer : un aller-retour par identifiant (0,17 s mesuré
vers le NAS), donc plusieurs secondes sans la moindre ligne avant l'en-tête du
tableau. L'attente passe désormais sous une seule ligne d'avancement
(`reading the repository`), avec le seul chrono — rien ne
circule, une colonne de débit n'aurait rien à dire. La ligne n'existe que sur un
terminal : une sortie redirigée ou `--json` reste le tableau seul, sans un octet
d'échappement.

Ce que la lecture a trouvé s'affiche ensuite, avant le tableau : nombre de
snapshots, répartition par arbre et durée de la lecture —
`2 (system 1, data 1) · 3s`. Le total n'était nulle part : il fallait compter
les lignes du tableau pour savoir combien de snapshots le dépôt contenait.

Le tableau gagne une première colonne `NUM` (1 à N, dans l'ordre affiché) :
désigner une ligne ne demande plus de recopier un identifiant de 24 caractères.
La colonne des identifiants s'annonce `SNAPSHOT ID`, ce qu'elle contient.

### L'échantillon d'empreintes ne hachait rien du tout

En mode `random` (le défaut de la configuration), le bilan annonçait
`0 files (sample, computed on the server)` : l'échantillon sortait **vide**.
La cause est une ligne d'apparence inoffensive :

    ((size > cap)) && continue

Quand la condition est fausse — c'est-à-dire pour tout fichier sous le plafond,
donc toujours — l'expression rend 1, et sous `set -e` ce 1 terminait la boucle
de sélection au premier fichier. Aucun nom n'était retenu, aucun n'était haché,
et rien ne le signalait. Le `full` de `--checksums`, lui, ne passait pas par
cette boucle : d'où des comptes normaux à un endroit et zéro à l'autre.

Remplacé par `if ((…)); then …; fi`, dans le helper du serveur comme dans la
branche locale. Vérifié : 3 Mio de budget → 4 fichiers hachés, lecture complète →
21.

### Les suppressions se lisent comme root, avec l'outil autorisé

La comparaison d'arbres pour `changes.txt.gz` lançait `cd` sous l'identité ssh :
les arbres sont en 2700 root, donc `bash: ligne 1 : cd: … Permission non
accordée`, deux fois par arbre, en clair sur la console. La seule lecture root
autorisée par le sudoers du serveur est `sudo rsync` : la liste se fait
désormais avec `--list-only -r`, comme la mesure de taille. Mesuré sur ton
snapshot data : 339 085 noms en 4 s, sans un octet de données rapatrié.

### Le calcul des empreintes a enfin sa ligne d'avancement

Il paraissait muet pour deux raisons empilées, et chacune suffisait :

- `ui_spin_capture` était appelé dans une substitution de commande
  (`hout=$(ui_spin_capture …)`). La sortie du calcul était capturée — mais la
  ligne d'avancement s'affiche sur cette même sortie, donc elle partait dans la
  variable au lieu du terminal. La fonction écrit maintenant le résultat dans un
  fichier passé en argument, et n'est plus jamais appelée dans une substitution ;
- la branche locale redirigeait la ligne d'avancement elle-même
  (`ui_run_with_spinner … >"${tmp}"`), avec le même effet.

Sur un `--checksums` complet (600 000 fichiers, 53 Gio lus sur le disque du NAS),
l'écran restait donc figé après la dernière ligne de métadonnées pendant que le
serveur hachait. Le chrono est seul sur la ligne : l'étape n'écrit qu'une liste
de quelques centaines d'octets, « 48 B written · 0 B/s » n'apprenait rien.

### Chaque arbre dit ce qui a été touché

Un snapshot ne disait pas quels fichiers avaient changé : le bilan donnait un
nombre, le journal rsync ses statistiques, et rien ne nommait les fichiers.
`logs/changes.txt.gz` le fait maintenant, une ligne par fichier :

    + etc/neuf.conf        créé
    ~ etc/vieux.conf       modifié
    - usr/a                supprimé

Les répertoires sont exclus. `+` et `~` viennent du compteur rsync (qui porte
désormais `%i %n`, donc le nom) ; `-` ne peut PAS venir de rsync : chaque
snapshot est construit avec `--link-dest` dans un dossier neuf, donc rsync n'a
jamais rien à supprimer. La liste des suppressions vient de la comparaison entre
l'arbre précédent et le nouveau, faite sur le dépôt — aucun nom ne traverse le
réseau.

Coût mesuré sur 200 000 fichiers : 91 ms pour parcourir et trier les deux
arbres, 63 ms pour compresser (5,7 Mio → 531 Kio). Un run initial qui touche
tout produit quelques Mio par arbre ; les suivants, quelques Kio.

### Les métadonnées disent leur résultat, et prennent leur temps

Les deux parties n'annonçaient pas la même chose : `system metadata backup
backup@…:/tmp/backupsystem/meta` — un répertoire de staging, qui n'existe plus
après le run — puis `data metadata 1 tree recorded (TREES=1, COLLECTED=ok)`,
des compteurs internes. Et quand elles ont fini par se ressembler, les unités
différaient encore : « records » d'un côté, « tree » de l'autre. Elles disent
maintenant la même chose, dans le même ordre et avec les mêmes unités — les
arbres décrits — nommés, pas seulement comptés —, fichiers écrits, volume :

    [INFO] system metadata backup   1 tree (/) · 31 files · 126.7 KiB · 3s
    [INFO] data metadata backup     1 tree (/home/alice) · 2 files · 221 B · 0s

avec la mécanique des transferts : le chrono pendant la collecte, puis le bilan.
Pas de ligne `— running` séparée — elle doublait l'annonce faite par le chrono —
et le chrono est seul sur la ligne : la collecte n'a pas de débit qui veuille
dire quelque chose. Le chemin de reprise part au journal
(`system metadata stored at hôte:chemin`), et une collecte partielle devient un
`WARN` explicite au lieu d'un `COLLECTED=partial` noyé dans la ligne.

La taille des métadonnées était mesurée sur le chemin du dépôt alors que la
collecte écrit dans un dossier local : en ssh elle valait 0, et la ligne
`metadata` du récapitulatif disparaissait sans rien dire.

### `sha256sum` n'a pas de parallélisme, `xargs` en a

`sha256sum` (coreutils 9.12) est strictement mono-thread : aucune option
`--jobs`/`--threads`, un seul cœur, un fichier à la fois. Le helper enchaînait
`xargs -0 -r sha256sum`, donc un seul processus. Il lance maintenant
`xargs -0 -P 0 -n 200` (un processus par cœur, 200 fichiers par lot) et retrie
la sortie, l'ordre d'arrivée n'étant plus celui des noms. Mesuré : 1 Gio haché en
515 ms sur un cœur ici ; le gain est réel sur les arbres pleins de petits
fichiers, nul quand le disque commande.

### `--checksums` impose une lecture complète, et le dit

Le drapeau ne « demande » pas des empreintes : il force le mode le plus cher,
même quand `CHECKSUMS=random`. L'aide le dit, et le run l'annonce avant de
commencer :

    [INFO] checksums    full read — forced by --checksums (config says random)

### Interruption : le signal atteint enfin l'enfant

Un `Ctrl-C` pendant le calcul des empreintes ne rendait pas la main : l'enfant
de la ligne d'avancement est lancé en tâche de fond, et bash met `SIGINT` à
« ignoré » pour ces processus — le `ssh`, donc le calcul côté serveur,
continuait pendant que le script attendait. La ligne d'avancement relaie
maintenant le signal : elle tue l'enfant, rend son trap à l'appelant, puis se
renvoie le signal. Mesuré : sortie en 1,3 s, snapshot partiel supprimé, journaux
conservés.

Le nettoyage qui suit (journaux puis suppression de l'arbre) est annoncé, avec
de quoi forcer l'arrêt — bash ne reprend pas la main au milieu d'un `rsync`
bloqué.

### Le répertoire de run suit le groupe de journaux

`/tmp/backupsystem` était créé en `0700 root:root`, et le fichier de progression
en `0600` : même avec `LOG_GROUP=logbkp` renseigné, un membre du groupe ne
pouvait ni traverser le répertoire ni lire le fichier. La ligne affichée disait
`sudo tail -f …`, ce qui masquait le problème sans le régler.

Désormais, quand `LOG_GROUP` est déclaré :

- le répertoire de run est en `2710 root:logbkp` (traversable par le groupe,
  invisible aux autres, setgid pour que les fichiers créés héritent du groupe) ;
- les fichiers volatils — journal du run, journal rsync, progression, compteur
  d'entrées, relevé d'exclusions — sont en `0640 root:logbkp` ;
- la commande de suivi annoncée n'ajoute `sudo` que si l'utilisateur n'est pas
  membre du groupe.

Sans `LOG_GROUP`, rien ne change : `0700` / `0600`.

### Les journaux appartiennent à leur partie, une seule fois

Un run à deux arbres écrivait les mêmes quatre fichiers (`backup.log`,
`rsync.log`, `progress.txt`, `exclusions.txt`) dans `snapshots/system/<id>/logs/`
ET dans `snapshots/data/<id>/logs/`, et gardait en plus une copie complète dans
`<dépôt>/.backupsystem/logs/`. Pour un journal rsync de 14 Mio, cela faisait
trois exemplaires de la même information.

Désormais :

- plus aucune copie au niveau du dépôt (sauf run échoué : ses arbres sont
  supprimés, il faut bien une trace — c'est le seul cas où
  `.backupsystem/logs/` sert encore) ;
- chaque arbre ne reçoit que SA part : `rsync.log` et `backup.log` sont tranchés
  aux bornes de la partie (positions d'octets), `progress.txt` à ses bornes
  horaires (borne haute exclusive, sinon la première ligne de l'autre partie
  tombait dans les deux), `exclusions.txt` était déjà par partie.

Le récapitulatif annonce donc un `log (system)` et un `log (data)` au lieu d'un
chemin unique.

### La colonne des fichiers se tait tant qu'aucun n'est terminé

`0 files done · 0/s` pendant toute une sauvegarde de gros fichiers : le compteur
ne voit un fichier qu'une fois celui-ci TERMINÉ (le journal d'éléments de rsync
l'écrit à ce moment-là), et sur un transfert de plusieurs Gio en un seul fichier
il reste à zéro — un zéro qui se lit comme un gel alors que le débit est bon.

La colonne n'est donc plus écrite tant qu'aucun fichier n'est terminé : la ligne
montre le volume et le débit, qui eux avancent, et le compte apparaît avec le
premier fichier fini (`12 files done · 1/s`). Dans `logs/progress.txt`, la
colonne vide s'écrit `-`.

### Les volumes Docker sont sauvegardés par défaut

La liste d'exclusion livrée cache `/var/lib/docker/*` — les couches d'images se
reconstruisent avec un `docker pull`. Mais `/var/lib/docker/volumes` contient les
DONNÉES des conteneurs, qu'aucune image ne reconstruit : un volume était donc
silencieusement absent de toutes les sauvegardes.

La règle est dans la liste, comme les autres, et dans la syntaxe que rsync
comprend déjà (`+` = inclusion) :

    + /var/lib/docker/volumes/***
    /var/lib/docker/*

L'ordre fait tout : rsync applique ces règles de haut en bas et retient la
première qui décide, donc l'inclusion doit précéder l'exclusion. Aucune clé de
configuration n'a été ajoutée — une décision de sauvegarde se lit dans la liste.
Une liste personnelle doit recevoir la ligne (mesuré : sans elle, le volume
n'est pas copié) ; `init` ne réécrit pas un fichier existant.

### Le bilan du snapshot ne confond plus « zéro » et « pas mesuré »

`files 600 576 · apparent size 53.0 GiB · data written 2.9 KiB` : le rapport
entre les deux chiffres se lit comme une mesure cassée. Sur ce run-là, il
l'était — l'utilisateur avait reparti le dépôt de zéro, donc `system reference
none`, donc tout avait été transféré. Les deux chiffres venaient des
statistiques de rsync, qui n'étaient pas arrivées dans le journal.

Trois états, désormais distingués :

- statistiques présentes et zéro fichier → `no file written`, une mesure ;
- statistiques présentes et N fichiers → `N files written` ;
- statistiques absentes → `count unavailable (no rsync statistics)` et, au
  bilan, `data written  unknown (rsync statistics missing from the log)`.

Un montant dérisoire face à la taille apparente reste expliqué quand il est
mesuré : `(nothing new: every file was already in the repository)` à zéro, ou
`(deduplicated: …)` sous 1 %. Ce qualificatif ne peut plus masquer une mesure
manquante.

Et `duration` s'écrit comme partout ailleurs : `21m52s`, plus `1312s` à
convertir de tête.

### Chaque relevé d'empreintes nomme son arbre

Deux lignes `SHA-256 checksums` identiques se suivaient — une par partie, system
puis data — et rien ne disait laquelle était laquelle : on pouvait lire un
doublon. Le libellé porte maintenant l'arbre, `SHA-256 checksums (system)` /
`(data)`, comme les relevés d'exclusions. Les trois messages de cette étape
(ligne d'avancement, journal, bilan) sont qualifiés de la même façon.

### Le compteur de fichiers dit qu'il compte les fichiers TERMINÉS

`0 files · 0/s | 3.49 GiB written · 99.7 MiB/s` : pendant le transfert d'un gros
fichier, le compteur affichait zéro alors que des Gio circulaient. Ce n'était pas
faux — rsync ne signale un fichier dans son journal d'éléments qu'une fois
celui-ci TERMINÉ — mais ça se lisait comme un gel.

Les deux endroits qui l'affichent (ligne d'avancement et `logs/progress.txt`)
disent maintenant `N files done · N/s`, au singulier `1 file done`. Les largeurs
fixées des colonnes suivent (+5 caractères).

### Les métadonnées collent à leur transfert

Une ligne vide séparait le relevé d'exclusions du transfert et le relevé de
métadonnées. Les métadonnées sont DANS le snapshot : c'est la même étape du run,
et la ligne vide faisait lire deux opérations là où il n'y en a qu'une.

### La bannière du serveur ne sort plus au milieu du run

Sur une vraie sauvegarde ssh, le motd de `pam_motd` (le paragraphe « You are
entering into a secured area… ») apparaissait en plein milieu de la sortie,
juste après la création de `meta/system`. Cause : le dépôt du staging
(`repo_put_tree`) et la récupération d'un arbre (`repo_fetch_tree`) lançaient
`rsync` sur le canal ssh **sans retenue de la sortie d'erreur distante** —
chaque connexion porte la bannière — alors que `repo_put`, lui, la filtrait
déjà. Les deux passent par `_repo_rsync_quiet`, qui garde le texte d'erreur (la
bannière commence par `#`, donc elle se trie).

Même famille, corrigée au passage : `--stderr=errors` sur les rsync de
restauration (leur journal n'a pas à contenir la bannière) et `dest_rsh_quiet`
pour l'envoi des assistants de `server-setup`, où la bannière arrivait juste
avant la demande de mot de passe.

Avec `--progress`, la progression de rsync sort sur la sortie STANDARD, la
bannière sur celle d'ERREUR : le `tee` du mode `--progress` fusionnait les deux
et l'affichait en plein écran, au milieu de la progression d'une restauration.
Seule la sortie standard passe désormais par `tee` ; la sortie d'erreur rejoint
le journal du run, où elle reste inoffensive. Mesuré au passage :
`--stderr=errors` ne retient PAS cette bannière — elle est écrite sur le canal
ssh par `pam_motd` avant que rsync ne démarre, donc ce n'est pas un de ses
messages et il ne peut pas la filtrer.

### Les relevés de métadonnées vont au journal, plus à l'écran

`file capabilities 13 binaries`, `mise tools (root) 31 tools`, `npm packages
(root) 4 packages`, `flatpak (system) 7 applications`, `environment (alice)
PATH, 23 completion directories`, `systemd timers (alice) 13 units enabled` :
ces lignes décrivent des FICHIERS du snapshot, pas des événements du run, et
elles occupaient la sortie d'une sauvegarde ordinaire.

Elles sont désormais écrites au journal dans tous les cas et ne reviennent à
l'écran qu'avec `--verbose`. Restent sur la console : destination, transport,
références, listes d'exclusion, artefacts écartés, bilan des parties et le
récapitulatif du snapshot.

### Le bilan d'une partie compte ce que rsync dit avoir transféré

`system backup of / — no file written · 05m26s` sur un run qui avait écrit
30 Gio. Le compte venait du journal d'éléments (`--log-file-format=%i`) : quand
ce journal reste vide — constaté en ssh sur une sauvegarde de `/` — le bilan
annonçait « no file written », c'est-à-dire l'inverse de la vérité, et invitait
à ne pas lire le reste.

Le compte vient maintenant des statistiques de rsync
(`Number of regular files transferred:`), toujours écrites à la fin du
transfert, et ne se replie sur le journal d'éléments que si elles manquent.
Lecture par tranche d'offset, comme avant : le journal est commun aux parties
d'un run.

### La commande de suivi annoncée est lançable

Un run réel (`sudo backupsystem backup`) affichait
`progress  tail -f /tmp/backupsystem/<id>.progress`. Le répertoire de run est
privé (700, root:logbkp) : collée telle quelle, la commande rendait
« Permission denied » sur l'écran de l'utilisateur, qui est le seul à la lire.
La ligne porte maintenant le `sudo` qu'il devra réellement taper — et rien de
plus quand le run n'est pas privilégié (`progress_follow_cmd`, vérifiée sur les
trois cas : root via sudo, root sans sudo, utilisateur normal).

### Le débit annoncé est celui du transfert, plus le double

Sur une vraie sauvegarde ssh, la ligne de progression annonçait le double du
débit mesuré sur la machine. Le compteur lisait `/proc/<pid>/io` et **additionnait**
l'arbre de processus : un octet de fichier y est écrit deux fois (rsync dans le
tuyau, puis ssh vers le réseau), et en local `copy_file_range` est compté à la
fois en lecture et en écriture — mesuré sur cette machine, un rsync local de
512 Mio donnait 997 Mio comptés.

Le compteur mesure désormais chaque processus une fois et retient le **maximum**
de l'arbre, en préférant `write_bytes` (octets arrivés sur le stockage, donc sur
le disque du dépôt) et en repliant sur `wchar` quand il n'y a pas d'écriture
locale (dépôt distant). Vérifié : rsync local bridé, 261 Mio comptés pour 268
écrits ; la somme de l'arbre, elle, en annonçait 530.

La lecture de `/proc/<pid>/io` est aussi devenue sans fork (plus d'`awk` par
processus et par seconde) et ne laisse plus fuir `No such file or directory`
quand un processus meurt entre deux mesures.

### Le type du système de fichiers est nommé là où on en parle

« server filesystem: /dev/sdb1 on /srv/backups » promettait le système de
fichiers et ne donnait qu'un périphérique et un point de montage. `findmnt` est
désormais interrogé aussi pour `FSTYPE` (côté serveur comme en local), et le
type est nommé dans les trois endroits où le mot apparaît : la ligne du run
(« ext4 on /dev/sdb1 (mounted on /srv/backups) »), le récapitulatif d'`init`
et les lignes `filesystem` de `doctor`.

### Les lignes de tracé suivent la grille du bloc de contexte

`server filesystem`, `free space`, `collecting system/data metadata` étaient des
phrases : la valeur commençait après un libellé dont la longueur décidait de la
colonne, alors que les lignes `INFO` du même bloc partagent une colonne fixe.
Deux aides les mettent sur la même grille — `log_debug_row` (tracé) et
`ui_dry_row` (plan de simulation), étiquette `DEBUG` comprise : 7 + 1 + 48 + 1,
la valeur commence donc à la colonne 58 dans les deux styles d'étiquette.

Les deux bilans de fin suivent la même grille : `dry run finished` / `no file
written (snapshot …)` et `snapshot created` / `<id>`, en vert comme `ui_ok`, le
journal gardant son niveau `OK`.

### Le transport ouvre le bloc de contexte

`destination /srv/backups/ordi` ne disait pas qu'un run ssh
n'écrit pas là, mais sur le disque du serveur : le mot seul laissait chercher
un montage local. La première ligne est désormais le transport, avec le mode
DÉCLARÉ par la configuration dans le libellé et sa cible en valeur —
`transport (ssh)` / `backup@nas.lan`, `transport (mountpoint)` ou
`transport (local)` / le point de montage. La `destination` suit et ne porte plus
que le chemin, sans le répéter deux fois.

Le titre de fin est écrit aussi en simulation : un run qui annonce `start` dit
où il s'arrête, même quand il n'écrit rien.

### Un run ne dit plus deux fois ce qu'il fait

Quatre doublons dans une même sortie, tous reproduits sur un
`--verbose backup --dry-run` en transport ssh :

- la commande rsync s'affichait deux fois par partie : `log_debug` puis `ui_dry`
  imprimaient la même ligne sous `--verbose --dry-run` ;
- « unwritable log » sortait une fois par partie. En ssh le chemin du journal
  n'est pas celui du client, et les parties tournent dans un sous-shell (spinner)
  où un drapeau posé localement ne remonte pas : la sonde se fait maintenant une
  fois par run, et le sous-shell reçoit la décision. Une simulation, elle,
  n'écrit rien et n'a plus d'avertissement du tout ;
- « server filesystem » sortait deux fois, dont une AVANT le titre du run : la
  fonction qui vérifie l'empreinte est appelée deux fois, elle se tait désormais
  et c'est le préflight qui parle, une fois ;
- « collecting system metadata into /meta » : en simulation le répertoire de
  staging n'existe pas encore, la ligne annonçait donc un chemin racine. Elle
  nomme maintenant le chemin du dépôt, comme la partie data.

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
compte l'était (`DATA_ROOT=/home/alice`, `DATA_PATHS="."`). Une alerte fausse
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

`doctor` affichait `destination /srv/backups/ordi` en transport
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
  Sans `--part`, la restauration traite les deux arbres, et `--to` est alors
  refusé (deux cibles) ; `verify` les vérifie tous les deux.
- Une restauration `data` sans `--to` ni `--in-place` va dans `RESTORE_DIR_DATA`
  — une image, jamais l'arbre vivant. La racine enregistrée dans
  `meta/root.conf` dit d'où viennent les chemins relatifs, plus où les reposer :
  `--in-place` rend le chemin d'origine, `--to` choisit librement (et, sur une
  cible qui porte déjà un système restauré, y replace les données sous leur
  chemin absolu).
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
  facultatifs (`alice`, `./alice`, `alice/` : même arbre). Sont refusés,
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
  `meta/packages/<outil>-<compte>.list` (`mise-alice.list`,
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
