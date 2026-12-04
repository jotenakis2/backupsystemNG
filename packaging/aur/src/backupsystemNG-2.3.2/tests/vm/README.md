# Tests en machine virtuelle

La suite `tests/run.sh` s'exécute sur la machine de l'auteur, avec des stubs :
elle ne voit ni système de fichiers réel, ni systemd, ni redémarrage. Or
`backupsystemNG` touche exactement à ça — empreinte du système de fichiers,
`flock`, `findmnt`, unités systemd installées puis retrouvées après un reboot.
Ces tests-là demandent une vraie machine.

Deux niveaux :

- **conteneur** (rapide, sans privilège) : les fonctions qui ne dépendent que de
  fichiers — `init`, `config`, `backup`, `restore`, `archive`, `prune`, `verify`.
  Un `podman run -v "$PWD":/src:ro debian:13` suffit pour reproduire un défaut.
- **VM** (minutes, un redémarrage) : ce que le conteneur ne peut pas prouver —
  destination sur un système de fichiers réel, timers systemd, survie au reboot.

## Prérequis

```sh
sudo pacman -S qemu-system-aarch64 qemu-img cloud-image-utils
tests/vm/fetch-images.sh          # image cloud Debian 13 arm64 + firmware UEFI
```

`qemu-system-aarch64`, `qemu-img` et `cloud-localds` doivent être présents ;
`fetch-images.sh` place l'image et le firmware dans
`${XDG_CACHE_HOME:-~/.cache}/backupsystemNG-vm/images`, jamais dans le dépôt.

## Lancer

```sh
tests/vm/bs-vm.sh                            # campagne complète, deux démarrages
RUN=run2 DISK_SIZE=24G tests/vm/bs-vm.sh     # autre overlay, disque plus grand
ACCEL=kvm tests/vm/bs-vm.sh                  # accéléré si /dev/kvm est sûr à utiliser
GUEST=tests/vm/probe-system.sh tests/vm/bs-vm.sh   # sonde ciblée, un seul démarrage
```

Le script démarre l'invité avec `-serial file:…/serial-<n>.log`, laisse
l'invité exécuter `bs-guest.sh` (unité systemd oneshot), puis lit les lignes
`MARKER:` du journal série. Chaque commande testée produit `MARKER:<nom>_RC=<code>` ;
quand le code n'est pas zéro, les six dernières lignes de sortie suivent en
`MARKER:OUT`, ce qui évite d'aller fouiller un journal interne à l'invité.

## Une campagne qui ne démarre pas n'est pas un succès

Sans aucun `MARKER:DONE2`, le script sort en **erreur** : une image dont
cloud-init ne se déclenche pas produisait « --- marqueurs » vide et un code 0.
Constaté sur `opensuse-leap-15.6-arm64.qcow2` : l'invité va jusqu'au prompt de
connexion, sans une ligne de cloud-init, avec le seed disque comme avec le seed
réseau — cette image ne consomme ni l'un ni l'autre.

## Lecture des résultats

Codes attendus, à distinguer d'un échec :

| Marqueur | Attendu | Sens |
|---|---|---|
| `doctor_pre_RC` | 4 | pas de configuration : refus normal avant `init` |
| `guard_root_RC` | 3 | destination `/` refusée |
| `guard_dev_RC` | 3 | destination sur `devtmpfs` refusée |
| `backup_locked_RC` | 8 | verrou tenu, seconde exécution refusée |
| `verify_nochecksums_RC` | 4 | snapshot sans empreintes : `verify` refuse et nomme `--checksums` / `--health` |
| `push_no_rclone_RC` | 7 | rclone absent (famille archive/cloud) |
| `TUI` | `non_teste` | interface interactive, non pilotable sans terminal |

Tout le reste doit être à 0, et le second démarrage doit retrouver les quatre
unités (`TIMERS=2`, `TIMER_ENABLED=enabled`) ainsi qu'un `doctor` et un `list`
à 0.

## Ce que la campagne ne prouve pas

- La TUI : elle exige un terminal et Gum.
- `push` avec un vrai remote rclone : seul le refus sans rclone est testé.
- Un disque externe ou un NAS : la destination est un dossier local assumé
  (`--transport local`), donc l'identité de volume n'est pas éprouvée sur un vrai
  montage.

## Sondes ciblées

`probe-system.sh` et `probe-combo.sh` isolent une question précise (la partie
`system` seule, puis les deux familles ensemble) et impriment le contenu du
snapshot et le JSON de `list`. Elles servent à trancher « défaut de l'outil »
contre « erreur du harnais » sans relancer la campagne entière.
