# Mode `--user` : sauvegardes data sans root

État : conception, à valider avant implémentation (2026-12-03).
Portée : nouveau dépôt uniquement. Les dépôts existants (root) ne sont pas
concernés et ne se convertissent pas.

## 1. Problème

Aujourd'hui `backup` refuse de tourner hors root, quelle que soit la famille :

    backup must run as root: without it /etc/shadow, capabilities, xattrs and
    the btrfs topology are not collected        (lib/cmd_backup.sh:2303)

Ces quatre raisons décrivent la famille `system`. Une sauvegarde `data` limitée
au home d'un compte n'en a besoin d'aucune : les métadonnées `data` sont déjà
restreintes aux comptes présents dans `DATA_PATHS` (`_backup_account_records`,
filtre `_account_in_data`), et `crontab -l` sur soi-même comme l'inventaire
mise/flatpak/npm/cargo fonctionnent sans privilège.

L'objectif : un compte sans sudo sur sa machine sauvegarde son home dans un
dépôt qui lui appartient, en lecture comme en écriture, avec ses propres
minuteurs.

## 2. Définition du mode

`--user` est une option globale, explicite. Elle vaut pour toutes les commandes
qui l'acceptent et se combine avec elles (`bsng --user backup`,
`bsng --user list`, …). Elle n'est jamais déduite de l'uid : un root qui la passe
obtient le mode utilisateur, et un utilisateur qui ne la passe pas obtient le
comportement d'aujourd'hui (refus).

Conditions réunies en mode `--user` :

    1. EUID != 0 ;
    2. la configuration vient du centre utilisateur (section 3) ;
    3. la seule famille écrite est data (--only data forcé) ;
    4. DATA_ROOT est le home de l'appelant, et chaque entrée de DATA_PATHS y
       résout (section 5) ;
    5. le dépôt porte la marque user (section 4).

Chacune est vérifiée au démarrage, avant toute écriture, et le refus nomme la
condition violée — pas un « permission denied » qui arrive trois minutes plus
tard au milieu d'un rsync.

## 3. Centre de configuration utilisateur

    ${XDG_CONFIG_HOME:-$HOME/.config}/backupsystemNG/

C'est le seul répertoire d'où une configuration est lue en mode `--user`. Les
listes d'exclusion suivent puisqu'elles sont dérivées de `BSNG_CONFIG_DIR`
(`exclude-data.txt`, `exclude-system.txt`, `config.sh:288`).

Résolution : `BSNG_CONFIG_DIR` garde son défaut `/etc/backupsystemNG` pour root ;
en mode `--user` il vaut le centre XDG, sans repli sur `/etc`, même si le fichier
système est lisible. Un `--config` ou `--config-dir` explicite pointant hors du
centre est refusé : c'est précisément le mélange d'identités qu'on veut rendre
impossible.

`init`, `config set`, `config edit` fonctionnent dans le centre sans privilège —
ils écrivent un fichier qui appartient à l'appelant. Ce sont aujourd'hui les
seuls usages de `require_root` qu'un simple fichier suffisait à justifier
(`cmd_config.sh:114`, `:126`).

## 4. Le dépôt marqué, et pour de bon

`.backupsystem/identity.json` porte déjà `schema` et `host_label`. Il gagne deux
clés :

    mode=user|system
    owner_uid=<uid du compte qui a fait init --user>

Lecture tolérante : une clé absente vaut `system`, donc les dépôts existants
sont lus comme aujourd'hui et aucun `DEST_SCHEMA` ne bouge.

Croisements refusés :

    --user  sur un dépôt marqué system   → refus, message nommant la marque
    root    sur un dépôt marqué user     → refus, idem
    --user  sur un dépôt sans identité   → refus (« run --user init first »)

La décision est posée : un dépôt `--user` le reste à vie. Il n'existe ni
`--convert`, ni promotion vers un dépôt système ; une sauvegarde de home qui
devient un dépôt de machine se refait (`init` ailleurs), elle ne se transforme
pas.

## 5. Ce que la configuration a le droit de dire

`DATA_ROOT` doit être le home de l'appelant, tel que le système le connaît
(`getent passwd <user>`), et chaque entrée de `DATA_PATHS` doit résoudre dedans
après normalisation : `.` et `./Documents/Projets` passent ; `/srv`, `..`,
`./../autre`, et tout chemin dont la normalisation sortent du home sont refusés.
La règle est vérifiée à la validation, pas au moment de la copie.

`BACKUP_SYSTEM=true` perd son sens en mode `--user` : la clé est ignorée avec un
avertissement, jamais une erreur (un fichier venu d'une configuration machine
reste lisible).

`LOG_GROUP` : vide par défaut en mode utilisateur. Un compte qui veut le poser
peut le faire à condition d'appartenir au groupe ; sinon le `chgrp` échoue
silencieusement (comportement actuel, `core.sh:33`) et le snapshot reste en 700.

## 6. Commandes, par palier

Palier 1 — le dépôt doit être utilisable de bout en bout sans root :

    init --user           crée le dépôt, la marque, la configuration
    config                get/show/set/check/edit dans le centre
    backup                --only data forcé ; métadonnées data ; verrou ; logs
    list                  manifestes, latest, tailles — déjà sans root
    doctor                + une ligne qui dit le mode et saute les contrôles
                          qui exigent root au lieu de les annoncer manquants
    verify                empreintes du dépôt (voir transport, section 7)
    archive               tar + zstd, écrit dans ${ARCHIVE_DIR} du compte
    delete, prune         sur un dépôt qui lui appartient : les `require_root`
                          de principe tombent (cmd_delete.sh:555,
                          cmd_prune.sh:380) ; confirmation et dry-run inchangés
    restore               restauration de chemins data dans une cible
                          inscriptible par le compte ; le montage, le chroot,
                          btrfs et SELinux restent réservés à root

Palier 2 — planification :

    schedule              variante « unités utilisateur » : écrit
                          ~/.config/systemd/user/backupsystem-*.{service,timer}
                          avec un `WantedBy=timers.target` utilisateur, et
                          `systemctl --user enable --now`. `Persistent=true`
                          garde son sens (rattrapage au démarrage de session,
                          pas de la machine).

Hors mode `--user` (refus explicite) : `system`, `all`, `chroot`,
`server-setup`.

## 7. Transport ssh en mode `--user` — implications

C'est le point qui demande le plus de travail, parce que le transport ssh a été
écrit pour un run root qui parle à un serveur possédé par le même admin.

Deux canaux, et ils ne partagent presque rien :

    mountpoint   un montage NFS côté client ; le serveur ne voit que des
                 écritures d'un client, et c'est l'EXPORT qui décide de l'uid
                 qui arrive (section 7.1) ;
    ssh          aucun montage, aucun NFS, aucun export : la destination est un
                 chemin du disque du serveur, atteint par la session ssh, et
                 `rsync --rsync-path` y travaille. La seule permission qui compte
                 est celle du système de fichiers du serveur pour le compte ssh.

Autrement dit, le mode `--user` en `ssh` n'a pas besoin que le serveur exporte
quoi que ce soit.

Ce qui change mécaniquement :

    SSH_RSYNC_PATH   défaut `sudo rsync` (dest.sh:375) → `rsync` en mode --user
    sonde de démarrage  dest.sh:535 exige aujourd'hui que `sudo rsync` réponde
                     sur le serveur, et meurt sinon ; en mode --user elle vérifie
                     la présence de `rsync` sous l'identité ssh, sans sudo
    assistants       bsng-verify et bsng-rmtree sont appelés en `sudo` sur le
                     serveur (dest.sh:105, :401) ; en mode --user ils ne le sont
                     plus

Les trois conséquences, à trancher ici et pas au moment du code :

1. **Aucune règle sudoers côté serveur.** C'est l'intérêt du mode : on parle à un
   serveur qu'on ne possède pas en root. Il faut seulement que le chemin de
   destination soit inscriptible par le compte ssh — une permission de système
   de fichiers ordinaire, côté serveur. Rien à voir avec un export : en `ssh`,
   il n'y a pas de NFS du tout.

   L'export ne concerne que `mountpoint`. Mesuré le 2026-12-03 sur le serveur de
   l'auteur, pour ce transport-là :
   `/media/diskusb/data 192.168.50.0/24(rw,async,no_subtree_check,no_root_squash)`
   — ni `all_squash` ni `root_squash`, donc l'uid est passé tel quel, et un
   `mkdir` fait en uid 1000 côté client réapparaît en `uid=1000 gid=1000` côté
   serveur. **Aucun changement d'export n'est donc nécessaire** ; ce qui manque
   est un répertoire à uid 1000 dans l'arbre, ce que le nouveau dépôt fournit.
   Corollaire : avec `no_root_squash` et sans `all_squash`, n'importe quel client
   du /24 peut écrire sous n'importe quel uid. En `mountpoint`, la frontière
   « ce dépôt appartient à ce compte » est donc tenue par la marque et le mode de
   l'outil, pas par le serveur NFS — alors qu'en `ssh`, elle est tenue par le
   serveur lui-même, puisque l'écriture passe par son compte.

2. **Empreintes.** bsng-verify calcule sur le disque du serveur et écrit
   `checksums.sha256` à côté du snapshot. Sous root il est installé par
   `server-setup` et appelé via sudo ; en `--user` il n'y a ni l'un ni l'autre.
   La réponse retenue n'est pas de réécrire la logique en `sha256sum` distant :
   c'est **le même script, poussé chez le compte et appelé par lui**. Un seul
   code, donc un seul format — un snapshot écrit en `--user` reste vérifiable
   par l'outil root, et l'inverse.

   Trois ajustements l'accompagnent :

   - **poussé à chaque run, pas une fois.** `server-setup` compare déjà les
     empreintes du fichier livré et de la copie installée, et réinstalle si
     elles diffèrent ; sans cela un `make install` côté client laisserait une
     copie périmée sur le serveur, et le format dériverait en silence ;
   - **`~/.local/bin/bsng-verify`, appelé par chemin absolu.** Une session ssh
     non interactive ne lit pas `~/.bashrc`, donc le PATH n'y contient pas
     `~/.local/bin` ; et une place dans le dépôt serait emportée par
     `delete all`, alors qu'un outil ne doit pas disparaître avec les données ;
   - **la racine autorisée vient de l'appelant.** L'assistant root lit
     `/etc/bsng-rmtree.root` ; en `--user` le client passe la racine du dépôt
     (`SSH_PATH/<hôte>`) et le script vérifie que le chemin réel y est. Le
     contrôle reste, sa source devient l'appelant.

   Le gain dépasse les empreintes : `bsng-rmtree` et `bsng-lock` suivent
   exactement le même schéma. Les trois assistants poussés chez le compte, donc
   aucune règle sudoers et aucun `server-setup` en mode `--user`.

   **Ni `server-setup --user`, ni étape manuelle.** Ce que fait `server-setup`
   aujourd'hui — installer dans `/usr/local/sbin`, écrire des règles sudoers,
   demander le mot de passe sudo du serveur — est une action d'administrateur
   sur une machine qu'on possède, et aucune de ses trois pièces n'existe en
   `--user`. La poussée est donc faite par le run lui-même, à l'instant où il a
   besoin de l'assistant (`ssh … cat > ~/.local/bin/<outil>`, `chmod +x`,
   empreintes comparées pour ne remplacer que ce qui a changé), annoncée d'une
   ligne quand quelque chose bouge. Une commande séparée réintroduirait une
   étape manuelle pour une action que le compte peut faire seul, sous un nom qui
   parle de serveur et de sudo.

   Ce qui reste partagé entre les deux canaux, et qui empêche « deux façons de
   faire » : le fichier lui-même (`share/nas/*.sh`), la comparaison d'empreintes,
   et le confinement par racine passée en argument. Deux canaux d'installation,
   parce que le privilège diffère ; une seule vérité sur les trois outils.

3. **Suppression.** bsng-rmtree existe pour supprimer un snapshot sans repasser
   par NFS et sans risquer un chemin trop large. En mode --user, la suppression
   passe par `rm -rf` sous l'identité ssh, sur un chemin construit par nous et
   vérifié (racine du dépôt connue, refus de `..` et de `/`) ; le verrou distant
   (`bsng-lock`) reste utilisé s'il est installé, sinon le verrou local suffit
   quand le dépôt n'a qu'un écrivain — ce qui est le cas par construction.

Ce qui reste strictement identique : la lecture des manifestes, la liste des
arbres (`_tree_list`), `latest`, le verrou logique du run, et le calcul de
l'empreinte de l'identité du disque — cette dernière change seulement d'identité
d'appel (ssh au lieu de sudo), et exige que le point de montage soit lisible par
le compte.

Livraison en trois temps, validée le 2026-12-03 :

    1. `local`      un simple répertoire du compte — aucun transport à adapter,
                    c'est le socle du mode et le premier cas de test ;
    2. `mountpoint` le montage NFS local (cas de cette machine) ;
    3. `ssh`        en dernier, quand les trois points ci-dessus sont tranchés.

Livré le 2026-12-04, dans cet ordre. Le refus temporaire de `ssh` a disparu le
même jour, une fois les trois points tranchés et mesurés sur un vrai serveur
(Debian 13, compte non privilégié) : `init`, `backup --checksums`, `list`,
`verify`, `restore` et `delete backups` y passent sans sudo, et le journal du
serveur ne voit qu'un `rsync` nu et trois scripts dans `~/.local/bin`.

Deux corrections trouvées par ces essais, et qui valent au-delà du mode :

- `bsng-rmtree` relisait `/etc/bsng-rmtree.root` même quand `BSNG_RMTREE_ROOT`
  était posé, et refusait alors le dépôt du compte (« outside /media/… ») ; il
  ne lit plus `/etc` que si la variable est vide, comme `bsng-lock`.
- `schedule status` interrogeait le gestionnaire SYSTÈME : une unité système
  homonyme y était lue comme « enabled » pour un compte qui n'avait jamais
  activé la sienne.

Le palier 2 (`schedule`) est livré en même temps : unités du compte sous
`${XDG_CONFIG_HOME:-~/.config}/systemd/user`, `systemctl --user`, `--user` dans
chaque ExecStart, famille data seule, et `doctor` qui dit si le linger est
autorisé — sans lui, un minuteur ne part que compte ouvert.

## 8. Critères d'acceptation

    - `bsng --user init` crée ~/.config/backupsystemNG/ et le dépôt, marque
      mode=user + owner_uid, sans sudo ;
    - `bsng --user backup` écrit un snapshot data complet (data/, meta/,
      logs/, manifeste, latest) appartenant au compte ;
    - `bsng --user backup --only system` et `--only all` sont des erreurs
      d'usage, avec un message qui dit pourquoi ;
    - un DATA_PATHS hors home est refusé à la validation ;
    - un dépôt marqué user refuse un run root, et l'inverse ;
    - `list`, `verify`, `delete`, `prune`, `restore --only <chemin>` passent
      sans sudo dans le bac à sable ;
    - la porte reste verte, sans nouvelle exclusion.

## 9. Cas de test

    123_user_mode_refusals.sh   --only system/all, config hors centre, dépôt
                                système, dépôt sans identité, DATA_PATHS hors
                                home : chaque refus nommé ; rien n'est écrit
    124_user_mode_backup.sh      init --user + backup dans un bac à sable avec
                                un faux home ; vérifier data/, meta/summary.env
                                (COLLECTED=ok), latest, et la marque à vie
    125_user_mode_service.sh     delete/prune/verify sur le dépôt du cas 124 ;
                                le refus root→user|user→root dans les deux sens
    (palier 2) 126_user_mode_schedule.sh  unités dans ~/.config/systemd/user,
                                `systemctl --user` appelé (faux binaire), et
                                absence de toute écriture dans /etc

## 10. Hors périmètre

    - conversion d'un dépôt existant, dans un sens ou dans l'autre ;
    - restauration système (montage, btrfs, chroot, SELinux, /etc/shadow) ;
    - `server-setup` (il installe des assistants root par définition) ;
    - transport ssh en palier 1 (section 7) ;
    - sauvegarde d'un home d'un AUTRE compte que celui qui lance le run.

## 10 bis. État d'implémentation (2026-12-04)

Livré, palier 1, transport `local` et `mountpoint` :

    --user, le centre XDG, les cinq conditions et leurs refus nommés ;
    init --user (centre, marque mode=user + owner_uid, LOG_GROUP vidé,
    DATA_ROOT posé au home) ; backup --user (data forcé, DATA_PATHS vérifié) ;
    list, verify, archive, doctor, config ; delete, prune, restore ouverts au
    mode par require_admin_or_user (frontière = privilège de l'opération) ;
    ssh refusé explicitement, le temps que la poussée des assistants existe.

Corrigé après une mesure réelle (init + backup d'un dépôt `~/.backup` dans
`~`) : une destination posée DANS la source n'est plus refusée, elle est écartée
par `dest_self_exclusion`, comme la racine `/` d'une sauvegarde système. Ne
restent refusés que destination = source et source dans destination. Le bilan
affiche le chemin complet, et `same disk as source` dit la vérité sur un dépôt
sur le disque qu'il sauvegarde.

Ajouté après les premiers runs réels :

    un gabarit de configuration propre au compte (backupsystemNG-user.conf),
    sans clé système ni exclude-system.txt ; les chemins /etc réancrés sur le
    centre au chargement ; la couverture des comptes de /home tue en --user ;
    le répertoire de run en ${TMPDIR:-/tmp}/backupsystem-$USER ;
    restore adapté : data seulement, cible inscriptible et hors du dépôt,
    --in-place refusé, --no-owner --no-group et le bilan qui le dit (cas 125).

Livré depuis : le transport ssh (section 7) et `schedule` en unités
utilisateur. Cas 125 (restore), 126 (assistants ssh poussés et comparés) et 127
(unités du compte, `systemctl --user`) les éprouvent ; les trois ont été mutés.

Reste :

    1. un cas dédié à delete et prune en --user (les deux sont ouverts et
       éprouvés à la main sur un vrai serveur, mais pas par la suite) ;
    2. les captures et la doc TUI, si la fenêtre « snapshots » y gagne un jour ;
    3. une commande d'aide pour le linger (`loginctl enable-linger` demande
       root) : aujourd'hui doctor le signale, `schedule` ne le propose pas.

## 11. Décisions à confirmer

1. Centre de configuration : `${XDG_CONFIG_HOME:-$HOME/.config}/backupsystemNG`
   (validé « oui XDG »).
2. Dépôt `--user` à vie, sans conversion (validé).
3. Nouveau dépôt uniquement — pas de chemin de migration (validé).
4. Transport : `local`, puis `mountpoint`, puis `ssh` — `ssh` refusé en `--user`
   d'ici là (validé).
5. Empreintes en ssh : le MÊME assistant (`bsng-verify`), poussé chez le compte
   et appelé par son chemin absolu, plutôt qu'un `sha256sum` réécrit ou
   `CHECKSUMS=false` (validé le 2026-12-04).
6. La poussée des trois assistants en `--user` est faite par le run, jamais par
   `server-setup` ni par une étape manuelle (validé le 2026-12-04).
