#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 134 — l'UUID d'un export peut disparaître sans que le dépôt change.
#
# Cas mesuré : une identité enregistrée à une époque où le chemin désignait un
# système de fichiers avec UUID (91e4388f…), et aujourd'hui le même export NFS,
# reconnu par son device, sans UUID. Le contrôle annonçait « recorded …, found
# none » — un dépôt intact déclaré changé de disque.
#
# La règle éprouvée : sur un système de fichiers RÉSEAU, un UUID disparu avec le
# MÊME device est un avertissement (la vue a changé, `init --reinit` rafraîchit) ;
# sur un disque local, l'absence d'UUID reste un refus — un disque local qu'on ne
# reconnaît plus n'est pas le même disque.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

stub="${TS}/uuidstub"
mkdir -p -- "${stub}"
cat >"${stub}/findmnt" <<'F'
#!/usr/bin/env bash
# Tout chemin non-racine est décrit par l'export ; FAKE_UUID vide = pas d'UUID.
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
	for c in ${field//,/ }; do
		case ${c} in
		TARGET) printf '/mnt/nas\n' ;;
		UUID) printf '%s\n' "${FAKE_UUID:-}" ;;
		SOURCE) printf '%s\n' "${FAKE_DEV:-nas.lan:/data}" ;;
		FSTYPE) printf '%s\n' "${FAKE_TYPE:-nfs4}" ;;
		esac
	done
	exit 0
fi
exec /usr/bin/findmnt "${orig[@]}"
F
chmod +x -- "${stub}/findmnt"
export PATH="${stub}:${PATH}"
export FAKE_VIEW=1

# --- 1. export NFS : UUID disparu, device identique ------------------------
FAKE_UUID="91e4388f-51a8-49d1-890b-ea4ce09af248"
export FAKE_UUID
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init avec un export qui expose un UUID : ${OUTPUT}"

unset FAKE_UUID # même export, mais le client ne voit plus d'UUID
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "sauvegarde avec un UUID enregistré et aucun UUID vu : ${OUTPUT}"
assert_contains "no longer reports a UUID" "${OUTPUT}" "l'écart est nommé"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est écrit"

# --- 2. disque local : l'absence d'UUID reste un refus ---------------------
FAKE_UUID=""
FAKE_DEV="/dev/sdb1"
FAKE_TYPE="ext4"
export FAKE_UUID FAKE_DEV FAKE_TYPE
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
FAKE_UUID="11111111-2222-3333-4444-555555555555"
export FAKE_UUID
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init sur un disque local avec UUID : ${OUTPUT}"
FAKE_UUID=""
export FAKE_UUID
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "disque local sans UUID : refusé (${RC})"
assert_contains "no longer provides a UUID" "${OUTPUT}" "le refus local nomme la cause"


# --- 3. deux machines, deux vues du même dépôt -----------------------------
# Le cas réel : `init` fait en ssh enregistre le disque DU SERVEUR (/dev/sdb1
# avec son UUID). La seconde machine atteint le même dépôt en NFS : le client
# ne voit qu'un export, sans UUID. Ce ne sont pas deux disques mais deux vues.
#
# On simule la seconde machine : une autre étiquette d'hôte, et un dépôt dont
# l'identité dit qu'il a été créé ailleurs.
FAKE_UUID="91e4388f-51a8-49d1-890b-ea4ce09af248"
FAKE_DEV="/dev/sdb1"
FAKE_TYPE="ext4"
export FAKE_UUID FAKE_DEV FAKE_TYPE
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init enregistrant la vue du serveur : ${OUTPUT}"
assert_exists "$(find "${DEST}/.backupsystem/views" -name '*.json' 2>/dev/null | head -1)" \
	"la vue de la machine est enregistrée"

# L'identité appartient à une AUTRE machine que celle qui va écrire maintenant.
sed -i 's/"hostname": "[^"]*"/"hostname": "portable-ailleurs"/' "${DEST}/.backupsystem/identity.json"
bsng --no-color config set HOST_LABEL "homealain" >/dev/null 2>&1

FAKE_UUID=""
FAKE_DEV="192.168.50.85:/media/diskush/data"
FAKE_TYPE="nfs4"
export FAKE_UUID FAKE_DEV FAKE_TYPE
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "première visite de cette machine, en NFS : ${OUTPUT}"
assert_contains "first run from 'homealain'" "${OUTPUT}" "la première visite est nommée"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est écrit"
assert_exists "${DEST}/.backupsystem/views/homealain.json" "la vue de la seconde machine est enregistrée"

# --- 4. ensuite c'est STRICT : la même machine, un autre export ------------
FAKE_DEV="192.168.50.85:/media/autre-export"
export FAKE_DEV
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "vue déjà connue, export différent : refus (${RC})"
assert_contains "wrong filesystem" "${OUTPUT}" "le refus dit lequel"

exit 0
