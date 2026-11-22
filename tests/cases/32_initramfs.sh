#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : l'initramfs doit être sauvegardé.
#
# La liste d'exclusions livrée écartait « *.img » au titre des images disque.
# Sur Arch comme sur Debian, l'initramfs s'appelle /boot/initramfs-*.img : un
# système restauré depuis un snapshot sans lui ne démarre pas. Le motif est
# donc retiré des listes par défaut, et ce cas le vérifie sur le gabarit réel.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# noyau, initramfs et une vraie image disque : seule la dernière est écartée
mkdir -p -- "${ROOT_SRC}/boot"
printf 'noyau\n' >"${ROOT_SRC}/boot/vmlinuz-linux"
printf 'initramfs\n' >"${ROOT_SRC}/boot/initramfs-linux.img"
printf 'initramfs secours\n' >"${ROOT_SRC}/boot/initramfs-linux-fallback.img"
mkdir -p -- "${ROOT_SRC}/var/lib/libvirt/images"
printf 'disque virtuel\n' >"${ROOT_SRC}/var/lib/libvirt/images/win.qcow2"
# modules du noyau et paquets Python dont le nom finit par « cache »
mkdir -p -- "${ROOT_SRC}/usr/lib/modules/7.2/kernel/drivers/md/bcache"
printf 'module\n' >"${ROOT_SRC}/usr/lib/modules/7.2/kernel/drivers/md/bcache/bcache.ko"
mkdir -p -- "${ROOT_SRC}/usr/lib/python3.13/site-packages/propcache"
printf 'paquet\n' >"${ROOT_SRC}/usr/lib/python3.13/site-packages/propcache/__init__.py"
# un vrai cache, qui doit rester écarté
mkdir -p -- "${ROOT_SRC}/var/cache/pacman/pkg"
printf 'paquet téléchargé\n' >"${ROOT_SRC}/var/cache/pacman/pkg/x.pkg"

cp -- "${BSNG_ROOT}/share/templates/exclude-system.txt" "${TS}/exclude-system.txt"
bsng config set EXCLUDE_SYSTEM "${TS}/exclude-system.txt" >/dev/null

run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup system : ${OUTPUT}"

snap=${SYSSNAPS}/$(latest_id)
# --- 1. l'initramfs est dans le snapshot ---------------------------------
assert_exists "${snap}/system/boot/initramfs-linux.img"
assert_exists "${snap}/system/boot/initramfs-linux-fallback.img"
assert_exists "${snap}/system/boot/vmlinuz-linux"
assert_contains "initramfs" "$(cat "${snap}/system/boot/initramfs-linux.img")" \
	"le contenu de l'initramfs est intact"

# --- 2. les images disque restent écartées -------------------------------
assert_missing "${snap}/system/var/lib/libvirt/images/win.qcow2"

# --- 2 bis. le motif de cache n'emporte ni module ni paquet --------------
assert_exists "${snap}/system/usr/lib/modules/7.2/kernel/drivers/md/bcache/bcache.ko"
assert_exists "${snap}/system/usr/lib/python3.13/site-packages/propcache/__init__.py"
assert_missing "${snap}/system/var/cache/pacman/pkg/x.pkg"

# --- 3. le gabarit ne réintroduit pas le motif ---------------------------
if grep -qE '^\*\.img$' "${BSNG_ROOT}/share/templates/exclude-data.txt"; then
	fail "la liste des comptes écarte encore *.img (donc un initramfs de projet)"
fi

exit 0
