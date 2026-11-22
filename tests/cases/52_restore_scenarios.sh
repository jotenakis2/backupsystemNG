#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : tous les scénarios de restauration que la disposition peut rencontrer.
#
# - btrfs : la racine est un SOUS-VOLUME (subvol=@), elle doit être montée — le
#   code la sautait — et les options viennent du montage RÉEL (meta/mounts.txt),
#   pas de l'fstab qui dit l'intention ;
# - partition recréée : UUID inconnu, mais même type et taille comparable
#   (meta/disks-size.txt) ⇒ proposition, et réécriture de l'fstab de la
#   destination, annoncée ;
# - conteneur LUKS non ouvert : refus qui nomme le remède (cryptsetup) ;
# - restauration en place : rien à monter, et le dire ;
# - espace insuffisant : refus net avant d'écrire.
#
# Tout passe par --dry-run : la décision et les messages sont éprouvés sans être
# root et sans toucher au disque.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde de départ"
id=$(latest_id)
# meta/fstab.txt fait foi : c'est la copie relevée à la sauvegarde, et la
# restauration la lit avant le fichier restauré lui-même.
FSTAB="${SYSSNAPS}/${id}/meta/fstab.txt"
SIZES="${SYSSNAPS}/${id}/meta/disks-size.txt"
mkdir -p -- "${SYSSNAPS}/${id}/meta"

# --- faux outils : ce que la machine verrait d'un disque réinstallé --------
FAUX="${TS}/faux-bin"
mkdir -p -- "${FAUX}"
cat >"${FAUX}/blkid" <<'FAUXBLKID'
#!/usr/bin/env bash
# -U <uuid>              → périphérique portant cet UUID
# -s UUID -o value <dev> → UUID du périphérique
case "$1" in
-U)
	case "$2" in
	aaaa-btrfs) printf '/dev/fauxbtrfs\n' ;;
	2222-bbbb) exit 2 ;; # UUID d'origine : n'existe plus
	*) exit 2 ;;
	esac
	;;
-s)
	[[ "$2" == "UUID" ]] || exit 2
	case "${!#}" in
	/dev/fauxboot) printf 'neuf-uuid-9999\n' ;;
	*) exit 2 ;;
	esac
	;;
*) exit 2 ;;
esac
FAUXBLKID
cat >"${FAUX}/lsblk" <<'FAUXLSBLK'
#!/usr/bin/env bash
# NAME FSTYPE SIZE UUID MOUNTPOINT
printf '%s\n' \
	'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' \
	'fauxboot ext4 3221225472 neuf-uuid-9999 '
FAUXLSBLK
chmod +x "${FAUX}/blkid" "${FAUX}/lsblk"

# --- fstab btrfs : la racine est un sous-volume --------------------------
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs /      btrfs defaults 0 0
UUID=aaaa-btrfs /home  btrfs defaults 0 0
EOF
# Le montage RÉEL portait les subvol : c'est lui qui fait foi.
cat >"${SYSSNAPS}/${id}/meta/mounts.txt" <<'EOF'
/	/dev/fauxbtrfs	btrfs	rw,relatime,subvol=/@
/home	/dev/fauxbtrfs	btrfs	rw,relatime,subvol=/@home
EOF

PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/bt" --mkdir --part system --layout=smart --dry-run
assert_eq "0" "${RC}" "btrfs : décision acceptée (dry-run)"
assert_contains "subvolume /@" "${OUTPUT}" "la racine btrfs est reconnue comme sous-volume"
assert_contains "(subvol=/@home)" "${OUTPUT}" "le sous-volume de /home est monté avec subvol="
if grep -q '^.*/ (btrfs).*introuvable' <<<"${OUTPUT}"; then
	fail "la racine btrfs a été sautée"
fi

# --- partition recréée : même type, taille comparable, UUID neuf ---------
# /boot : UUID d'origine disparu, une partition ext4 de 1 Gio existe.
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
UUID=2222-bbbb /boot ext4 defaults 0 2
EOF
# taille relevée à la sauvegarde pour /boot : 1 Gio


PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/recree" --mkdir --part system --layout=smart --dry-run
assert_eq "0" "${RC}" "partition recréée : acceptée"
assert_contains "recognized by its capacity" "${OUTPUT}" "la reconnaissance par capacité est dite"
assert_contains "2222-bbbb → UUID=neuf-uuid-9999" "${OUTPUT}" "la réécriture d'fstab est annoncée avec le nouvel UUID"

# --- planchers par point de montage --------------------------------------
# /boot exige 2 Gio quel que soit le contenu réel (noyaux à venir) ; un ESP sur
# /boot/efi se contente de 250 Mio. Une partition plus petite que celle
# d'origine convient dès qu'elle dépasse le plancher.
mkdir -p -- "${SYSSNAPS}/${id}/system/boot"
printf 'donnees\n' >"${SYSSNAPS}/${id}/system/boot/marqueur.txt"

cat >"${FAUX}/lsblk" <<'FAUXLSBLK3'
#!/usr/bin/env bash
printf '%s\n' \
	'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' \
	'petitboot ext4 134217728 neuf-uuid-7777 '
FAUXLSBLK3
chmod +x "${FAUX}/lsblk"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/petit" --mkdir --part system --layout=smart --dry-run
assert_eq "4" "${RC}" "/boot de 128 Mio : refusé (plancher 2 Gio)"
assert_contains "2.0 GiB" "${OUTPUT}" "le plancher de /boot est nommé"

cat >"${FAUX}/lsblk" <<'FAUXLSBLK5'
#!/usr/bin/env bash
printf '%s\n' \
	'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' \
	'grosboot ext4 3221225472 neuf-uuid-5555 '
FAUXLSBLK5
chmod +x "${FAUX}/lsblk"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/gros" --mkdir --part system --layout=smart --dry-run
assert_eq "0" "${RC}" "/boot de 3 Gio : accepté"

# ESP sur /boot/efi : 250 Mio suffisent.
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
UUID=2222-bbbb /boot/efi vfat umask=0077 0 2
EOF
cat >"${FAUX}/lsblk" <<'FAUXLSBLK6'
#!/usr/bin/env bash
printf '%s\n' \
	'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' \
	'esp vfat 268435456 neuf-uuid-4444 '
FAUXLSBLK6
chmod +x "${FAUX}/lsblk"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/esp" --mkdir --part system --layout=smart --dry-run
assert_eq "0" "${RC}" "ESP de 256 Mio sur /boot/efi : accepté"

cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
UUID=2222-bbbb /boot ext4 defaults 0 2
EOF

# --- espèce ambiguë : deux partitions qui conviennent -> refus -----------
cat >"${FAUX}/lsblk" <<'FAUXLSBLK2'
#!/usr/bin/env bash
printf '%s\n' \
	'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' \
	'disqueA2 ext4 3221225472 aaa-1111 ' \
	'disqueB2 ext4 3221225472 bbb-2222 '
FAUXLSBLK2
chmod +x "${FAUX}/lsblk"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/ambigu" --mkdir --part system --layout=smart --dry-run
assert_eq "4" "${RC}" "deux candidats : refus (4)"
assert_contains "several partitions match" "${OUTPUT}" "l'ambiguïté est nommée"
if grep -q "disqueA2" <<<"${OUTPUT}" && ! grep -q "disqueB2" <<<"${OUTPUT}"; then
	fail "un candidat a été choisi sans le dire"
fi

# --- conteneur LUKS fermé : refus qui nomme le remède -------------------
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
/dev/mapper/cryptdata /home ext4 defaults 0 2
EOF
rm -f -- "${SIZES}"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/luks" --mkdir --part system --layout=smart --dry-run
assert_eq "4" "${RC}" "conteneur fermé : refus (4)"
assert_contains "cryptsetup" "${OUTPUT}" "le remède est nommé (cryptsetup / vgchange)"

# --- restauration en place : rien à monter ------------------------------
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
UUID=aaaa-btrfs /home btrfs defaults 0 0
EOF
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to / --in-place --part system --dry-run
assert_eq "0" "${RC}" "in-place : succès (dry-run)"
assert_contains "already that of the running system" "${OUTPUT}" "l'outil explique pourquoi il ne monte rien"

# --- pile d'origine : LVM et LUKS sont annoncés avant la restauration ----
cat >"${SYSSNAPS}/${id}/meta/storage.txt" <<'EOF'
sda disk  1000204886016
sda1 part vfat 536870912 /boot/efi
sda2 part crypto_LUKS 999653638144
cryptroot crypt LVM2_member 999653474304
vg0-root lvm btrfs 500000000000 /
vg0-home lvm btrfs 400000000000 /home
EOF
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
EOF
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/luks2" --mkdir --part system --layout=flat --dry-run
assert_eq "0" "${RC}" "pile LUKS : la restauration reste possible (flat)"
assert_contains "LUKS" "${OUTPUT}" "le conteneur chiffré est nommé"
assert_contains "luksFormat" "${OUTPUT}" "le geste à faire est nommé"
assert_contains "LUKS header is not in the backup" "${OUTPUT}" "la limite est dite"

# LVM sans chiffrement : le message parle des volumes, pas de LUKS.
cat >"${SYSSNAPS}/${id}/meta/storage.txt" <<'EOF'
sda disk  1000204886016
sda2 part LVM2_member 999653638144
vg0-root lvm btrfs 500000000000 /
EOF
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/lvm" --mkdir --part system --layout=flat --dry-run
assert_contains "vgcreate" "${OUTPUT}" "LVM : le geste (créer les volumes) est nommé"
if grep -q "luksFormat" <<<"${OUTPUT}"; then
	fail "LVM sans chiffrement a été annoncé comme LUKS"
fi

# --- pile simple : aucune alerte ----------------------------------------
cat >"${SYSSNAPS}/${id}/meta/storage.txt" <<'EOF'
sda disk  1000204886016
sda1 part btrfs 999653638144 /
EOF
run_capture bsng restore --snapshot "${id}" --to "${TS}/simple2" --mkdir --part system --layout=flat --dry-run
assert_contains "simple partitions" "${OUTPUT}" "une pile simple est dite comme telle"

printf 'scenarios : ok\n'
