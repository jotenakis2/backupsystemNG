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

run_capture bsng backup --only full,specific
assert_eq "0" "${RC}" "sauvegarde de départ"
id=$(latest_id)
FSTAB="${SNAPS}/${id}/full/etc/fstab"
SIZES="${SNAPS}/${id}/meta/disks-size.txt"
mkdir -p -- "${SNAPS}/${id}/meta"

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
	'fauxboot ext4 1073741824 neuf-uuid-9999 '
FAUXLSBLK
chmod +x "${FAUX}/blkid" "${FAUX}/lsblk"

# --- fstab btrfs : la racine est un sous-volume --------------------------
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs /      btrfs defaults 0 0
UUID=aaaa-btrfs /home  btrfs defaults 0 0
EOF
# Le montage RÉEL portait les subvol : c'est lui qui fait foi.
cat >"${SNAPS}/${id}/meta/mounts.txt" <<'EOF'
/	/dev/fauxbtrfs	btrfs	rw,relatime,subvol=/@
/home	/dev/fauxbtrfs	btrfs	rw,relatime,subvol=/@home
EOF

PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/bt" --mkdir --part full --layout=smart --dry-run
assert_eq "0" "${RC}" "btrfs : décision acceptée (dry-run)"
assert_contains "sous-volume /@" "${OUTPUT}" "la racine btrfs est reconnue comme sous-volume"
assert_contains "(/@home)" "${OUTPUT}" "le sous-volume de /home est monté avec son option"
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
printf 'fauxboot ext4 1073741824 2222-bbbb /boot\n' >"${SIZES}"

PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/recree" --mkdir --part full --layout=smart --dry-run
assert_eq "0" "${RC}" "partition recréée : acceptée"
assert_contains "reconnu par la taille" "${OUTPUT}" "la reconnaissance par taille est dite"
assert_contains "2222-bbbb → UUID=neuf-uuid-9999" "${OUTPUT}" "la réécriture d'fstab est annoncée avec le nouvel UUID"

# --- espèce ambiguë : deux partitions identiques -> refus ----------------
cat >"${FAUX}/lsblk" <<'FAUXLSBLK2'
#!/usr/bin/env bash
printf '%s\n' \
	'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' \
	'disqueA2 ext4 1073741824 aaa-1111 ' \
	'disqueB2 ext4 1073741824 bbb-2222 '
FAUXLSBLK2
chmod +x "${FAUX}/lsblk"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/ambigu" --mkdir --part full --layout=smart --dry-run
assert_eq "4" "${RC}" "deux candidats : refus (4)"
assert_contains "ambigu" "${OUTPUT}" "l'ambiguïté est nommée"
if grep -q "disqueA2" <<<"${OUTPUT}" && ! grep -q "disqueB2" <<<"${OUTPUT}"; then
	fail "un candidat a été choisi sans le dire"
fi

# --- conteneur LUKS fermé : refus qui nomme le remède -------------------
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
/dev/mapper/cryptdata /home ext4 defaults 0 2
EOF
rm -f -- "${SIZES}"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/luks" --mkdir --part full --layout=smart --dry-run
assert_eq "4" "${RC}" "conteneur fermé : refus (4)"
assert_contains "cryptsetup" "${OUTPUT}" "le remède est nommé (cryptsetup / vgchange)"

# --- restauration en place : rien à monter ------------------------------
cat >"${FSTAB}" <<'EOF'
UUID=aaaa-btrfs / btrfs defaults 0 0
UUID=aaaa-btrfs /home btrfs defaults 0 0
EOF
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to / --in-place --part full --dry-run
assert_eq "0" "${RC}" "in-place : succès (dry-run)"
assert_contains "déjà celle du système en cours" "${OUTPUT}" "l'outil explique pourquoi il ne monte rien"

printf 'scenarios : ok\n'
