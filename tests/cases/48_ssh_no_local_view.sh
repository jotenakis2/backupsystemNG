#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : transport ssh SANS aucune vue locale de la destination.
#
# L'invariant, c'est la règle du chantier : si `DESTINATION` désigne un chemin
# qui n'existe pas sur cette machine, tout doit fonctionner quand même — parce
# que le dépôt vit sur le SERVEUR et que rien ne doit plus le lire par un
# montage. Le chemin absent n'est pas une tolérance : c'est le témoin. S'il
# apparaît à la fin, c'est qu'une ligne a encore touché le disque local.
#
# Le faux serveur est une arborescence réelle du bac à sable : le faux rsync
# exécute donc de VRAIS transferts (contrairement au cas 29, qui inspecte
# l'argv). Sans cela, les manifestes n'arriveraient pas et les commandes de
# lecture testeraient le vide.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# lib.sh ne connaît que l'échec : un succès est silencieux par défaut, mais ici
# l'invariant mérite d'être lu dans la sortie du cas.
ok() { printf 'ok: %s\n' "$*"; }

ABSENT=/chemin/qui/n/existe/pas
SERVER=${TS}/server
mkdir -p -- "${SERVER}"
fake_bin="${TS}/bin"
mkdir -p -- "${fake_bin}"

# Faux ssh : ramène la racine du serveur dans le bac à sable, neutralise sudo
# (aucun mot de passe dans un test) et répond aux sondes du préflight.
cat >"${fake_bin}/ssh" <<'FAKE'
#!/bin/sh
# POSIX strict (dash en CI) : [[ ]] y échoue sans arrêter le script et la sortie
# d'erreur partirait dans le canal de rsync — « protocol version mismatch ».
# dest_rsh appelle : ssh <options> <hôte> -- <commande...> : les arguments de la
# commande arrivent séparément, il faut les RECOLLER.
args=""
seen_host=0
skip=0
for a in "$@"; do
	# Les options de ssh s'arrêtent au nom d'hôte : au-delà, « -n » ou « -T »
	# appartiennent à la commande distante (findmnt !). Les avaler faisait
	# échouer chaque sonde.
	if [ "$seen_host" = 0 ]; then
		if [ "$skip" = 1 ]; then
			skip=0
			continue
		fi
		case $a in
		-o | -i | -p | -l)
			skip=1
			continue
			;;
		-*) continue ;;
		*)
			seen_host=1
			continue
			;;
		esac
	fi
	[ "$a" = "--" ] && continue
	args="$args $a"
done
cmd=$(printf '%s\n' "$args" | sed -e 's/^ *//' -e 's#/data/backup/ordi#__SERVER__#g')

case $cmd in
*bsng-lock*)
	rest=${cmd#*bsng-lock }
	set -- $rest
	[ "$1" = acquire ] || exit 2
	mkdir -p -- "$2/.backupsystem" 2>/dev/null || true
	exec mkdir -- "$2/.backupsystem/lock"
	;;
*bsng-rmtree*)
	set -- ${cmd#*bsng-rmtree }
	exec rm -rf -- "$1"
	;;
*bsng-verify*)
	# l'assistant RÉEL, avec la racine du serveur factice
	rest=${cmd#*bsng-verify }
	set -- $rest
	BSNG_VERIFY_ROOT=__SERVER__ exec bash "__HELPER__" "$@"
	;;
# Les quatre champs de montage arrivent maintenant d'UNE session (une boucle
# findmnt côté serveur) : quatre aller-retours séparés coûtaient la moitié de
# l'attente d un `list`.
*"for f in TARGET UUID SOURCE FSTYPE"*)
	printf '%s\n' '/mnt/serveur' '1111-2222' '/dev/faux' 'ext4'
	exit 0
	;;
# Type du système de fichiers côté serveur : le bac à sable vit sur un système
# quelconque, et le cas vérifie que le TYPE est nommé — pas lequel c'est.
*"findmnt -n -o FSTYPE "*)
	printf 'ext4\n'
	exit 0
	;;
*"rsync --version"*)
	printf 'rsync  version 3.5.0  protocol version 32\n'
	exit 0
	;;
esac
cmd=${cmd#sudo }
exec sh -c "$cmd"
FAKE
sed -i -e "s#__SERVER__#${SERVER}#g" \
	-e "s#__HELPER__#${BSNG_ROOT}/share/nas/bsng-verify.sh#g" "${fake_bin}/ssh"

# Faux rsync : vrai travail, chemins du serveur ramenés dans le bac à sable.
cat >"${fake_bin}/rsync" <<'FAKE'
#!/usr/bin/env bash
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
		a=${a/\/data\/backup\/ordi/__SERVER__}
		;;
	esac
	args+=("$a")
done
exec /usr/bin/rsync "${args[@]}"
FAKE
sed -i "s#__SERVER__#${SERVER}#g" "${fake_bin}/rsync"
chmod +x -- "${fake_bin}/ssh" "${fake_bin}/rsync"
export PATH="${fake_bin}:${PATH}"

# --- configuration : la destination locale n'existe pas, et n'existera pas ----
bsng -c "${CONF}" config set SSH_HOST backup@nas.test >/dev/null
bsng -c "${CONF}" config set SSH_PATH /data/backup/ordi >/dev/null
bsng -c "${CONF}" config set SSH_RSYNC_PATH "sudo /usr/bin/rsync" >/dev/null
bsng -c "${CONF}" config set DEST_TRANSPORT ssh >/dev/null
export BSNG_SYSTEM_SOURCE="${TS}/source"
mkdir -p -- "${TS}/source/dossier"
printf 'contenu\n' >"${TS}/source/dossier/fichier.txt"
# Des liens symboliques dans l'arbre sauvegardé : `verify --health` en
# transport ssh rapatrie un échantillon et lisait chaque fichier avec `cat`.
# Suivre un lien dont la cible n'est pas dans l'échantillon (lien absolu, ou
# cible hors de l'arbre sauvegardé) le faisait compter comme illisible — dix
# faux positifs sur cent fichiers échantillonnés sur un arbre système réel.
ln -s fichier.txt "${TS}/source/dossier/lien-relatif.txt"
ln -s /usr/share/absent "${TS}/source/dossier/lien-absolu.txt"
ln -s ../racine.txt "${TS}/source/dossier/lien-sortant.txt"
printf 'autre\n' >"${TS}/source/racine.txt"
bsng -c "${CONF}" config set DATA_ROOT "${TS}/source" >/dev/null
bsng -c "${CONF}" config set DATA_PATHS "dossier" >/dev/null
bsng -c "${CONF}" config set MIN_FREE 1M >/dev/null

# --- LOG_GROUP : en ssh, c'est le rsync du serveur qui pose le groupe --------
# Le trou : les dossiers du dépôt étaient créés par « rsync --chmod=D700 » sans
# --chown ni setgid, donc root:root 700. Un journal livré en 640 root:<groupe>
# restait donc inatteignable faute de traversée, et le réglage ne servait à
# rien en transport ssh. Le groupe de test est un groupe SECONDAIRE de
# l'utilisateur courant : le bac à sable tourne sans root, et viser le groupe
# principal rendrait le changement invisible.
LGROUP=$(id -Gn | tr ' ' '\n' | sed -n '2p')
[[ -n ${LGROUP} ]] || LGROUP=$(id -gn)
run_capture bsng -c "${CONF}" config set LOG_GROUP "${LGROUP}"
assert_eq "0" "${RC}" "LOG_GROUP posé : ${OUTPUT}"

# Sonde de droits : ne meurt jamais sur un chemin absent (sinon le cas tombe
# sans message sous set -e, et un « absent » se lit dans le verdict).
mode_of() { stat -c '%a' -- "$1" 2>/dev/null || printf 'absent'; }
group_of() { stat -c '%G' -- "$1" 2>/dev/null || printf 'absent'; }

expect_mode() { # $1 chemin, $2 mode attendu, $3 groupe attendu, $4 libellé
	local m g
	m=$(mode_of "$1")
	g=$(group_of "$1")
	if [[ ${m} == "$2" && ${g} == "$3" ]]; then
		ok "$4 : ${m} ${g}"
	else
		fail "$4 : ${m} ${g} (attendu $2 $3)"
	fi
}

# --- avant init : l'erreur nomme le SERVEUR, pas un chemin local -------------
# Le chemin de la destination n'existe pas sur cette machine, et le conseil
# « init --destination <chemin distant> » enverrait créer un répertoire local
# qui n'a aucune raison d'exister. La commande qui lit l'identité doit donc
# nommer l'hôte et la vue du serveur, et taire --destination.
run_capture bsng -c "${CONF}" list
assert_eq 4 "${RC}" "list avant init : ${OUTPUT}"
assert_contains "not initialized on backup@nas.test" "${OUTPUT}" "l'erreur nomme l'hôte"
assert_contains "/data/backup/ordi/identity.json" "${OUTPUT}" "l'erreur nomme le fichier côté serveur (SSH_PATH)"
case ${OUTPUT} in
*"init --destination"*) fail "l'erreur conseille « init --destination » en transport ssh : ${OUTPUT}" ;;
*) ok "l'erreur ne conseille pas un --destination local" ;;
esac

# `init` sur un chemin absent de CE système : c'est le cœur du cas.
run_capture bsng -c "${CONF}" init --destination "${ABSENT}" --yes
assert_eq "0" "${RC}" "init sur un chemin local absent : ${OUTPUT}"
case ${OUTPUT} in
*"destination absente"*) fail "init a réclamé un montage local : ${OUTPUT}" ;;
*) ok "init n'exige aucune vue locale" ;;
esac

# --- campagne complète, comme sur un vrai dépôt ------------------------------
run_capture bsng -c "${CONF}" backup --only system,data --yes
assert_eq "0" "${RC}" "sauvegarde complète sans vue locale : ${OUTPUT}"
sleep 1
run_capture bsng -c "${CONF}" backup --only data --yes
assert_eq "0" "${RC}" "seconde sauvegarde : ${OUTPUT}"

# --- droits réels SUR le serveur ---------------------------------------------
# Ce que le groupe peut atteindre ne se lit pas dans la sortie : on lit des
# modes. Un contrôle qui ne regarderait que le message passerait vert sur un
# dépôt en 700 root:root — c'est exactement le défaut corrigé.
SRV_REPO=$(find "${SERVER}" -mindepth 1 -maxdepth 1 -type d ! -name '.backupsystem' -printf '%p\n' | head -1)
if [[ -z ${SRV_REPO} ]]; then
	fail "aucun dépôt d'hôte sous ${SERVER}"
fi
expect_mode "${SERVER}/.backupsystem" 2750 "${LGROUP}" "méta du dépôt traversable par le groupe"
expect_mode "${SERVER}/.backupsystem/logs" 2750 "${LGROUP}" "journaux du dépôt traversables"
expect_mode "${SERVER}/.backupsystem/identity.json" 640 "${LGROUP}" "identité du dépôt lisible par le groupe"
expect_mode "${SRV_REPO}" 2750 "${LGROUP}" "racine du dépôt traversable"
expect_mode "${SRV_REPO}/snapshots" 2750 "${LGROUP}" "arbre des snapshots traversable"

# L'autre moitié de la règle : les ARBRES sont traversables (le chemin obligé
# vers `<id>/logs/backup.log`), mais le CONTENU des données reste fermé — c'est
# `<id>/<arbre>` qui est créé en 700, pas l'enveloppe. Une version antérieure
# fermait l'enveloppe : le groupe ne pouvait plus lire le journal du run.
expect_mode "${SRV_REPO}/snapshots/system" 2750 "${LGROUP}" "arbre système traversable jusqu'aux journaux"
expect_mode "${SRV_REPO}/snapshots/data" 2750 "${LGROUP}" "arbre data traversable jusqu'aux journaux"

snapdir=$(find "${SRV_REPO}/snapshots/system" -mindepth 1 -maxdepth 1 -type d -printf '%p\n' | head -1)
if [[ -z ${snapdir} ]]; then
	fail "aucun snapshot système sous ${SRV_REPO}/snapshots/system"
fi
expect_mode "${snapdir}" 2750 "${LGROUP}" "dossier du snapshot traversable"
expect_mode "${snapdir}/logs" 2750 "${LGROUP}" "journaux du snapshot traversables"
expect_mode "${snapdir}/manifest.env" 640 "${LGROUP}" "manifeste lisible par le groupe"

# Le contenu d'un snapshot DATA, lui, reste fermé : traverser l'enveloppe ne
# doit pas donner accès aux fichiers sauvegardés.
data_snap=$(find "${SRV_REPO}/snapshots/data" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)
payload=$(find "${data_snap}" -mindepth 1 -maxdepth 1 -type d ! -name logs 2>/dev/null | head -1)
if [[ -n ${payload} ]]; then
	# 700 convient : le groupe n'a NI r NI x. C'est le chiffre du milieu qui
	# compte, pas le mode exact (un 2700 le satisferait aussi).
	pl_num=$(stat -c '%a' "${payload}")
	# 10# : « 02700 » serait lu en OCTAL par bash, et le chiffre du milieu
	# tomberait à côté (1472/10 % 10 = 7).
	if (( 10#${pl_num} / 10 % 10 == 0 )); then
		ok "contenu du snapshot data fermé au groupe (${pl_num})"
	else
		fail "contenu du snapshot data ouvert au groupe (${pl_num}, chiffre du groupe non nul)"
	fi
else
	fail "aucun contenu de snapshot data à contrôler"
fi
# Les journaux vivent dans chaque arbre (un par partie), plus au niveau du
# dépôt : on vérifie celui de l'arbre qui vient d'être écrit.
journal="${snapdir}/logs/backup.log"
if [[ ! -f ${journal} ]]; then
	fail "aucun journal dans l'arbre : $(find "${snapdir}/logs" -mindepth 1 -maxdepth 1 -printf '%f ' 2>&1)"
else
	expect_mode "${journal}" 640 "${LGROUP}" "journal du run lisible par le groupe"
fi
depot_logs=$(find "${SERVER}/.backupsystem/logs" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
assert_eq 0 "${depot_logs}" "aucun journal stocké deux fois au niveau du dépôt"

# --- --dry-run : rien n'est écrit, donc rien à avertir -----------------------
# En ssh, le chemin du journal n'existe pas de ce côté-ci du transport. Une
# simulation n'écrit aucun journal : la sonde n'a donc rien à décider, et son
# avertissement serait de la fausse alerte — il sortait deux fois, une par
# partie. Le message de bash, lui, ne doit jamais apparaître (« 2>/dev/null »
# vient AVANT la redirection qui échoue).
run_capture bsng -c "${CONF}" backup --dry-run --only system,data
assert_eq 0 "${RC}" "backup --dry-run en ssh : ${OUTPUT}"
n_warn=$(printf '%s\n' "${OUTPUT}" | grep -c "unwritable log") || n_warn=0
assert_eq 0 "${n_warn}" "aucun avertissement de journal en simulation"
case ${OUTPUT} in
*"core.sh"* | *"Aucun fichier"* | *"No such file"*)
	fail "un message bash brut fuit dans la sortie : $(printf '%s' "${OUTPUT}" | grep -E 'core\.sh|Aucun fichier|No such file' | head -2 | tr '\n' '|')"
	;;
*) ok "aucun message bash brut dans la sortie du dry-run" ;;
esac

# --- --verbose --dry-run : chaque commande s'annonce UNE fois ----------------
# `log_debug` puis `ui_dry` imprimaient le même rsync deux fois. Et une
# information ne sort qu'une fois : « server filesystem » était dit par la
# vérification d'identité ET par le préflight, dont une avant le titre.
run_capture bsng -c "${CONF}" --verbose backup --dry-run --only system,data
assert_eq 0 "${RC}" "--verbose --dry-run : ${OUTPUT}"
n_rsync=$(printf '%s\n' "${OUTPUT}" | grep -cE '^(DEBUG|\[DEBUG\]) +rsync ') || n_rsync=0
assert_eq 2 "${n_rsync}" "une seule ligne de plan par partie (deux parties)"
n_fs=$(printf '%s\n' "${OUTPUT}" | grep -c "server filesystem") || n_fs=0
assert_eq 1 "${n_fs}" "le disque du serveur est annoncé une seule fois"
# Le mot « filesystem » promet le système de fichiers : la ligne doit le nommer.
# (`findmnt -o FSTYPE` est simulé côté serveur : le bac à sable vit sur un
# système quelconque, c'est le TYPE qui compte, pas lequel c'est. Sans la
# lecture, la ligne retombe sur « unknown type ».)
assert_contains "ext4 on " "${OUTPUT}" "le type du système de fichiers est nommé"
# Et cette ligne suit la grille du bloc de contexte : étiquette (7) + espace +
# libellé (48) + espace, donc la valeur commence à la colonne 58, qu'elle soit
# INFO ou DEBUG, avec ou sans crochets autour de l'étiquette.
n_align=$(printf '%s\n' "${OUTPUT}" | awk '
	/^(INFO|DEBUG|\[INFO\]|\[DEBUG\]) +(transport|destination|host|snapshot|server filesystem|free space|collecting (system|data) metadata|dry run finished) / {
		if (substr($0, 57, 1) == " " && substr($0, 58, 1) != " ") n++
	}
	END { print n + 0 }')
assert_eq 9 "${n_align}" "les lignes de contexte partagent la même colonne de valeurs (DEBUG comprise)"
n_meta=$(printf '%s\n' "${OUTPUT}" | grep -cE '(^| )/meta$') || n_meta=0
assert_eq 0 "${n_meta}" "le chemin des métadonnées n'est pas « /meta »"
# Le transport vient EN TÊTE : on atteint le dépôt par un transport, puis on
# nomme le chemin — et le libellé porte le mode, pas seulement « destination »,
# qui laissait croire à un chemin local dans un run ssh.
assert_contains "transport (ssh)" "${OUTPUT}" "la première ligne du bloc est le transport"
assert_contains "backup@nas.test" "${OUTPUT}" "le transport porte son hôte"
assert_contains "destination" "${OUTPUT}" "la destination suit le transport"
n_tr=$(printf '%s\n' "${OUTPUT}" | grep -cE '^(INFO|\[INFO\]) +transport' ) || n_tr=0
assert_eq 1 "${n_tr}" "une seule ligne de transport, et elle porte le mode"
# L'ordre compte : on atteint le dépôt par un transport, puis on nomme le chemin.
nr_tr=$(printf '%s\n' "${OUTPUT}" | grep -nE '^(INFO|\[INFO\]) +transport' | head -1 | cut -d: -f1)
nr_dest=$(printf '%s\n' "${OUTPUT}" | grep -nE '^(INFO|\[INFO\]) +destination' | head -1 | cut -d: -f1)
if [[ -n ${nr_tr} && -n ${nr_dest} && ${nr_tr} -lt ${nr_dest} ]]; then
	ok "le transport précède la destination"
else
	fail "l'ordre annoncé est faux : transport ligne ${nr_tr:-absent}, destination ligne ${nr_dest:-absente}"
fi
# Un run qui annonce « start » dit où il s'arrête : la simulation se ferme sur
# son titre de fin, comme un vrai run.
last=$(printf '%s\n' "${OUTPUT}" | grep -v '^[[:space:]]*$' | tail -1)
case ${last} in
*"backupsystemNG"*"— end "*) ok "la simulation se ferme sur le titre de fin" ;;
*) fail "la simulation ne se ferme pas sur le titre de fin : ${last}" ;;
esac

run_capture bsng -c "${CONF}" list
assert_eq "0" "${RC}" "liste : ${OUTPUT}"
assert_contains "STATUS" "${OUTPUT}" "la liste montre les snapshots du serveur"

run_capture bsng -c "${CONF}" list --json
assert_eq "0" "${RC}" "liste JSON : ${OUTPUT}"

# --sample 100 sur un arbre de quatre entrées : TOUT est retenu, donc les trois
# liens en font forcément partie. Avec un échantillon plus petit que l'arbre,
# le tirage décidait si un lien tombait dedans — et l'assertion devenait un
# coup de dés (constaté : un run sur deux).
run_capture bsng -c "${CONF}" verify --snapshot latest --part data --health --sample 100
assert_eq "0" "${RC}" "vérification par le transport : ${OUTPUT}"
# L'échantillon ne contient que des fichiers réguliers : le compte lu est
# rapporté au compte demandé, sinon « 3 lus » pour « --sample 100 » se lit
# comme un réglage ignoré.
assert_contains " of 100 asked" "${OUTPUT}" "le compte lu est rapporté au compte demandé"

rm -rf -- "${TS}/restore"
run_capture bsng -c "${CONF}" restore --snapshot latest --part data \
	--source "${TS}/source/dossier" --to "${TS}/restore" --mkdir
assert_eq "0" "${RC}" "restauration depuis le serveur : ${OUTPUT}"
if [[ ! -d ${TS}/restore ]] || [[ -z $(find "${TS}/restore" -mindepth 1 -maxdepth 2 -print -quit 2>/dev/null) ]]; then
	printf 'DIAG restauration : %s\n' "$(printf '%s' "${OUTPUT}" | tr '\n' '|' | cut -c1-700)"
printf 'DIAG arbre serveur : %s\n' "$(find "${SERVER}" -maxdepth 4 -type d -printf '%P ' 2>/dev/null)"
printf 'DIAG contenu data : %s\n' "$(find "${SERVER}" -path '*data*' -maxdepth 9 -printf '%P ' 2>/dev/null | cut -c1-300)"
	printf 'DIAG journaux restore : %s\n' "$(ls "${TS}" 2>/dev/null)"
fi
if [[ -f ${TS}/restore/fichier.txt ]] || [[ -f ${TS}/restore${TS}/source/dossier/fichier.txt ]]; then
	ok "fichier restauré intact"
else
	fail "fichier restauré absent : $(find "${TS}/restore" -maxdepth 6 -printf '%p ' 2>/dev/null)"
fi

# --- empreintes : calculées et contrôlées SUR le serveur -------------------
run_capture bsng -c "${CONF}" config set CHECKSUMS full
assert_eq "0" "${RC}" "CHECKSUMS=full : ${OUTPUT}"
run_capture bsng -c "${CONF}" backup --only data --yes
assert_eq "0" "${RC}" "sauvegarde avec empreintes par le serveur : ${OUTPUT}"

latest_srv=$(find "${SERVER}" -maxdepth 4 -type d -name 'snapshots' -printf '%p\n' | head -1)
dernier=$(find "${latest_srv}/data" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | sort | tail -1)
if [[ -n ${dernier} && -f ${latest_srv}/data/${dernier}/checksums.sha256 ]]; then
	ok "checksums.sha256 écrit par le serveur"
else
	fail "checksums.sha256 absent côté serveur : $(find "${SERVER}" -name 'checksums.sha256' 2>/dev/null | head -2)"
fi

run_capture bsng -c "${CONF}" verify --snapshot latest --part data
assert_eq "0" "${RC}" "verify par le serveur : ${OUTPUT}"
assert_contains "SHA-256" "${OUTPUT}" "le rapport parle d'empreintes"

# un octet de plus dans un fichier du SNAPSHOT : verify doit le nommer
fautif=$(find "${latest_srv}/data/${dernier}/data" -type f 2>/dev/null | head -1)
if [[ -n ${fautif} ]]; then
	printf 'corrompu\n' >>"${fautif}"
	run_capture bsng -c "${CONF}" verify --snapshot latest --part data
	assert_eq "10" "${RC}" "corruption détectée par le serveur : ${OUTPUT}"
	assert_contains "FAILED" "${OUTPUT}" "le fichier fautif est nommé"
else
	fail "aucun fichier dans le snapshot pour le test de corruption"
fi
run_capture bsng -c "${CONF}" config set CHECKSUMS false

run_capture bsng -c "${CONF}" prune --keep-system-last 1 --yes
assert_eq "0" "${RC}" "rétention : ${OUTPUT}"
run_capture bsng -c "${CONF}" delete logs --yes
assert_eq "0" "${RC}" "suppression des journaux : ${OUTPUT}"

# --- l'invariant -------------------------------------------------------------
if [[ -e ${ABSENT} ]]; then
	fail "le chemin local ${ABSENT} a été créé : une ligne lit encore le disque du poste"
else
	ok "aucune écriture sur le chemin local absent"
fi
if [[ -d ${SERVER}/.backupsystem ]] && compgen -G "${SERVER}/$(hostname -s)*/snapshots/*" >/dev/null; then
	ok "le dépôt existe côté serveur"
else
	fail "dépôt serveur incomplet : $(find "${SERVER}" -maxdepth 3 -type d -printf '%p ' 2>/dev/null)"
fi
