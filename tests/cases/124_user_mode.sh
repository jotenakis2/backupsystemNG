#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : le mode --user, de bout en bout et sans root.
#
# Le mode n'est pas « backup sans sudo » : c'est un mode nommé, avec cinq
# conditions vérifiées avant la première écriture, un dépôt marqué pour de bon,
# et une seule famille. Ce cas les éprouve une par une, puis sauvegarde un home
# factice et vérifie ce que le dépôt contient.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Pas de sandbox_init : il initialise un dépôt SYSTÈME, que le mode refuse — et
# c'est précisément l'un des refus à prouver.
home=${TS}/home/alice
mkdir -p -- "${home}/docs" "${home}/.cache"
printf 'notes\n' >"${home}/notes.txt"
printf 'doc\n' >"${home}/docs/a.txt"
printf 'cache\n' >"${home}/.cache/junk.bin"

export BSNG_TEST_HOME=${home}
export XDG_CONFIG_HOME=${TS}/xdg
center=${XDG_CONFIG_HOME}/backupsystemNG
dest=${TS}/repo
mkdir -p -- "${dest}"

# Le produit, en mode --user. `--config` n'est pas nécessaire après l'init :
# le centre est calculé depuis XDG_CONFIG_HOME.
ub() { "${BSNG_BIN}" --no-color --user "$@"; }

# --- 1. init --user : centre, marque, et racine de données ------------------
run_capture ub init --destination "${dest}" --transport local
assert_eq "0" "${RC}" "init --user réussit sans root — ${OUTPUT}"
CONF=${center}/backupsystemNG.conf
export CONF
assert_exists "${CONF}"
config=$(cat -- "${CONF}")
assert_contains "DATA_ROOT=\"${home}\"" "${config}" "DATA_ROOT est le home du compte"
assert_contains 'LOG_GROUP=""' "${config}" "aucun groupe de journaux (le compte n'en crée pas)"
# Le gabarit du compte ne nomme que ce qu'il peut tenir : ni famille système, ni
# rétention système, ni unités système, ni restauration système. Une clé présente
# dans le fichier est une promesse qu'on ne tiendra pas.
for key in BACKUP_SYSTEM RSYNC_ARGS_SYSTEM KEEP_SYSTEM_LAST KEEP_SYSTEM_DAILY \
	KEEP_SYSTEM_WEEKLY KEEP_SYSTEM_MONTHLY SCHEDULE_SYSTEM_CALENDAR \
	PRUNE_SYSTEM_CALENDAR RESTORE_DIR_SYSTEM SELINUX_RELABEL EXCLUDE_SYSTEM \
	ARCHIVE_CALENDAR; do
	if grep -qE "^${key}=" -- "${CONF}"; then
		fail "la configuration du compte porte ${key} : ${CONF}"
	fi
done
assert_missing "${center}/exclude-system.txt"
identity=${dest}/.backupsystem/identity.json
assert_exists "${identity}"
mark=$(cat -- "${identity}")
assert_contains '"mode": "user"' "${mark}" "le dépôt est marqué user"
assert_contains '"owner_uid": "'"$(id -u)"'"' "${mark}" "le propriétaire est enregistré"

# --- 2. backup --user : une famille, la bonne ------------------------------
run_capture ub backup
assert_eq "0" "${RC}" "backup --user réussit — ${OUTPUT}"
# L'étiquette est celle qu'a écrite init ; la reconstruire depuis `uname -n`
# demande le même nettoyage à l'identique, et un underscore de trop suffit à
# chercher dans un répertoire qui n'existe pas.
host_label=$(sed -n 's/.*"host_label": "\([^"]*\)".*/\1/p' -- "${identity}")
snap_data=${dest}/${host_label}/snapshots/data
newest=$(find "${snap_data}" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)
assert_exists "${newest}/manifest.env"
assert_exists "${newest}/data/notes.txt"
assert_exists "${newest}/meta/summary.env"
assert_contains "COLLECTED=ok" "$(cat -- "${newest}/meta/summary.env")" "les métadonnées data sont complètes"
# Tout snapshot du compte porte le tag USERDATA : il se reconnaît dans `list`,
# dans une archive ou sur le serveur, sans ouvrir le manifeste ni se fier au nom
# de l'hôte.
case ${newest##*/} in
*USERDATA) ;;
*) fail "l'id du snapshot --user ne porte pas USERDATA : ${newest##*/}" ;;
esac
assert_contains "USERDATA" "${OUTPUT}" "l'id annoncé par le run porte USERDATA"

# Le tag demandé reste possible, et USERDATA vient en QUEUE : un `*USERDATA` de
# script marche quel que soit le tag — c'est une composition, pas un
# remplacement.
run_capture ub backup --tag vacances
assert_eq "0" "${RC}" "backup --user --tag réussit — ${OUTPUT}"
tagged=$(printf '%s\n' "${OUTPUT}" |
	grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9-]+\+[0-9]{4}-vacances-USERDATA' | head -1)
if [[ -z ${tagged} ]]; then
	fail "le tag demandé n'est pas composé avec USERDATA — ${OUTPUT}"
fi
assert_is_dir "${snap_data}/${tagged}"
# Le mode d'emploi du snapshot est celui du MODE : un dépôt de compte ne remet
# pas un document qui raconte la reconstruction d'une machine sans prévenir.
doc_fr=$(cat -- "${newest}/RESTORE-fr.md")
assert_contains "dépôt de compte" "${doc_fr}" "le mode d'emploi parle du mode --user"
assert_contains "rsync -aHAX --no-owner --no-group" "${doc_fr}" "la voie sans l'outil est exacte"
if [[ ${doc_fr} == *"<!--"* ]]; then
	fail "marqueur de gabarit laissé dans RESTORE-fr.md"
fi
# Et il ne raconte QUE ce que ce snapshot permet : pas de stockage à recréer, pas
# de chargeur, pas de « avant de démarrer ». La phrase qui renvoyait au « reste
# du document » (une doc de machine entière) n'a plus lieu d'être : les sections
# système ne sont plus rendues du tout.
doc_en=$(cat -- "${newest}/RESTORE.md")
for interdit in "Rebuild the storage" "Before you boot" "grub-install" \
	"mkinitcpio" "chroot" "The rest of this document"; do
	case ${doc_en} in
	*"${interdit}"*) fail "RESTORE.md d'un snapshot --user parle de « ${interdit} »" ;;
	*) : ;;
	esac
done
for interdit in "Recrée le stockage" "Avant de démarrer" "grub-install" \
	"mkinitcpio" "chroot" "Le reste du document"; do
	case ${doc_fr} in
	*"${interdit}"*) fail "RESTORE-fr.md d'un snapshot --user parle de « ${interdit} »" ;;
	*) : ;;
	esac
done
assert_contains "backupsystem --user restore" "${doc_en}" "la voie avec l'outil est celle du mode (en)"
assert_contains "backupsystem --user restore" "${doc_fr}" "la voie avec l'outil est celle du mode (fr)"
# Le statut est TOUJOURS dit, à l'écran comme dans le journal livré : un run
# propre qui ne disait rien laissait déduire le succès de l'absence d'échecs.
if ! grep -qE '^ +status +success$' <<<"${OUTPUT}"; then
	fail "le résumé ne porte pas « status success » : ${OUTPUT}"
fi
assert_contains "status=success" "$(tail -n 1 -- "${newest}/logs/backup.log")" \
	"le journal livré se termine par le statut"
# Le journal annonce la famille écrite : un run --user ne doit jamais dire system.
assert_contains "data" "${OUTPUT}" "le bilan nomme la famille data"
if [[ ${OUTPUT} == *"system backup"* ]]; then
	fail "un run --user a écrit une famille system : ${OUTPUT}"
fi
# Rien n'a été écrit en root, et le compte est bien le propriétaire du snapshot.
assert_eq "$(id -u)" "$(stat -c '%u' "${newest}")" "le snapshot appartient au compte"

# --- 3. list --user : la lecture marche aussi ------------------------------
run_capture ub list
assert_eq "0" "${RC}" "list --user lit le dépôt — ${OUTPUT}"
assert_contains "data" "${OUTPUT}" "le snapshot data est listé"
# Aucun arbre système n'est créé : un `snapshots/system` vide se lisait comme un
# arbre oublié, et le mode n'en écrit jamais.
assert_is_dir "${snap_data}"
assert_missing "${dest}/${host_label}/snapshots/system"

# --- 4. les refus, chacun nommé --------------------------------------------
# 4a. famille system : erreur d'usage, pas un silence
run_capture ub backup --only system
assert_eq "2" "${RC}" "--only system en --user : erreur d'usage"
assert_contains "--only data is implied" "${OUTPUT}" "le refus dit ce que le mode écrit"

# 4b. configuration hors du centre
run_capture "${BSNG_BIN}" --no-color --user --config "${TS}/ailleurs.conf" list
assert_eq "3" "${RC}" "configuration hors du centre : refus de configuration"
assert_contains "outside it" "${OUTPUT}" "le refus nomme le centre"

# 4c. dépôt marqué système : une initialisation ordinaire a déjà un
# identity.json sans clé mode, c'est-à-dire « system ».
systemrepo=${TS}/systemrepo
mkdir -p -- "${systemrepo}/.backupsystem"
# Le lecteur d'identité lit un fichier LIGNE À LIGNE (format de l'outil) : un
# JSON compact sur une seule ligne lui ferait avaler les clés suivantes.
{
	printf '{\n'
	printf '  "schema": 2,\n'
	printf '  "uuid": "00000000-0000-0000-0000-000000000000",\n'
	printf '  "hostname": "h",\n'
	printf '  "host_label": "h"\n'
	printf '}\n'
} >"${systemrepo}/.backupsystem/identity.json"
# `--destination` n'existe que pour init : c'est la configuration qui désigne le
# dépôt, donc on la pointe le temps du contrôle, puis on la remet.
run_capture ub config set DESTINATION "${systemrepo}"
assert_eq "0" "${RC}" "configuration pointée sur le dépôt système — ${OUTPUT}"
run_capture ub list
assert_eq "3" "${RC}" "dépôt système ouvert en --user : refus"
assert_contains "mode=system" "${OUTPUT}" "le refus nomme la marque"
run_capture ub config set DESTINATION "${dest}"
assert_eq "0" "${RC}" "destination du compte rétablie — ${OUTPUT}"

# 4d. --user en root : le mode est celui du compte
if [[ $(id -u) == 0 ]]; then
	run_capture ub list
	assert_eq "3" "${RC}" "--user en root : refus"
else
	: # le cas tourne en compte simple, comme le mode l'exige
fi

# --- 4e. un dépôt posé DANS l'arbre sauvegardé : écarté, pas refusé --------
# C'est le comportement voulu : le motif forcé de dest_self_exclusion sort la
# destination du transfert, et le disque partagé est signalé comme une copie.
inside=${TS}/home/bob
mkdir -p -- "${inside}/docs"
printf 'bob\n' >"${inside}/notes.txt"
printf 'b\n' >"${inside}/docs/b.txt"
export BSNG_TEST_HOME=${inside}
XDG_CONFIG_HOME=${TS}/xdg-bob
export XDG_CONFIG_HOME
run_capture ub init --destination "${inside}/.backup" --transport local
assert_eq "0" "${RC}" "init d'un dépôt dans le home : accepté — ${OUTPUT}"
assert_contains "destination inside the saved home" "${OUTPUT}" "le dépôt dans le home est signalé"

run_capture ub backup
assert_eq "0" "${RC}" "backup avec un dépôt dans le home : accepté — ${OUTPUT}"
assert_contains "destination excluded (forced)" "${OUTPUT}" "la destination est écartée du transfert"
# Le chemin COMPLET, pas le motif ancré : `/.backup/` se lit comme un chemin
# depuis la racine du système, alors qu'il est relatif à la racine du transfert.
if [[ ${OUTPUT} == *" /.backup/ "* ]]; then
	fail "le motif ancré est affiché au lieu du chemin complet : ${OUTPUT}"
fi
bob_label=$(sed -n 's/.*"host_label": "\([^"]*\)".*/\1/p' -- "${inside}/.backup/.backupsystem/identity.json")
bob_snap=${inside}/.backup/${bob_label}/snapshots/data
bob_newest=$(find "${bob_snap}" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)
assert_exists "${bob_newest}/data/notes.txt"
assert_missing "${bob_newest}/data/.backup"
assert_contains "same disk as source" "${OUTPUT}" "le disque partagé est dit pour ce qu'il est"
# Les listes lues sont celles du centre : le gabarit les ancre sur /etc, et une
# configuration recopiée d'une installation système les garde telles quelles —
# un run de compte qui lirait les exclusions du root sauvegarderait autre chose
# que ce qu'il croit.
if [[ ${OUTPUT} == *"/etc/backupsystemNG"* ]]; then
	fail "le run --user lit encore /etc/backupsystemNG : ${OUTPUT}"
fi
assert_contains "${TS}/xdg-bob/backupsystemNG/exclude-data.txt" "${OUTPUT}" \
	"les listes d'exclusion viennent du centre"
# La couverture des comptes de /home est un propos de machine : en --user, les
# autres comptes ne sont pas du ressort de l'appelant.
if [[ ${OUTPUT} == *"in no backup"* ]]; then
	fail "avertissement de couverture des comptes en --user : ${OUTPUT}"
fi

export BSNG_TEST_HOME=${home}
export XDG_CONFIG_HOME=${TS}/xdg

# --- 5. les empreintes, calculées par le compte ----------------------------
# C'est la décision du design : le même calcul que l'assistant root, mais par
# l'appelant (transport local : c'est le binaire qui hache, sans privilège).
run_capture ub backup --checksums
assert_eq "0" "${RC}" "backup --checksums en --user — ${OUTPUT}"
signed=$(find "${snap_data}" -mindepth 1 -maxdepth 1 -type d | sort | tail -1)
assert_exists "${signed}/checksums.sha256"
run_capture ub verify
assert_eq "0" "${RC}" "verify --user passe avec les empreintes — ${OUTPUT}"

ok "mode --user : init, backup, list, verify, et les refus qui vont avec"
