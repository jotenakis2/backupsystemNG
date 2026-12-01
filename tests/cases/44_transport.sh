#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck disable=SC2310 # prédicats testés dans une condition : set -e n'a pas de prise sur leurs corps
# shellcheck source=../lib.sh
#
# Cas : le transport déclaré décide de ce qu'on exige, et une valeur héritée est
# convertie une seule fois.
#
# Le piège que ce cas verrouille : un `local` qui acceptait indifféremment un
# disque branché et un montage réseau. Sur un NAS absent, la destination reste
# un répertoire vide du disque racine — le dépôt paraîtrait sain, il serait sur
# le mauvais disque. Le mode `mountpoint` existe pour refuser ce cas AVANT
# toute écriture.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. transport local : un dossier non monté est acceptable ----------------
run_capture bsng backup --only data
assert_eq "0" "${RC}" "transport local : sauvegarde acceptée sur un dossier simple"
avant=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)

# --- 2. le même dépôt déclaré « mountpoint » est refusé ---------------------
bsng config set DEST_TRANSPORT mountpoint >/dev/null
run_capture bsng backup --only data
assert_eq "4" "${RC}" "transport mountpoint sans montage => code 4"
assert_contains "no volume is mounted at" "${OUTPUT}" "message qui nomme la cause"
apres=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
assert_eq "${avant}" "${apres}" "aucun snapshot créé par le run refusé"
bsng config set DEST_TRANSPORT local >/dev/null

# Le refus vaut pour toutes les commandes qui lisent le dépôt, pas seulement
# pour la sauvegarde : `list` passe par la même vérification d'identité.
bsng config set DEST_TRANSPORT mountpoint >/dev/null
run_capture bsng list
assert_eq "4" "${RC}" "transport mountpoint : list refusé aussi"
bsng config set DEST_TRANSPORT local >/dev/null

# --- 2a. --transport à la ligne de commande ne se migre pas -----------------
# « local » hérité d'un fichier est converti en mountpoint quand la destination
# est (ou sera) un volume. Un choix EXPLICITE, lui, doit gagner : la migration
# s'appliquait aussi à lui, et `init --transport local` finissait converti puis
# refusé par la vérification du montage — l'option semblait ignorée.
explicit="${TS}/explicit.conf"
run_capture bsng init --config "${explicit}" --destination "${TS}/choisi" --transport local
assert_eq "0" "${RC}" "init --transport local : ${OUTPUT}"
assert_contains 'DEST_TRANSPORT="local"' "$(cat "${explicit}")" "le transport demandé est écrit tel quel"
if [[ ${OUTPUT} == *"converted to mountpoint"* ]]; then
	fail "le transport explicite a été migré : ${OUTPUT}"
fi
ok "le transport explicite n'est pas migré"

# --- 2b. le dépôt peut vivre DANS le volume, pas seulement AU point de montage -
# /media/NAS est le volume, /media/NAS/backup est le dépôt. Exiger que la
# destination SOIT le point de montage obligeait à passer en « local », donc à
# abandonner la garantie. La règle éprouvée ici est celle du code, isolée : un
# faux findmnt dit quel volume contient le chemin.
stub="${TS}/mountstub"
mkdir -p -- "${stub}"
cat >"${stub}/findmnt" <<'F'
#!/usr/bin/env bash
# Ne répond que pour --target/-T ; tout le reste va au vrai findmnt.
target=""
while (($#)); do
	case $1 in
	--target | -T) target=$2 ; shift 2 ;;
	*) shift ;;
	esac
done
if [[ -n ${target} ]]; then
	# La racine répond toujours pareil : c'est elle, la référence. Le chemin
	# éprouvé, lui, reçoit ce que le cas a décidé.
	if [[ ${target} == "/" ]]; then
		printf '/ /dev/root RACINE-UUID\n'
	else
		printf '%s %s %s\n' "${FAKE_TARGET:-/}" "${FAKE_SOURCE:-/dev/root}" "${FAKE_UUID:-}"
	fi
	exit 0
fi
exec /usr/bin/findmnt "$@"
F
chmod +x -- "${stub}/findmnt"
rule="${TS}/mount-rule.sh"
cat >"${rule}" <<'H'
source "${BSNG_ROOT}/lib/util.sh"
source "${BSNG_ROOT}/lib/ui.sh"
source "${BSNG_ROOT}/lib/core.sh"
source "${BSNG_ROOT}/lib/dest.sh"
declare -A CFG=([DEST_TRANSPORT]=mountpoint [LOG_GROUP]="")
dest_expect_mounted "$1"
H
accepte() { # $1=chemin $2=point de montage $3=source $4=uuid
	FAKE_TARGET=$2 FAKE_SOURCE=$3 FAKE_UUID=$4 PATH="${stub}:${PATH}" BSNG_ROOT="${BSNG_ROOT}" \
		bash "${rule}" "$1" >/dev/null 2>&1
}
# Le volume du NAS : autre système de fichiers, donc accepté même si le dépôt
# est un sous-dossier.
if accepte "/media/NAS/backup" "/media/NAS" "nas.lan:/data" ""; then
	ok "destination dans un volume monté : acceptée"
else
	fail "destination dans un volume monté refusée"
fi
# Aucun volume au-dessus : le chemin est sur la racine.
if accepte "/mnt/disque/backup" "/" "/dev/root" ""; then
	fail "destination sur la racine acceptée"
else
	ok "destination sans volume au-dessus : refusée"
fi
# /home est un point de montage (sous-volume btrfs) ET le même disque que / :
# c'est l'UUID qui doit trancher, pas le nom de la source.
if accepte "/home/x/backup" "/home" "/dev/mapper/root[/@home]" "RACINE-UUID"; then
	fail "sous-volume du même disque accepté"
else
	ok "point de montage du même disque : refusé"
fi

# --- 3. migration : « local » sur un point de montage devient « mountpoint » -
# On ne peut pas monter dans le bac à sable : la sonde « mountpoint » est
# remplacée par une fonction exportée. On éprouve la décision, pas la topologie.
mig=${TS}/migration.conf
printf 'DESTINATION="%s"\nDEST_TRANSPORT="local"\nMIN_FREE="1M"\nEMAIL=""\n' "${DEST}" >"${mig}"

mountpoint() { return 0; }
export -f mountpoint
# « config show » ne migre plus (c'est une lecture) : on passe par une commande
# qui écrit, comme le ferait un run.
run_capture "${BSNG_BIN}" --no-color --config "${mig}" config set EMAIL ""
unset -f mountpoint
assert_eq "0" "${RC}" "config set avec la sonde simulée : ${OUTPUT}"
assert_contains "converted to mountpoint" "${OUTPUT}" "la migration se signale"
assert_contains "$(printf 'DEST_TRANSPORT="mountpoint"')" "$(cat -- "${mig}")" \
	"valeur réécrite dans le fichier"
run_capture "${BSNG_BIN}" --no-color --config "${mig}" config get DEST_TRANSPORT
assert_eq "mountpoint" "${OUTPUT}" "la valeur effective est mountpoint"

exit 0
