# Restaurer ce snapshot

`@@SNAPSHOT@@` — hôte `@@HOST@@`, parties `@@PARTS@@`, statut `@@STATUS@@`.
Écrit par `@@TOOL@@` @@VERSION@@ ; relevé le @@RECORDED@@.

<!-- system-only -->
Ce dossier contient l'arbre `@@PARTS@@`. Un run sans `--only` écrit les deux
arbres et laisse un snapshot par famille, sous le même identifiant — l'autre est
dans `snapshots/<autre famille>/@@SNAPSHOT@@/`.
<!-- /system-only -->
<!-- user-only -->
Ce dossier contient l'arbre `data`, et rien d'autre : ce snapshot vient d'un
dépôt de compte (`backupsystem --user`), qui ne sauvegarde jamais de machine.
<!-- /user-only -->

Il y a deux façons de restaurer, et la première ne demande que `rsync`. Toutes
les deux ont le droit d'échouer bruyamment : une restauration n'est jamais une
opération silencieuse et unique.

English: [`RESTORE.md`](RESTORE.md).

## Commence ici

Trois questions, dans cet ordre — les réponses décident des sections à lire.

1. **Je restaure quoi ?** Des fichiers seulement (un document, un compte, les
   données d'un service) → section 2 avec `--part data`, ou section 1 avec
   `./data/`. Une machine entière → dans l'ordre, et sans sauter la section 0.
2. **Le stockage existe-t-il déjà ?** Si la machine tournait sur LVM, LUKS ou une
   grappe RAID et que les disques sont neufs ou effacés, les volumes doivent
   être recréés *avant* d'écrire quoi que ce soit : section 0.
3. **Où est ce snapshot ?** Sur un disque local, rien à faire. Sur un hôte SSH ou
   un NAS, monte-le (ou `sshfs`) pour la voie rsync nue ; `backupsystem
   restore` parle le transport lui-même si la destination est configurée sur la
   machine depuis laquelle tu travailles.

<!-- user-only -->
## Ce snapshot vient d'un dépôt de compte

Ni l'arbre `system` ni les sections qui construisent une machine ne s'appliquent
ici : un dépôt de compte ne contient que `data`. Le binaire sait restaurer ce
snapshot sans root, dans un répertoire que le compte peut écrire :

    backupsystem --user restore --part data --to DIR
    backupsystem --user restore --part data --only docs/contrat.pdf --to DIR

Trois règles, et leurs refus : `--part system`, `--part all` et `--in-place` sont
refusés (il n'y a pas de machine à restaurer, et écraser l'arbre enregistré n'est
pas une restauration) ; la cible doit être inscriptible par le compte et hors du
dépôt, sinon la restauration écraserait les snapshots qu'elle lit ; les fichiers
reviennent au compte, parce qu'un run `--user` ne peut pas les donner à root —
c'est dit au lieu d'être tu.

La voie `rsync` nue marche aussi, sans l'outil :

    rsync -aHAX --no-owner --no-group ./data/ DIR/

Le reste du document décrit la restauration d'une machine entière ; les sections
concernées ne valent que pour un snapshot système, et celui-ci n'en est pas un.
<!-- /user-only -->

## Ce que contient ce dossier

    system/   ou data/   les fichiers eux-mêmes — un arbre ordinaire, aucun format à nous
    meta/                ce qui a été relevé sur la machine, voir plus bas
    meta/lvm/            groupes de volumes, PV, LV et le fichier du VG — seulement si le système tournait sur LVM
    logs/                le journal du run qui a écrit ce snapshot
    manifest.env|json    statut, parties, taille, nombre de fichiers, empreintes
    run-config.env       les réglages qui ont produit ce snapshot
    RESTORE-fr.md        ce fichier

Rien n'est compressé, rien n'est dans une archive, aucun outil n'est nécessaire
pour lire un fichier : `cat`, `rsync`, `diff` travaillent directement. Les
snapshots d'une même famille partagent leurs fichiers inchangés par liens durs
(`--link-dest`), donc copier un fichier depuis n'importe lequel suffit.

Ce que porte `meta/`, et à quoi sert chaque partie :

    os-release.txt          de quelle distribution il s'agissait
    fstab.txt crypttab.txt  ce que la machine comptait monter
    mounts.txt              ce qu'elle montait réellement, options en vigueur comprises
    disks.txt storage.txt   lsblk : partitions, systèmes de fichiers, et si un point
                            de montage reposait sur une partition, du LVM, du LUKS
                            ou une grappe RAID
    raid/                   définitions des grappes (mdadm --scan), géométrie, mdadm.conf
    capabilities.txt        capacités de fichiers (celles dont la perte casse des binaires)
    selinux/                mode, et les règles semanage locales
    packages/               listes pacman/dpkg/rpm, plus le relevé des outils par compte
    cron/                   le crontab système et ceux des utilisateurs
    systemd/                services activés, services en cours, unités de minuterie
    shell/                  PATH et fpath tels que chaque compte les voit
    root-files.list         ce qui se trouvait à la racine de /
    processes.list          ce qui tournait
    summary.env             comptes, tailles, avertissements levés pendant le run

## 0. Recrée le stockage d'abord, si la machine n'était pas sur partitions simples

Une sauvegarde par fichiers ne voit jamais les volumes : le groupe, les volumes
physiques et les volumes logiques sont le stockage *sous* les fichiers. Rien ne
peut être restauré dessus tant qu'ils n'existent pas à nouveau — d'où cette
section en premier, et pour les deux voies.

### LVM

Le snapshot porte de quoi recréer le groupe, à condition que la machine ait eu
LVM et les outils installés au moment du run :

    meta/lvm/vgs.txt   nom, uuid, taille, libre, taille d'extension, comptes PV et LV
    meta/lvm/pvs.txt   périphérique, uuid, groupe, taille, libre, pe_start
    meta/lvm/lvs.txt   chaque LV : nom, uuid, taille, attributs, type de segment
    meta/lvm/backup/   le fichier de métadonnées du VG, au format que vgcfgrestore lit
                       (le même fichier est aussi dans system/etc/lvm/backup/)

C'est l'**UUID du PV** qui décide : `vgcfgrestore` refuse un groupe dont les
volumes physiques ne portent pas les UUID enregistrés dans ce fichier. Sur des
disques qui ne sont pas les anciens, on reprend l'UUID dans `meta/lvm/pvs.txt` et
on rend à LVM le fichier qu'il relira ensuite :

    pvcreate --uuid <uuid_pv de pvs.txt> --restorefile meta/lvm/backup/<vg>.conf /dev/sdX
    vgcfgrestore <vg>            # prend par défaut la copie de /etc/lvm/backup/
    vgchange -ay

Le groupe, sa taille d'extension et chaque LV reviennent avec les mêmes noms **et
les mêmes UUID** : les lignes `UUID=` déjà présentes dans `/etc/fstab` et dans
`root=` restent valides. Recréer les volumes à la main (`vgcreate`/`lvcreate`)
marche aussi, mais attribue de nouveaux UUID — l'étape 1 d'*Avant de démarrer*
devient alors obligatoire, et les tailles se lisent dans `lvs.txt`.

### LUKS

L'en-tête n'est pas dans la sauvegarde. `cryptsetup luksFormat` fabrique un
nouvel UUID ; `--uuid <celui de meta/crypttab.txt>` impose l'ancien, ce qui garde
`etc/crypttab` et `root=` valides sans les éditer. Les slots de clé, eux, ont
disparu : la phrase de passe ou le fichier de clé est la seule entrée, et il n'a
jamais été dans le snapshot.

### RAID

Le snapshot porte la *définition* de la grappe, pas ses superblocs — ceux-là
vivent sur les disques. Si `mdadm` est installé, la partie métadonnées gagne :

    meta/raid/arrays.txt      la ligne exacte imprimée par `mdadm --detail --scan` :
                              nom de la grappe, version des métadonnées, UUID, membres
    meta/raid/detail-mdX.txt  géométrie de chaque grappe : niveau, nombre de
                              membres, taille de chunk, état — ce que --scan tait
    meta/raid/mdadm.conf      la configuration mdadm de la machine, quand elle en avait

Mêmes disques, superblocs intacts : `mdadm --assemble --scan` retrouve tout seul,
`mdadm.conf` compris. Disques neufs ou effacés : la définition dit toujours *quoi*
reconstruire, mais une assembly n'a rien à identifier — il faut créer la grappe
avec le même niveau, le même nombre de membres et la même taille de chunk.

Recréer attribue un nouvel UUID de grappe : une ligne d'`/etc/fstab` qui nomme la
grappe par UUID a besoin du nouveau (`blkid`) ; une ligne qui nomme `/dev/md0` n'a
besoin de rien. Les fichiers ne savent pas quel membre est lequel — le niveau
RAID, si.

## 1. Sans backupsystemNG — rsync nu

En root, depuis un dossier qui contient ce snapshot. C'est la voie à utiliser sur
un système de secours, où l'outil n'est pas installé.

### L'arbre système

    rsync -aHAX --numeric-ids -n ./system/ /mnt/restore-system/   # -n d'abord : il dit ce qu'il ferait
    rsync -aHAX --numeric-ids    ./system/ /mnt/restore-system/

`-H` conserve les liens durs (le partage avec les autres snapshots de la
famille), `-A` et `-X` transportent les ACL POSIX et les attributs étendus —
sans eux, les capacités de fichiers et les étiquettes SELinux de la source sont
perdues, et quelques binaires cessent de fonctionner sur un système durci.
`--numeric-ids` compte quand la base des comptes de la cible diffère de celle de
la source.

Ne le pointe jamais sur le `/` d'un système en marche : monte la cible ailleurs
et écris là.

### L'arbre de données

`data/` contient un dossier par chemin de données, relatif à `DATA_ROOT`
(`@@DATA_ROOT@@`, enregistré dans `meta/root.conf` et `run-config.env`).
Restaure-le sur la même racine, ou dans cette racine sous un système déjà
restauré :

    rsync -aHAX --numeric-ids ./data/ @@DATA_ROOT@@/
    rsync -aHAX --numeric-ids ./data/ /mnt/restore-system@@DATA_ROOT@@/

Le système **d'abord**, les données ensuite — jamais l'inverse : restaurer des
données dans une machine qui ne démarre pas laisse deviner lequel des deux est
en cause. Entre les deux, l'arbre doit être *rendu* amorçable : écrire les
fichiers ne suffit pas, et démarrer avant les contrôles de la section *Avant de
démarrer* est comme une récupération se transforme en second incident.

## 2. Avec backupsystemNG installé

Le même ordre, et l'outil s'occupe de la disposition, de l'fstab et de la
création des dossiers. Chaque commande lit UN arbre, et les deux arbres d'un run
partagent cet identifiant — `--part` n'est donc pas facultatif ici.

    # le système, dans un dossier à lui
    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part system --to /mnt/restore-system --mkdir

    # le rendre amorçable et prouver qu'il démarre (Avant de démarrer, plus bas),
    # SEULEMENT ENSUITE remettre les données dans cette racine :
    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part data   --to /mnt/restore-system

Cette seconde commande n'écrit **pas** les données à plat dans
`/mnt/restore-system`. La cible est reconnue comme une racine système restaurée
(elle a `etc/` et `usr/`), donc les données reprennent leur chemin absolu :

    /mnt/restore-system@@DATA_ROOT@@/…

Sur une cible qui n'est pas une racine système, `--to` reste littéral et les
arbres atterrissent à la racine du dossier nommé. Pour garder les données à
part — une image à copier ailleurs, ou un seul compte à rendre — omets `--to` :
elles vont dans `RESTORE_DIR_DATA` (`/mnt/restore-data` par défaut) :

    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part data

Un seul fichier ou dossier, depuis l'un ou l'autre arbre — le chemin est relatif
à la racine de cet arbre (`/` pour system, `@@DATA_ROOT@@` pour data) et
l'arborescence est recréée sous `--to` :

    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part system --only etc/ssh/sshd_config --to /mnt/restore-system
    sudo backupsystem restore --snapshot @@SNAPSHOT@@ --part data   --only mbanjieu/Documents --to /mnt/restore-data

`--layout=smart` refuse au lieu d'aplatir quand une partition de l'fstab
d'origine manque, `--layout-map=/boot=/dev/sdb1` en impose une, `--chroot` entre
dans le résultat. Une restauration dans `/` elle-même est possible et
destructrice : `--dry-run` d'abord.

**L'outil ne rend pas l'arbre amorçable.** Il réécrit l'`fstab` de la
destination quand une partition a été recréée (l'original est gardé en
`fstab.avant-restauration`) et il avertit pour le reste — mais `root=` dans le
chargeur, l'initramfs et `lvm.conf` ne sont pas de son ressort. Fais la section
*Avant de démarrer* ci-dessous avant le premier démarrage.

## Avant de démarrer — les deux voies

C'est la partie qui transforme un arbre en machine, et aucune des deux voies ne
la fait pour toi. Dans la racine restaurée (`sudo backupsystem chroot --to R`, ou
`chroot R` après avoir monté `/proc`, `/sys` et `/dev`) :

1. **`/etc/fstab`** — chaque entrée doit nommer une partition qui existe *sur
   cette machine*, par la bonne clé. Compare chaque `UUID=`/`LABEL=` avec
   `blkid` ; retire les lignes de ce que tu n'as pas restauré ; vérifie que
   chaque point de montage est un dossier existant et vide avant d'y monter
   quoi que ce soit. Un UUID qui a changé est la panne classique : l'arbre
   démarre sur un shell d'urgence. (`/boot` et `/boot/efi` sur leurs propres
   partitions, et `/home`, `/var` pliés ou non, sont exactement ce qu'une
   sauvegarde fichier aplatit — c'est ici qu'on le défait.)
2. **Le chargeur** — le cœur de GRUB ou le binaire de systemd-boot vit dans la
   partition EFI, qui n'est *pas* dans la sauvegarde de fichiers, et son entrée
   NVRAM appartient au firmware. Réinstalle-le (`grub-install` /
   `bootctl install`), régénère sa configuration
   (`grub-mkconfig -o /boot/grub/grub.cfg`), et assure-toi que le `root=` de la
   ligne de noyau nomme la nouvelle racine — pas l'ancien disque.
3. **L'initramfs** — si la racine a changé de support (partition → LVM, nouveau
   conteneur LUKS, autre jeu RAID), l'initramfs doit être reconstruit
   (`mkinitcpio -P`, `dracut -f`) : il embarque les modules et l'ordre des hooks
   qui ouvrent ce support.
4. **Le chiffrement** — l'*en-tête* LUKS n'est pas dans la sauvegarde (cet outil
   est au niveau fichier, pas au niveau bloc). Un conteneur recréé a un nouvel
   UUID : reporte-le dans `etc/crypttab` et dans `root=`, puis reconstruis
   l'initramfs.
5. **SELinux** — sur un système étiqueté, relabellise l'arbre une fois en place
   (`restorecon -R /`) ; l'outil ne le fait que si `SELINUX_RELABEL` était réglé
   au moment de la sauvegarde.
6. **Alors** démarre. Garde l'ancien `fstab` et les anciennes entrées du
   chargeur jusqu'à ce que la nouvelle machine ait démarré deux fois.

Si tout cela pèse trop lourd pour l'urgence du moment, le repli honnête est de
démarrer un système de secours, de ne restaurer que les données
(`/mnt/restore-data`), et de réinstaller le système depuis sa liste de paquets
(`meta/packages/`) — le même snapshot la porte.

## Liste de contrôle

À cocher avant de dire que c'est fini — chacune de ces lignes a déjà cassé une
restauration quelque part.

    [ ] volumes recréés et actifs (LVM/LUKS/RAID) — section 0
    [ ] arbre système écrit, puis les données, dans cet ordre
    [ ] fstab : chaque UUID/LABEL existe ici (blkid), aucune ligne pour une partition sautée
    [ ] chargeur réinstallé, sa configuration régénérée, root= nomme la nouvelle racine
    [ ] initramfs reconstruit si la racine a changé de support
    [ ] crypttab mis à jour si un conteneur a été recréé
    [ ] propriété et droits : `ls -l /etc/shadow`, `getcap -r /usr/bin 2>/dev/null`
    [ ] la machine a démarré deux fois avant de retirer l'ancien fstab et les anciennes entrées

## Ce qu'aucune des deux voies ne fait

- **Aucun système de fichiers n'est créé, formaté ni redimensionné** — les
  partitions et leurs systèmes de fichiers sont à toi.
- **Rien n'est vérifié pour toi** dans la voie rsync. Si `CHECKSUMS=@@CHECKSUMS@@`
  dans le manifeste vaut `full` ou `random`, `sha256sum -c checksums.sha256`
  (dans l'arbre) dit ce qui a survécu.
- **Rien n'est rendu amorçable** — voir *Avant de démarrer* plus haut : fstab,
  UUID, chargeur et initramfs sont des décisions propres à *cette* machine.
- **Ni en-tête LUKS, ni clé, ni superbloc RAID** — ils vivent sous les fichiers
  et n'ont jamais été copiés. Ce que le snapshot porte, c'est leur *description* :
  `meta/lvm/`, `meta/raid/`, et le crypttab qui nomme les conteneurs.

Un snapshot d'une autre génération de schéma (voir `manifest.env`) est refusé par
`restore`, `verify` et `archive` — volontairement : un arbre ancien se lit avec
les outils qui l'ont écrit, pas à l'estime.

## Vérifier avant de s'y fier

    sudo backupsystem verify --snapshot @@SNAPSHOT@@    # avec l'outil
    diff -r --brief ./system/etc /mnt/restore-system/etc   # à la main, sur ce qui compte

## Ce snapshot

    snapshot     @@SNAPSHOT@@
    host         @@HOST@@
    parts        @@PARTS@@
    status       @@STATUS@@
    size         @@SIZE@@
    files        @@FILES@@
    checksums    @@CHECKSUMS@@
    recorded     @@RECORDED@@

Les réglages qui l'ont produit — chemins exclus, arguments rsync, rétention,
espace libre minimum — sont dans `run-config.env`, à côté de ce fichier. La
configuration vivante de la machine qui l'a pris n'est pas dans un snapshot de
l'arbre data ; elle est dans l'arbre system, sous `system/etc/backupsystemNG/`.
