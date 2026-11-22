#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : les défauts trouvés par l'audit adversarial, un par un.
#
#  1. btrfs : l'option de montage est « subvol=/@ », pas le chemin nu — sinon
#     « mount -o /@ » échoue et la fonctionnalité ne marche pas du tout ;
#  2. ordre de montage : la racine passe AVANT /boot, même si l'fstab liste
#     /boot en premier (sinon la racine recouvre /boot et il est démonté vide) ;
#  3. lien symbolique dans la cible : refus, sinon on écrit dans le vrai /boot ;
#  4. ordre UTC : au retour à l'heure d'hiver, « +0200 » se classe avant
#     « +0100 » alors qu'il est plus ancien — latest doit prendre l'instant UTC ;
#  5. prune prend le verrou : un prune concurrent d'une sauvegarde peut effacer
#     le snapshot qui vient de finir.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde de départ"
id=$(latest_id)
# meta/fstab.txt fait foi pour la restauration (c'est la copie relevée au
# backup) : écrire dans system/etc/fstab ne suffit pas.
FSTAB="${SYSSNAPS}/${id}/meta/fstab.txt"

# --- faux outils : blkid répond pour un UUID, lsblk pour un disque ---------
FAUX="${TS}/faux-bin"
mkdir -p -- "${FAUX}"
cat >"${FAUX}/blkid" <<'FAUXBLKID'
#!/usr/bin/env bash
case "$1" in
-U) [[ "$2" == aaaa-btrfs ]] && printf '/dev/fauxbtrfs\n' || exit 2 ;;
*) exit 2 ;;
esac
FAUXBLKID
cat >"${FAUX}/lsblk" <<'FAUXLSBLK'
#!/usr/bin/env bash
printf '%s\n' 'fauxbtrfs btrfs 500107862016 aaaa-btrfs /'
FAUXLSBLK
chmod +x "${FAUX}/blkid" "${FAUX}/lsblk"

# --- 1 et 2 : btrfs, et /boot avant / dans l'fstab -----------------------
mkdir -p -- "${SYSSNAPS}/${id}/meta"
printf 'UUID=aaaa-btrfs / btrfs noatime 0 0\n' >"${FSTAB}"
printf '/\t/dev/fauxbtrfs\tbtrfs\trw,relatime,subvol=/@\n' >"${SYSSNAPS}/${id}/meta/mounts.txt"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/btrfs" --mkdir --part system --layout=smart --dry-run
assert_eq "0" "${RC}" "btrfs : disposition acceptée en simulation"
assert_contains "subvol=/@" "${OUTPUT}" "l'option de montage porte subvol=, pas le chemin nu"

printf 'UUID=bbbb-boot /boot ext4 defaults 0 2\nUUID=aaaa-btrfs / btrfs subvol=/@ 0 0\n' >"${FSTAB}"
cat >"${FAUX}/blkid" <<'FAUXBLKID2'
#!/usr/bin/env bash
case "$1" in
-U)
	case "$2" in
	aaaa-btrfs) printf '/dev/fauxbtrfs\n' ;;
	bbbb-boot) printf '/dev/fauxboot\n' ;;
	*) exit 2 ;;
	esac
	;;
*) exit 2 ;;
esac
FAUXBLKID2
cat >"${FAUX}/lsblk" <<'FAUXLSBLK2'
#!/usr/bin/env bash
printf '%s\n' 'fauxbtrfs btrfs 500107862016 aaaa-btrfs /' 'fauxboot ext4 3221225472 bbbb-boot /boot'
FAUXLSBLK2
chmod +x "${FAUX}/blkid" "${FAUX}/lsblk"
printf '/\t/dev/fauxbtrfs\tbtrfs\trw,subvol=/@\n/boot\t/dev/fauxboot\text4\trw\n' >"${SYSSNAPS}/${id}/meta/mounts.txt"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/ordre" --mkdir --part system --layout=smart --dry-run
assert_eq "0" "${RC}" "deux systèmes : simulation acceptée"
# La racine doit apparaître AVANT /boot dans les montages planifiés.
# Seules les lignes de MONTAGE comptent : la grille de disposition, elle, suit
# l'ordre de l'fstab et n'a pas à être réordonnée.
ligne_root=$(grep -n 'mounting .*fauxbtrfs' <<<"${OUTPUT}" | head -1 | cut -d: -f1)
ligne_boot=$(grep -n 'mounting .*fauxboot' <<<"${OUTPUT}" | head -1 | cut -d: -f1)
if [[ -n ${ligne_root} && -n ${ligne_boot} ]] && ((ligne_root < ligne_boot)); then
	: # ordre correct
else
	fail "la racine n'est pas montée avant /boot (racine ligne ${ligne_root:-?}, /boot ligne ${ligne_boot:-?})"
fi

# --- 3 : lien symbolique dans la cible -----------------------------------
# /boot doit être une entrée de l'fstab, sinon --layout-map ne s'applique à rien.
printf 'UUID=aaaa-btrfs / btrfs subvol=/@ 0 0\nUUID=bbbb-boot /boot ext4 defaults 0 2\n' >"${FSTAB}"
mkdir -p -- "${TS}/piege"
ln -sfn /etc "${TS}/piege/boot" 2>/dev/null || true
: >"${TS}/fauxdev"
PATH="${FAUX}:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/piege" --mkdir --part system \
	--layout=smart --layout-map "/boot=${TS}/fauxdev" --force --dry-run
# Le refus doit être explicite : un code non nul sans message laisserait
# l'opérateur devant un « mounting failed » sans cause.
assert_eq "4" "${RC}" "lien symbolique dans la cible : refus (4)"
assert_contains "symlink in the restore target" "${OUTPUT}" "le refus nomme le lien"

# --- 4 : ordre UTC au retour à l'heure d'hiver ---------------------------
# Deux snapshots à la même heure locale, offsets différents : « +0200 » est
# ANTÉRIEUR à « +0100 » alors que le texte le classe après. Le lien « latest »
# est retiré pour forcer le calcul de repli, celui qui triait les identifiants.
REPO="${DEST}/$(hostname -s)/snapshots/system"
rm -f -- "${DEST}/$(hostname -s)/snapshots/system/latest"
for spec in "2027-10-31T02-30-00+0200 2027-10-31T00:30:00Z" "2027-10-31T02-30-00+0100 2027-10-31T01:30:00Z"; do
	# shellcheck disable=SC2086 # le découpage en deux champs est voulu
	set -- ${spec}
	mkdir -p -- "${REPO}/$1/system"
	printf 'SCHEMA=3\nID=%s\nSTARTED_UTC=%s\nPARTS=system\nSTATUS=ok\n' "$1" "$2" >"${REPO}/$1/manifest.env"
done
run_capture bsng restore --snapshot latest --to "${TS}/utc" --mkdir --part system --dry-run
assert_eq "0" "${RC}" "restore --snapshot latest (simulation)"
assert_contains "2027-10-31T02-30-00+0100" "${OUTPUT}" "latest suit l'instant UTC, pas le texte de l'identifiant"
if grep -q "2027-10-31T02-30-00+0200" <<<"${OUTPUT}"; then
	fail "latest a désigné le snapshot antérieur (tri lexicographique)"
fi

# --- 5 : prune prend le verrou -------------------------------------------
# Un détenteur réaliste : il tient RÉELLEMENT le flock ET laisse son empreinte,
# comme le fait _dest_lock_local. Un simple fichier d'empreinte sans flock ne
# prouve rien (l'outil prendrait le verrou, à juste titre), et un flock sans
# empreinte ressemble à un détenteur mort qu'il reprend, à raison aussi.
verrou="${DEST}/.backupsystem/lock"
mkdir -p -- "$(dirname -- "${verrou}")"
(
	exec 9>>"${verrou}"
	flock -n 9 || exit 0
	printf 'pid=%s host=%s started=%s\n' "$$" "$(hostname)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"${verrou}"
	sleep 20
) &
detenteur=$!
sleep 1

run_capture bsng prune --keep-system-last 1 --yes
assert_eq "8" "${RC}" "prune avec un verrou tenu par un run vivant => 8"
assert_contains "already running" "${OUTPUT}" "le refus dit qu'un run tourne"
kill "${detenteur}" 2>/dev/null || true
wait "${detenteur}" 2>/dev/null || true

printf 'audit : ok\n'
