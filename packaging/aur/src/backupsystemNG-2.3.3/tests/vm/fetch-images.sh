#!/usr/bin/env bash
# Récupère l'image cloud Debian 13 arm64 et le firmware UEFI nécessaires à
# tests/vm/bs-vm.sh. Les fichiers vont dans le cache (jamais dans le dépôt).
set -euo pipefail

WORK=${WORK:-${XDG_CACHE_HOME:-${HOME}/.cache}/backupsystemNG-vm}
IMG_DIR=${WORK}/images
mkdir -p "${IMG_DIR}"
cd "${IMG_DIR}"

if [[ ! -f debian-13-arm64.qcow2 ]]; then
    printf 'téléchargement de l image cloud Debian 13 arm64...\n'
    curl -sSL -o debian-13-arm64.qcow2 \
        http://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-arm64.qcow2
fi
printf 'image : %s\n' "$(du -h debian-13-arm64.qcow2 | cut -f1)"

if [[ ! -f usr/share/qemu-efi-aarch64/QEMU_EFI.fd ]]; then
    # nom exact à lire dans la liste : une version devinée rend une page 404
    printf 'recherche du paquet qemu-efi-aarch64...\n'
    deb=$(curl -sSL http://ftp.debian.org/debian/pool/main/e/edk2/ \
        | grep -oE 'qemu-efi-aarch64[^"<>]*\.deb' | sort -u | tail -1)
    [[ -n ${deb} ]] || { printf 'paquet qemu-efi-aarch64 introuvable\n' >&2; exit 1; }
    curl -sSL -o qefi.deb "http://ftp.debian.org/debian/pool/main/e/edk2/${deb}"
    bsdtar -xf qefi.deb
    tar -xJf data.tar.xz
    rm -f qefi.deb data.tar.xz control.tar.xz debian-binary
fi
printf 'firmware : %s\n' "$(du -h usr/share/qemu-efi-aarch64/QEMU_EFI.fd | cut -f1)"

printf '\nprêt. lancer : tests/vm/bs-vm.sh\n'
