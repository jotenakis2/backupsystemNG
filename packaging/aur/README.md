# Paquet AUR

`PKGBUILD` pour `backupsystemng`, et son `.SRCINFO` — les deux fichiers que
l'AUR exige. Ils se tiennent à la main : toute modification du `PKGBUILD` doit
être suivie de

    makepkg --printsrcinfo > .SRCINFO

L'AUR refuse un `.SRCINFO` en retard sur le `PKGBUILD`, et le refus arrive après
le push, dans un message peu bavard.

## Sans compte AUR

L'AUR n'accepte un paquet que d'un compte qui a poussé. Tant qu'il n'y en a pas,
le `PKGBUILD` reste utilisable tel quel, depuis un clone du dépôt :

    git clone https://github.com/jotenakis2/backupsystemNG
    cd backupsystemNG/packaging/aur
    makepkg -si          # construit puis installe avec pacman

C'est exactement ce que ferait `yay -S backupsystemng` une fois publié : même
recette, même paquet, seule la distribution manque.

Le paquet construit est aussi **attaché à chaque release** (`pacman -U
backupsystemng-<version>-1-any.pkg.tar.xz`, avec son `.sha256`), pour les
machines qui préfèrent ne pas compiler. C'est ce que le README annonce tant que
les inscriptions à l'AUR sont fermées.

## Première publication

1. Clé SSH publique enregistrée sur <https://aur.archlinux.org> (My Account →
   SSH Public Key). Sans elle, `ssh aur@aur.archlinux.org` répond
   `Permission denied (publickey)` — c'est le seul prérequis.
2. Cloner le dépôt vide, y déposer les deux fichiers, pousser :

       git clone ssh://aur@aur.archlinux.org/backupsystemng.git
       cd backupsystemng
       cp …/packaging/aur/PKGBUILD …/packaging/aur/.SRCINFO .
       git add PKGBUILD .SRCINFO
       git commit -m "2.2.0-1"
       git push

Le paquet apparaît dans l'AUR au premier push, et son mainteneur est le compte
qui a poussé.

## Nouvelle version

1. `pkgver=` dans le `PKGBUILD`.
2. La somme porte sur l'**archive de la release**, pas sur celle du tag — c'est
   celle qu'on a publiée et qu'on peut revérifier :

       curl -sL "https://github.com/jotenakis2/backupsystemNG/releases/download/vX.Y.Z/backupsystemNG-X.Y.Z.tar.gz" | sha256sum

   Les archives `archive/refs/tags/…` de GitHub ne se comparent pas à elles-mêmes
   d'un jour à l'autre ; l'asset de release, si.
3. `makepkg --printsrcinfo > .SRCINFO`, puis les deux fichiers dans le même
   commit.

## Vérifier avant de pousser

    makepkg -f --nodeps            # construit le paquet
    namcap PKGBUILD                # si namcap est installé
    bsdtar tf *.pkg.tar.*          # ce qui part réellement chez l'utilisateur

Le 2.2.0 a été construit ainsi : paquet `any` de 405 Ko en `.pkg.tar.xz`
(`PKGEXT` local), contenant `bin/{backupsystem,bsng,bsng-mail}`,
`lib/backupsystemNG/`, les deux complétions, les pages de man compressées,
l'entrée de bureau, six fichiers d'icône et la licence sous
`share/licenses/backupsystemng/`.
