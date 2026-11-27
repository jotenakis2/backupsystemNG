#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : transport ssh.
#
# Quand la destination est un montage réseau, chaque attribut est une requête
# au serveur et peut être refusé (chown/chgrp en EINVAL, ACL POSIX
# inexistantes). En transport ssh, c'est un rsync qui tourne SUR le serveur qui
# écrit : les chemins restent les mêmes, mais les attributs sont posés par des
# appels système locaux. Ce cas vérifie trois choses :
#   1. la cible rsync devient « hôte:chemin » et --rsync-path est passé ;
#   2. les attributs ne sont plus retirés (-A/-X conservés) puisque le serveur
#      est sur un FS local annoncé comme ext4 ;
#   3. un serveur qui ne voit pas le chemin arrête le run.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

fake_bin="${TS}/bin"
mkdir -p -- "${fake_bin}"

# Faux ssh : répond aux trois appels du préflight (token, version de rsync,
# type de FS) et journalise les commandes reçues.
cat >"${fake_bin}/ssh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_SSH_LOG:-/dev/null}"
while (($#)); do
	case $1 in
	-o | -i) shift 2 ;;
	-*) shift ;;
	*) shift; break ;;
	esac
done
# notre appel place un -- avant la commande distante : le retirer
[[ ${1:-} == -- ]] && shift
# assistant de verrou : le serveur crée le répertoire, atomiquement
if [[ $* == *bsng-lock* ]]; then
	while [[ ${1:-} != *bsng-lock* ]]; do shift; done
	shift
	action=$1
	shift
	[[ ${action} == acquire ]] || exit 2
	# le serveur factice a son arborescence ici : SSH_PATH y est ramené
	p=${1/\/data\/backup\/ordi/${FAKE_REMOTE_ROOT}}
	mkdir -p -- "${p}/.backupsystem" 2>/dev/null || true
	exec mkdir -- "${p}/.backupsystem/lock"
fi
# assistant de suppression : pas de vrai sudo dans un test
if [[ $* == *bsng-rmtree* ]]; then
	while [[ ${1:-} != *bsng-rmtree* ]]; do shift; done
	shift
	p=${1/\/data\/backup\/ordi/${FAKE_REMOTE_ROOT}}
	exec rm -rf -- "${p}"
fi
# rsync distant : pas de vrai sudo dans un test
if [[ $* == *rsync*--version* ]]; then
	printf 'rsync  version 3.4.1\n'
	exit 0
fi
# Type de FS simulé si demandé, sinon la commande tourne sur place : le faux
# serveur est la même machine, ce qui rend l'inode comparable.
if [[ -n ${FAKE_REMOTE_FS:-} && $* == *"stat -f -c %T"* ]]; then
	printf '%s\n' "${FAKE_REMOTE_FS}"
	exit 0
fi
# le serveur factice n'a pas de mot de passe à demander : « sudo » y est neutre
cmd="$*"
cmd=${cmd#sudo }
exec sh -c "$cmd"
FAKE
# Faux rsync : note l'argv et sort en 0 — SAUF pour --list-only, où le vrai
# travail a lieu sur le serveur. Le serveur factice est cette machine, donc on
# rejoue la requête sur l'arborescence qui en tient lieu : sans cela, le listing
# des snapshots (une requête rsync, plus un « find » local) ne renverrait rien
# et le cas ne testerait plus --link-dest.
cat >"${fake_bin}/rsync" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_RSYNC_LOG:-/dev/null}"
case " $* " in
*" --list-only "*)
	args=()
	while (($#)); do
		case $1 in
		--rsync-path=*) shift ;;
		-e) shift 2 ;;
		backup@nas.test:*)
			p=${1#backup@nas.test:}
			p=${p/\/data\/backup\/ordi/${FAKE_REMOTE_ROOT}}
			args+=("$p")
			shift
			;;
		*)
			args+=("$1")
			shift
			;;
		esac
	done
	exec /usr/bin/rsync "${args[@]}"
	;;
esac
# Toute requête qui porte un chemin du serveur et qui n'est PAS le gros
# transfert (celui-ci porte --stats) est rejouée pour de vrai sur
# l'arborescence locale qui tient lieu de disque du serveur : manifestes,
# identité et journaux doivent réellement arriver, sinon snap_list ne voit
# aucun snapshot et le cas ne teste plus rien.
case " $* " in
*" --stats "*)
	# Le vrai rsync écrit l'arbre ; ce faux ne faisait rien, et le cas simulait
	# donc une sauvegarde qui n'écrit rien — exactement ce que l'outil refuse
	# maintenant (arbre absent = snapshot non signé).
	dest=''
	for a in "$@"; do
		case $a in
		backup@nas.test:*) dest=${a#backup@nas.test:} ;;
		esac
	done
	if [[ -n ${dest} ]]; then
		dest=${dest//\/data\/backup\/ordi/${FAKE_REMOTE_ROOT}}
		mkdir -p -- "${dest}"
		: >"${dest}/f.simule"
	fi
	;;
*backup@nas.test:*)
	args=()
	skip=0
	for a in "$@"; do
		if ((skip)); then
			skip=0
			continue
		fi
		case $a in
		--rsync-path=*) continue ;;
		-e)
			skip=1
			continue
			;;
		backup@nas.test:*)
			a=${a#backup@nas.test:}
			a=${a/\/data\/backup\/ordi/${FAKE_REMOTE_ROOT}}
			;;
		esac
		args+=("$a")
	done
	exec /usr/bin/rsync "${args[@]}"
	;;
esac
exit 0
FAKE
chmod +x -- "${fake_bin}/ssh" "${fake_bin}/rsync"
export PATH="${fake_bin}:${PATH}"
# argv du dernier TRANSFERT : les mesures de taille passent aussi par le rsync
# du serveur (--list-only --stats), et la livraison des journaux par un rsync
# sans --stats également. Seul le transfert porte --stats.
last_transfer() {
	grep -v -- '--list-only' "${FAKE_RSYNC_LOG}" | grep -- '--stats' | tail -1
}

export FAKE_SSH_LOG="${TS}/ssh.log" FAKE_RSYNC_LOG="${TS}/rsync.log"
# racine « serveur » du faux serveur : SSH_PATH y sera mappé plus bas
export FAKE_REMOTE_ROOT="${DEST}"

# --- 1. transport ssh : cible distante, --rsync-path, -A et -X conservés ----
# l'hôte d'abord : config set valide la configuration entière, et « ssh sans
# hôte » est un état invalide (le message nomme la clé manquante)
bsng config set SSH_HOST "backup@nas.test" >/dev/null
# SSH_PATH est la SEULE racine en ssh, et il est obligatoire : ici le faux
# serveur est la même machine, la racine est donc celle du bac à sable.
bsng config set SSH_PATH "${DEST}" >/dev/null
bsng config set DEST_TRANSPORT "ssh" >/dev/null
bsng config set -- RSYNC_ARGS_SYSTEM "-aHXS" >/dev/null
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup en transport ssh : ${OUTPUT}"

argv=$(cat "${FAKE_RSYNC_LOG}")
assert_contains "backup@nas.test:${DEST}/${HOST_SAFE}/snapshots/" "${argv}" "cible rsync distante"
assert_contains "--rsync-path=sudo rsync" "${argv}" "le rsync distant est appelé en root"
assert_contains "-e ssh -o BatchMode=yes" "${argv}" "rsync transporte en ssh avec les mêmes options"
# ext4 côté serveur : -A et -X n'ont plus de raison d'être retirés
assert_contains " -aHXS " "${argv}" "les attributs traversent (FS local ext4)"
assert_contains "stat -f -c %T" "$(cat "${FAKE_SSH_LOG}")" "le type de FS est interrogé sur le serveur"
# L'empreinte du système de fichiers (identité, verify) est demandée au
# serveur : c'est son disque qui compte, pas le montage du poste.
# Une SEULE session pour les quatre champs (TARGET, UUID, SOURCE, FSTYPE) : ils
# viennent de la même table de montage. Quatre appels séparés coûtaient quatre
# allers-retours, et l'assertion encodait cette forme-là.
assert_contains "for f in TARGET UUID SOURCE FSTYPE; do findmnt -n -o \"\$f\"" "$(cat "${FAKE_SSH_LOG}")" \
	"l'empreinte du FS est demandée au serveur en une session"

# --- la préparation ne fait plus une connexion par dossier -----------------
# Mesure d'une sauvegarde système en transport ssh (faux serveur) :
#   15 sessions avant — dont 6 pour créer les dossiers, 4 pour demander le type
#   de FS, 3 pour la table de montage ;
#   10 après — un rsync par lot de dossiers, une question par fait.
# Le plafond vaut la mesure, avec deux sessions de marge : il attrape un retour
# en arrière (un `repo_mkdir` par dossier, une sonde non mémoïsée) sans casser
# au premier appel légitime ajouté.
n_ssh=$(grep -c . "${FAKE_SSH_LOG}")
if ((n_ssh > 12)); then
	fail "préparation trop bavarde : ${n_ssh} sessions ssh pour une partie système"
fi
# et aucune session ne parle de mkdir : les dossiers viennent du rsync
if grep -q 'mkdir' "${FAKE_SSH_LOG}"; then
	fail "une session ssh sert encore à créer des dossiers"
fi
# une seule question sur le type de FS, une seule sur la table de montage
if (($(grep -c 'stat -f -c %T' "${FAKE_SSH_LOG}") > 1)); then
	fail "le type de FS est demandé plus d'une fois au serveur"
fi
if (($(grep -c 'findmnt' "${FAKE_SSH_LOG}") > 1)); then
	fail "la table de montage est demandée plus d'une fois au serveur"
fi

# --- 2. serveur sur un FS qui n'a pas d'ACL : -A retiré, -X conservé --------
export FAKE_REMOTE_FS=vfat
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup ssh sur FS sans ACL : ${OUTPUT}"
argv2=$(last_transfer)
assert_contains " -aHS " "${argv2}" "sur vfat, -A et -X tombent (ni ACL ni xattrs)"

unset FAKE_REMOTE_FS

# --- 3. la suppression et la mesure passent aussi par le serveur -----------
: >"${FAKE_SSH_LOG}"
repo_name=${REPO##*/}
run_tty_capture "${repo_name}" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups all --yes
assert_eq "0" "${RC}" "suppression en transport ssh : ${OUTPUT}"
log_ssh=$(cat "${FAKE_SSH_LOG}")
assert_contains "bsng-rmtree" "${log_ssh}" "la suppression est déléguée au serveur, pas faite par NFS"

# --- 4. serveur qui ne voit pas le chemin : arrêt net ----------------------
# L'ancien contrôle comparait l'inode de la vue locale avec celui de la vue
# distante, puis écrivait un jeton d'un côté pour le relire de l'autre. En ssh
# il n'y a plus de vue locale (DESTINATION est ignoré, SSH_PATH est la racine) :
# il n'y a donc plus deux arborescences à confronter. Ce qui reste — et que ceci
# vérifie — c'est que le serveur ATTEINT le chemin ; un refus de sa part arrête
# le run au lieu d'écrire ailleurs.
cat >"${fake_bin}/ssh" <<'FAKE'
#!/usr/bin/env bash
while (($#)); do
	case $1 in
	-o | -i) shift 2 ;;
	-*) shift ;;
	*) shift; break ;;
	esac
done
case $* in
*"test -e"*)
	printf 'bash: line 1: cd: /data/backup/ordi: Permission denied\n' >&2
	exit 1 ;;
*"stat -f -c %T"*) printf 'ext4\n' ;;
*) exit 0 ;;
esac
FAKE
chmod +x -- "${fake_bin}/ssh"
run_capture bsng backup --only system
# Le run s'arrête désormais PLUS TÔT, sur l'empreinte du système de fichiers du
# serveur (dest_verify_fs) : elle ne peut pas la relever, donc le préflight
# refuse en 4 avant même le contrôle de transport. C'est le même code que pour
# le transport local (« destination unreachable »), et un contrôle plus fort :
# il répond « on ne voit pas ce disque » au lieu de « on ne voit pas ce chemin ».
assert_eq "4" "${RC}" "un serveur qui ne voit pas le chemin arrête le run : ${OUTPUT}"
assert_contains "destination unreachable" "${OUTPUT}" "la cause est nommée"

# --- 5. SSH_PATH : cible ET --link-dest exprimés dans la vue du serveur ----
cat >"${fake_bin}/ssh" <<'FAKE'
#!/usr/bin/env bash
while (($#)); do
	case $1 in
	-o | -i) shift 2 ;;
	-*) shift ;;
	*) shift; break ;;
	esac
done
[[ ${1:-} == -- ]] && shift
if [[ $* == *rsync*--version* ]]; then printf 'rsync  version 3.4.1\n'; exit 0; fi
# assistant de suppression : chemin ramené dans la vue locale avant rm
if [[ $* == *bsng-rmtree* ]]; then
	while [[ ${1:-} != *bsng-rmtree* ]]; do shift; done
	shift
	set -- "${1//\/data\/backup\/ordi/${FAKE_SRV_TO}}"
	exec rm -rf -- "$1"
fi
# assistant de verrou : même ramenage de chemin, puis mkdir atomique
if [[ $* == *bsng-lock* ]]; then
	while [[ ${1:-} != *bsng-lock* ]]; do shift; done
	shift
	action=$1
	shift
	[[ ${action} == acquire ]] || exit 2
	p=${1//\/data\/backup\/ordi/${FAKE_SRV_TO}}
	mkdir -p -- "${p}/.backupsystem" 2>/dev/null || true
	exec mkdir -- "${p}/.backupsystem/lock"
fi
# le « serveur » est la même machine, mais avec une autre racine : on la ramène
cmd="$*"
cmd=${cmd//\/data\/backup\/ordi/${FAKE_SRV_TO}}
cmd=${cmd#sudo }
exec sh -c "$cmd"
FAKE
chmod +x -- "${fake_bin}/ssh"
: >"${FAKE_RSYNC_LOG}"
export FAKE_SRV_TO="${DEST}"
bsng config set SSH_PATH "/data/backup/ordi" >/dev/null
# deux passages : le second doit dédupliquer par --link-dest
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup avec SSH_PATH : ${OUTPUT}"
: >"${FAKE_RSYNC_LOG}"
run_capture bsng backup --only system
assert_eq "0" "${RC}" "second backup avec SSH_PATH : ${OUTPUT}"
argv3=$(last_transfer)
assert_contains "backup@nas.test:/data/backup/ordi/${HOST_SAFE}/snapshots/" "${argv3}" "cible écrite dans la vue serveur"
assert_contains "--link-dest=/data/backup/ordi/${HOST_SAFE}/snapshots/" "${argv3}" "référence --link-dest dans la vue serveur"

# --- 6. les messages nomment le chemin du SERVEUR, pas le montage local ----
# Le montage n'est qu'un accès : le snapshot vit côté serveur, et un message qui
# affiche le chemin du montage perd son sens le jour où il n'y en a plus.
mkdir -p -- "${SYSSNAPS}/2020-01-01T00-00-00Z/system"
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup avec un snapshot interrompu : ${OUTPUT}"
line=$(printf '%s\n' "${OUTPUT}" | grep 'incomplete snapshot removed' | head -1) || line=""
[[ -n ${line} ]] || fail "le nettoyage du snapshot interrompu devrait être annoncé : ${OUTPUT}"
assert_contains "/data/backup/ordi/${HOST_SAFE}/snapshots/system/2020-01-01T00-00-00Z" "${line}" \
	"chemin du snapshot vu du serveur"
case ${line} in
*"${DEST}"*) fail "le chemin du montage local ne doit pas apparaître : ${line}" ;;
*) : ;;
esac
