#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 131 — deux machines, un dépôt NFS, deux points de montage.
#
# L'identité du dépôt enregistrait le point de montage LOCAL comme s'il était une
# propriété du dépôt. Sur un export réseau il ne l'est pas : /mnt/nas chez l'un
# et /media/NAS chez l'autre désignent le même export, et la seconde machine était
# refusée sur « wrong mount point … expected /mnt/nas, found /media/NAS ».
#
# La règle éprouvée ici : sur un export réseau, c'est le device (l'export) qui
# tranche et le montage est libre ; sur un système de fichiers LOCAL, le montage
# reste contrôlé — un disque qu'on retrouve ailleurs veut dire qu'on regarde
# autre chose.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

stub="${TS}/nfsstub"
mkdir -p -- "${stub}"
cat >"${stub}/findmnt" <<'F'
#!/usr/bin/env bash
# Décrit l'export pour tout chemin sauf / ; la racine reste le vrai outil.
orig=("$@")
field="" target=""
while (($#)); do
	case $1 in
	-o | -no | -on | --output) field=$2 ; shift 2 ;;
	-T | --target) target=$2 ; shift 2 ;;
	*) shift ;;
	esac
done
if [[ -n ${target} && ${target} != "/" && -n ${FAKE_VIEW:-} ]]; then
	out=""
	IFS=',' read -r -a cols <<<"${field}"
	for c in "${cols[@]}"; do
		case ${c} in
		TARGET) v="${FAKE_MOUNT}" ;;
		UUID) v="" ;;
		SOURCE) v="${FAKE_EXPORT}" ;;
		FSTYPE) v="${FAKE_FSTYPE}" ;;
		*) v="" ;;
		esac
		out+="${out:+ }${v}"
	done
	printf '%s\n' "${out}"
	exit 0
fi
exec /usr/bin/findmnt "${orig[@]}"
F
chmod +x -- "${stub}/findmnt"
export PATH="${stub}:${PATH}"
export FAKE_VIEW=1

vue() { # $1 montage, $2 export, $3 type
	FAKE_MOUNT=$1 FAKE_EXPORT=$2 FAKE_FSTYPE=$3
	export FAKE_MOUNT FAKE_EXPORT FAKE_FSTYPE
}

# --- 1. la machine 1 initialise le dépôt -----------------------------------
vue "/mnt/nas" "nas.lan:/data" "nfs4"
rm -rf -- "${DEST:?}/.backupsystem"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init depuis la machine 1 : ${OUTPUT}"
cp -- "${DEST}/.backupsystem/identity.json" "${TS}/identite.json"

# --- 2. la machine 2 monte le MÊME export ailleurs -------------------------
vue "/media/NAS" "nas.lan:/data" "nfs4"
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "sauvegarde depuis la machine 2 (même export, autre chemin) : ${OUTPUT}"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est bien écrit"

# L'identité n'a pas été réécrite par cette machine : le dépôt reste celui de la
# machine 1, ce qui est le contrat (une seule initialisation, où qu'on soit).
assert_eq "$(sha256sum <"${TS}/identite.json")" "$(sha256sum <"${DEST}/.backupsystem/identity.json")" \
	"l'identité du dépôt n'est pas modifiée par un second client"

# --- 3. doctor voit la même chose -----------------------------------------
run_capture bsng --no-color doctor
assert_contains "same export as recorded on /mnt/nas" "${OUTPUT}" "doctor nomme l'export commun"
if [[ ${OUTPUT} == *"recorded nas.lan:/data on /mnt/nas, found"* ]]; then
	fail "doctor signale encore un défaut de montage pour le même export"
fi
ok "doctor : même export, montage différent, rien à signaler"

# --- 4. un disque LOCAL, lui, reste contrôlé ------------------------------
# Même chemin de code, mais ext4 : le montage fait partie de l'identité, et le
# retrouver ailleurs doit être refusé. Sans ce cas, on aurait seulement
# supprimé le contrôle.
vue "/mnt/nas" "/dev/sdb1" "ext4"
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init sur un disque local : ${OUTPUT}"
vue "/media/NAS" "/dev/sdb1" "ext4"
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "disque local monté ailleurs : refusé (${RC})"
assert_contains "wrong mount point" "${OUTPUT}" "le refus dit lequel"

exit 0
