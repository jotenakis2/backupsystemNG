# shellcheck enable=all
# shellcheck shell=bash
#
# restore : restaure un snapshot (ou un seul chemin) vers un dossier.
# Refus explicite des cibles dangereuses ; --delete interdit sur /.

# Journal de restauration : écrit en local pendant le run (la sortie de rsync
# y passe), livré au dépôt à la sortie — succès, échec ou Ctrl+C.
RESTORE_LOG_DEST=""
BSNG_RESTORE_INTERRUPTED=0
BSNG_RESTORE_SIGNAL=""
BSNG_RESTORE_FLUSHED=0
# Un run qui meurt AVANT d'avoir résolu son snapshot (référence inconnue) n'a
# rien à livrer : un journal d'une ligne dans le dépôt serait du bruit, et le
# message d'erreur est déjà sur la console.
BSNG_RESTORE_RESOLVED=0

_restore_on_signal() {
	BSNG_RESTORE_INTERRUPTED=1
	BSNG_RESTORE_SIGNAL=$1
	exit "${EX_CANCELLED}"
}

_restore_flush_log() {
	((BSNG_RESTORE_FLUSHED != 0)) && return 0
	BSNG_RESTORE_FLUSHED=1
	((BSNG_RESTORE_RESOLVED != 0)) || return 0
	((${OPT_DRY_RUN:-0} == 0)) || return 0
	[[ -n ${RESTORE_LOG:-} && -n ${RESTORE_LOG_DEST:-} ]] || return 0
	_deliver_file "${RESTORE_LOG}" "${RESTORE_LOG_DEST}" ||
		log_warn_row "restore log not copied" \
			"kept in ${RESTORE_LOG}"
	return 0
}

# Taille mesurée par arbre (phase de préparation) : elle sert au pourcentage
# monotone pendant le transfert.
declare -gA RESTORE_SIZE_OF=()

# Résout la référence du snapshot DANS un sous-shell (lister le dépôt prend
# plusieurs secondes en ssh) et rend identifiant et arbre par un fichier d'état.
_restore_resolve() { # $1=référence $2=fichier d'état
	snap_resolve "$1" 1
	printf 'id=%s\nfam=%s\n' "${SNAP_ID}" "${SNAP_FAMILY}" >"$2"
}

_restore_exit() {
	local rc=$?
	# La disposition montée pour la restauration doit être défaite dans TOUS les
	# cas : succès, échec, Ctrl-C.
	layout_umount
	if ((${UI_SPINNER_ACTIVE:-0} != 0)); then
		printf '\r\033[K'
		UI_SPINNER_ACTIVE=0
	fi
	if ((BSNG_RESTORE_INTERRUPTED != 0)); then
		# Une restauration ne se défait pas : on ne supprime rien, on dit ce qui
		# reste sur la cible.
		log_warn_row "restore interrupted" \
			"SIG${BSNG_RESTORE_SIGNAL} — files already restored are kept"
	fi
	_restore_flush_log
	return 0
}

# Vérifie la cible de restauration. Résultat dans RESTORE_TARGET.
# Appeler directement (jamais en substitution de commande).
RESTORE_TARGET=""
restore_target() {
	local to=$1
	local -i in_place=${2:-0}
	if [[ -z ${to} ]]; then
		die "${EX_USAGE}" "restore directory missing (--to)."
	fi
	if ! is_abs "${to}"; then
		die "${EX_USAGE}" "the restore directory must be absolute: ${to}"
	fi
	to=$(realpath -m -- "${to}")
	if [[ ${to} == "/" ]] && ((in_place == 0)); then
		die "${EX_PREFLIGHT}" "restore to / refused without --in-place."
	fi
	if [[ ! -d ${to} ]]; then
		if ((${OPT_MKDIR:-0} != 0)); then
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry "creating the restore directory ${to}"
			else
				mkdir -p -- "${to}"
				_restore_ctx "restore directory created" "${to}"
			fi
		elif [[ -d $(dirname -- "${to}") ]]; then
			# Chemin COMPOSÉ par l'outil, du genre <cible data>/<nom de la racine
			# des données> : son parent existe, et exiger --mkdir pour un dossier
			# que l'on vient de nommer soi-même n'apprend rien à personne.
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry "creating the restore directory ${to}"
			else
				mkdir -- "${to}" 2>/dev/null ||
					die "${EX_PREFLIGHT}" "cannot create ${to}"
				_restore_ctx "restore directory created" "${to}"
			fi
		else
			die "${EX_PREFLIGHT}" "restore directory missing: ${to} (use --mkdir)."
		fi
	fi
	# En --user, la cible doit être écrite par le compte et hors du dépôt : y
	# restaurer écraserait les snapshots qu'on vient de lire, et une cible en
	# lecture seule échouerait fichier par fichier au lieu de le dire une fois.
	if user_mode_on; then
		if [[ ${to} == "${DEST_RAW:-}" || ${to} == "${DEST_RAW:-}/"* ]]; then
			die "${EX_PREFLIGHT}" "restore target ${to} is inside the repository: it would overwrite the snapshots."
		fi
		if ((${OPT_DRY_RUN:-0} == 0)) && [[ ! -w ${to} ]]; then
			die "${EX_PREFLIGHT}" "restore target ${to} is not writable by $(id -un)."
		fi
	fi
	local src
	while IFS= read -r src; do
		if [[ ${to} == "${src}" ]] && ((in_place == 0)); then
			die "${EX_PREFLIGHT}" "restore to ${to}: that is the source itself, use --in-place."
		fi
	done < <(config_sources)
	# Une restauration COMPLÈTE dans un dossier non vide est un piège : d'anciens
	# fichiers survivent, un /boot -> /boot de la machine peut être suivi, et le
	# résultat n'est ni l'ancien système ni le nouveau. Une restauration partielle
	# (--only, --part data) dans un dossier existant reste légitime.
	# « --part all » ne compte comme complète que si l'arbre résolu est system :
	# côté data, « all » ne restaure que la partie data.
	local -i whole=0
	if [[ ${OPT_PART} == "system" ]]; then
		whole=1
	elif [[ ${OPT_PART} == "all" && ${SNAP_FAMILY:-system} == "system" ]]; then
		whole=1
	fi
	if [[ ${to} != "/" ]] && ((in_place == 0)) && ((${OPT_DRY_RUN:-0} == 0)) &&
		[[ -z ${OPT_ONLY:-} ]] && ((whole != 0)) &&
		[[ -d ${to} ]] && [[ -n $(find "${to}" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) ]]; then
		if ((${OPT_FORCE:-0} == 0)); then
			die "${EX_PREFLIGHT}" "restore directory not empty: ${to} — merge would leave stale files. Use --force to accept it, or another --to."
		fi
		log_warn_row "restore directory" "not empty (--force): ${to} — stale files may survive"
	fi
	RESTORE_TARGET=${to}
	return 0
}

# restore_fstab_of SNAP — l'fstab du snapshot, déposé dans un fichier volatil.
# Rend son chemin (vide si le snapshot n'en a pas). Lu par le dépôt, donc valable
# aussi en ssh où rien n'est monté.
restore_fstab_of() {
	local snap=$1 rel tmp
	tmp=$(mktemp "${BSNG_RUN_DIR:-/tmp}/fstab.XXXXXX" 2>/dev/null) || return 0
	# meta/fstab.txt est la copie relevée à la sauvegarde ; system/etc/fstab est le
	# fichier restauré lui-même. Le second sert quand les métadonnées manquent à un
	# snapshot ancien — sans lui, l'outil aplatirait en silence.
	for rel in "${snap}/meta/fstab.txt" "${snap}/system/etc/fstab"; do
		if repo_cat "$(repo_rel "${rel}")" >"${tmp}" 2>/dev/null && [[ -s ${tmp} ]]; then
			printf '%s\n' "${tmp}"
			return 0
		fi
	done
	rm -f -- "${tmp}"
	return 0
}

# restore_meta_file SNAP REL — un fichier de meta/ dans un fichier volatil.
# Vide si absent : l'appelant décide de ce qu'il fait sans lui.
restore_meta_file() {
	local snap=$1 rel=$2 tmp
	tmp=$(mktemp "${BSNG_RUN_DIR:-/tmp}/meta.XXXXXX" 2>/dev/null) || return 0
	if repo_cat "$(repo_rel "${snap}/${rel}")" >"${tmp}" 2>/dev/null && [[ -s ${tmp} ]]; then
		printf '%s\n' "${tmp}"
		return 0
	fi
	rm -f -- "${tmp}"
	return 0
}

# restore_tree SRC_DIR DEST_DIR DESCRIPTION
# Options rsync pour la CIBLE de restauration. La sauvegarde retire déjà -A/-X
# selon la destination ; la restauration ne le faisait pas et échouait en code
# 23 (« set_acl_file_at: Operation not supported ») sur un NFS/CIFS/vfat.
_restore_flags() {
	local path=$1 flags="-aHAX" fs vers
	fs=$(stat -f -c %T -- "${path}" 2>/dev/null) || fs=""
	case ${fs} in
	vfat | exfat | msdos | fuse.sshfs | fuse.rclone*)
		flags="-aH"
		;;
	cifs | smb3 | smbfs)
		# rsync -a demande -o/-g ; sur CIFS le noyau les IGNORE en renvoyant
		# 0 (chown réussit sans effet), donc rsync compterait des
		# propriétaires restaurés qui ne le sont pas. On les retire : les
		# fichiers appartiendront à la session SMB, et c'est dit.
		flags="-aH --no-owner --no-group"
		;;
	nfs | nfs4)
		# Attributs nommés seulement à partir de NFS 4.2. La version se lit sur
		# la monture de la CIBLE : dest_nfs_version interroge DEST_RAW, or une
		# restauration peut viser un autre montage (dépôt local, cible NFS 4.1).
		local mnt_opts rc_mnt=0
		mnt_opts=$(findmnt -n -o OPTIONS -T "${path}" 2>/dev/null) || rc_mnt=$?
		if ((rc_mnt != 0)); then
			# Sans la version, on ne peut pas savoir si `-X` est transportable :
			# le repli est `-aH`, donc des ACL et des attributs étendus RESTENT
			# sur le poste. Le taire faisait une restauration annoncée fidèle.
			log_warn_row "nfs options" \
				"cannot read the mount options of ${path}: restoring with -aH, so ACLs and extended attributes are not carried"
			vers=""
		else
			vers=$(printf '%s\n' "${mnt_opts}" | tr ',' '\n' | sed -n 's/^vers=//p' | head -1) || vers=""
		fi
		case ${vers} in
		4.2 | 4.2.* | 4.[3-9]*) flags="-aHX" ;;
		*) flags="-aH" ;;
		esac
		;;
		*) ;;
	esac
	# Un compte ne peut pas donner un fichier à root : -a demanderait -o/-g, rsync
	# les refuserait à chaque fichier et le bilan mentirait sur la fidélité. Les
	# fichiers restaurés appartiennent à qui les restaure, et c'est dit.
	if user_mode_on; then
		flags+=" --no-owner --no-group"
	fi
	printf '%s\n' "${flags}"
}

# Mêmes lignes libellé/valeur que la sauvegarde : une seule grille pour tout
# l'outil, et le journal reçoit la même phrase que l'écran.
# `log_info` écrit déjà la ligne ET le journal : on lui donne le texte déjà
# aligné sur la grille (libellé sur 48), au lieu d'afficher une seconde fois
# par ui_row — les deux sortaient sur la console.
_restore_ctx() { # $1=libellé $2=valeur
	log_info_row "$1" "$2"
}
_restore_ok() { # $1=libellé $2=bilan
	log_ok_row "$1" "$2"
}

# Compte et volume de la dernière passe rsync écrite au journal de restauration.
# rsync --stats écrit ces deux lignes après le transfert ; on garde les
# dernières rencontrées (le journal est partagé entre les arbres).
_restore_stats() { # $1=journal → « fichiers octets »
	awk '
		/^Number of regular files transferred:/ { n = $NF; gsub(/,/, "", n) }
		/^Total transferred file size:/ { s = $5; gsub(/,/, "", s) }
		END { printf "%d %d\n", n + 0, s + 0 }
	' "${1:-/dev/null}" 2>/dev/null || printf '0 0\n'
}

# Mesure la taille des arbres d'un snapshot, côté dépôt : c'est l'attente
# silencieuse qui précédait le premier octet (un parcours par arbre). Tourne
# sous une seule ligne d'avancement et rend son total par un fichier d'état.
_restore_measure() { # $1=id $2=fichier d'état $3...=arbres
	local id=$1 state=$2
	shift 2
	local fam one
	local -i total=0
	for fam in "$@"; do
		SNAP_FAMILY=${fam}
		if one=$(snap_size_bytes "${id}"); then
			total=$((total + one))
			printf 'fam:%s=%s\n' "${fam}" "${one}" >>"${state}.fams"
		fi
	done
	printf '%s\n' "${total}" >"${state}" 2>/dev/null || true
}

restore_tree() {
	local src=$1
	local dest=$2
	local desc=$3
	if ! repo_dir_exists "$(repo_rel "${src}")"; then
		die "${EX_PREFLIGHT}" "part missing from the snapshot: $(dest_path "${src}")"
	fi
	local -a args
	read -r -a args <<<"$(_restore_flags "${dest}")"
	local -i reduce=0
	[[ ${args[*]} == "-aHAX" ]] || reduce=1
	if [[ ${args[*]} == *--no-owner* ]]; then
		# Deux raisons de ne pas restaurer les propriétaires : un compte ne peut
		# pas donner un fichier à root, une cible CIFS ne sait pas les stocker.
		# Le message suit la raison, sinon il fait chercher un partage SMB absent.
		if user_mode_on; then
			log_info_row "owners" "restored as $(id -un): a --user run cannot give a file to root"
		else
			log_warn_row "CIFS target" "target ${dest}: owners and groups are NOT restored — a CIFS/SMB target cannot store them, so every file will belong to the SMB session"
		fi
	elif ((reduce)); then
		log_info "target ${dest}: options reduced to ${args[*]} (ACL/xattrs cannot be stored)"
	fi
	args+=(--numeric-ids --stats)
	# Toujours : le débit affiché vient de rsync, pas de /proc (aveugle sur les
	# transferts par splice). --progress ne fait plus que le montrer en direct
	# sur la sortie standard.
	args+=(--info=progress2)
	log_info "${desc}"
	ui_kv "from" "$(dest_path "${src}")/"
	ui_kv "to" "${dest}/"
	# --dry-run ne doit rien changer : créer le dossier cible EST une écriture
	# (mesuré : `restore --to … --mkdir --dry-run` laissait le dossier derrière).
	((OPT_DRY_RUN)) || mkdir -p -- "${dest}"
	local rc=0
	# En ssh la source est lue SUR le serveur : un seul transfert, avec les mêmes
	# attributs, sans jamais monter quoi que ce soit.
	local -a netargs=()
	if dest_is_remote; then
		src="$(dest_target "$(repo_rel "${src}")")"
		netargs=(--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" --stderr=errors)
	fi
	# Une restauration dure : elle doit montrer qu'elle avance.
	# La ligne d'avancement lit la progression de rsync dans le journal.
	PROGRESS_FLOW_FROM=rsync
	PROGRESS_COUNT_FROM=rsync
	PROGRESS_RSYNC_LOG=${RESTORE_LOG}
	# LC_ALL=C : les lignes de --stats (« Number of regular files transferred: »)
	# sont traduites sinon, et le bilan relisait du vide (243 files · 15 B).
	ui_run_with_spinner "${desc}" run_cmd "${RESTORE_LOG}" "${desc}" \
		env LC_ALL=C nice -n "${CFG[NICENESS]}" rsync "${args[@]}" "${netargs[@]}" \
		"${src}/" "${dest}/" || rc=$?
	if ((rc == 24)); then
		return 0
	fi
	return "${rc}"
}

# Repose les capacités de fichier relevées par la sauvegarde. Un dépôt NFS
# refuse security.capability, donc rsync les perd en chemin : sans cette étape,
# newuidmap/newgidmap (conteneurs rootless), btop ou rcp reviennent amputés.
# $1 racine du snapshot, $2 racine de restauration (préfixe des chemins absolus)
# _restore_meta_local SNAP REL — chemin LOCAL lisible d'un fichier de meta.
#
# En production, SNAP est un chemin relatif au dépôt : le fichier n'existe pas
# sur le disque, il faut le rapatrier (transport ssh sans montage). En test
# unitaire, SNAP est un chemin ordinaire qui contient déjà le fichier. Les deux
# cas sont légitimes ; ce qui ne l'est pas, c'est de conclure « rien à faire »
# parce qu'un chemin local n'existe pas.
#
# Écrit le chemin sur la sortie standard. Code 1 : le fichier n'est pas là.
_restore_meta_local() {
	local snap=$1 rel=$2
	if [[ -f ${snap}/${rel} ]]; then
		printf '%s\n' "${snap}/${rel}"
		return 0
	fi
	if declare -F dest_is_remote >/dev/null && declare -F repo_get >/dev/null && dest_is_remote; then
		local tmp
		tmp=$(mktemp --tmpdir bsng-meta.XXXXXX) || return 1
		repo_get "${snap}/${rel}" "${tmp}" && printf '%s\n' "${tmp}" && return 0
		rm -f -- "${tmp}"
	fi
	return 1
}

restore_capabilities() {
	local snap=$1 dest=$2
	# Le fichier vit dans le DÉPÔT : en transport ssh sans montage, aucun chemin
	# local n'existe. Un test -f local rendait donc « rien à réappliquer » sur une
	# sauvegarde qui portait des capacités — une perte silencieuse.
	local caps
	caps=$(_restore_meta_local "${snap}" meta/capabilities.txt) || return 0
	if ((${OPT_DRY_RUN:-0} != 0)); then
		local -i planned=0
		planned=$(grep -c '^/' "${caps}" 2>/dev/null || true)
		ui_dry "reapplying file capabilities ($(plural "${planned}" "recorded entry" "recorded entries"))"
		return 0
	fi
	if ! have_cmd setcap; then
		log_warn_row "capabilities" "file capabilities not reapplied (${caps})"
		return 0
	fi
	local line path cap target
	local -i applied=0 failed=0 missing=0
	while IFS= read -r line; do
		if [[ -z ${line} || ${line} != *" "* ]]; then
			continue
		fi
		# getcap imprime « CHEMIN CAPS=ep » : les capacités sont le dernier champ
		cap=${line##* }
		path=${line% *}
		target=${dest%/}${path}
		if [[ ! -e ${target} ]]; then
			missing=$((missing + 1))
			continue
		fi
		if setcap "${cap}" "${target}" 2>/dev/null; then
			applied=$((applied + 1))
		else
			failed=$((failed + 1))
		fi
	done <"${caps}"
	# Le compte n'est PAS annoncé ici : le bloc de fin le dit une seule fois
	# (« capabilities  13 binaries reapplied »). Seul l'échec parle sur place,
	# parce que le bloc ne le porte pas.
	RESTORE_CAPS_APPLIED=${applied}
	if ((failed > 0)); then
		log_warn_row "capabilities" "$(plural "${applied}" "reapplied" "reapplied"), $(plural "${failed}" "failed" "failed") (target filesystem?)"
	fi
	if ((missing > 0)) && [[ -z ${OPT_ONLY:-} ]]; then
		# Deux colonnes, comme tout le reste du run. Et pas pour une sélection
		# de chemins : restaurer `--only etc/ssh/sshd_config` laisse par
		# construction onze autres binaires « absents de la restauration », ce
		# qui n'apprend rien sur la restauration demandée.
		log_info_row "capabilities" "not reapplied: $(plural "${missing}" "missing file" "missing files") from the restore"
	fi
	[[ ${caps} == "${snap}"/* ]] || rm -f -- "${caps}"
	return 0
}

# Restaure un seul chemin (relatif à la racine du snapshot).
# Étiquettes SELinux. Elles ne sont pas archivées fichier par fichier : la
# politique les recalcule. Ce qui est rejoué ici, c'est le rappel du relabeling
# et l'import des règles locales — jamais exécuté d'office, car `semanage
# import` modifie la politique du système entier.
restore_selinux() {
	local snap=$1 dest=$2
	local meta="${snap}/meta/selinux"
	# En ssh, ${snap} est un chemin du SERVEUR : `[[ -d ]]` répondait non, et ce
	# bloc sortait en silence — ni règles à réimporter, ni relabel, ni
	# avertissement, sur une machine où SELinux est actif. On interroge donc le
	# dépôt — mais seulement si le chemin EST dans le dépôt : hors de lui,
	# `repo_rel` refuse (code 2, à raison), et un appel direct sur un dossier
	# fabriqué doit continuer de fonctionner.
	if [[ -d ${meta} ]]; then
		: # vue locale
	elif [[ -n ${DEST_RAW:-} && ${meta} == "${DEST_RAW}"/* ]]; then
		repo_dir_exists "$(repo_rel "${meta}")" || return 0
	else
		return 0
	fi
	if ! selinux_enabled; then
		log_info "SELinux inactive on this machine: the snapshot's labels are not reapplied"
		return 0
	fi
	local has_semanage=0
	if [[ -s ${meta}/semanage.txt ]]; then
		has_semanage=1
	elif [[ -n ${DEST_RAW:-} && ${meta} == "${DEST_RAW}"/* ]] &&
		repo_file_exists "$(repo_rel "${meta}/semanage.txt")"; then
		has_semanage=1
	fi
	if ((has_semanage != 0)); then
		if have_cmd semanage; then
			log_warn_row "SELinux" "semanage import -f ${meta}/semanage.txt (not run: the policy is global)"
		else
			log_warn_row "SELinux" "semanage missing: local SELinux rules to re-import from ${meta}/semanage.txt"
		fi
	fi
	if ! have_cmd restorecon; then
		log_warn_row "SELinux" "restorecon missing: restored files keep the default label of their parent"
		return 0
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		log_info "SELinux relabel planned (restorecon -R ${dest})"
		return 0
	fi
	if ! is_true "${CFG[SELINUX_RELABEL]:-false}"; then
		log_info "SELinux labels not reapplied: SELINUX_RELABEL=true (or restorecon -R ${dest})"
		return 0
	fi
	if restorecon -R "${dest}" >/dev/null 2>&1; then
		log_ok "SELinux labels reapplied on ${dest}"
	else
		log_warn_row "SELinux" "restorecon failed on ${dest}: check the policy before booting it"
	fi
	return 0
}

# Relabeling par la cible elle-même. Sur une distribution étiquetée, le fichier
# /.autorelabel fait relabeller tout le système au démarrage suivant, avec SA
# politique et ses file_contexts — ce que restorecon -R lancé depuis la machine
# vivante ne peut pas faire (il applique la politique du système en cours).
# Posé seulement si la source était étiquetée, que la cible ressemble à une
# racine système, qu'elle n'est pas le système en cours et qu'elle porte l'unité
# qui sait lire ce fichier.
restore_autorelabel() {
	local snap=$1 dest=$2
	_restore_meta_local "${snap}" meta/selinux/status.txt >/dev/null || return 0
	local root=${dest%/}
	[[ -d ${root}/etc && -d ${root}/usr ]] || return 0
	if [[ -z ${root} ]]; then
		log_info "restore into /: to relabel, create /.autorelabel then reboot"
		return 0
	fi
	local marker="${root}/.autorelabel"
	if [[ -e ${marker} ]]; then
		log_info "the target already carries ${marker}: the next boot will relabel"
		return 0
	fi
	local unit
	for unit in 		usr/lib/systemd/system/selinux-autorelabel.service 		lib/systemd/system/selinux-autorelabel.service; do
		[[ -f ${root}/${unit} ]] || continue
		if ((${OPT_DRY_RUN:-0} != 0)); then
			log_info "dry run: would write ${marker} (relabel at the target's next boot)"
			return 0
		fi
		if : >"${marker}" 2>/dev/null; then
			log_ok "SELinux labels handed to the target: ${marker} (relabel at its next boot)"
		else
			log_warn_row "SELinux" "cannot write ${marker}: relabel by hand before booting it"
		fi
		return 0
	done
	log_info "target is labeled but has no selinux-autorelabel.service: labels left at their default"
	return 0
}

restore_one() {
	local snap=$1
	local part_root=$2
	local rel=$3
	local dest=$4

	if [[ ${rel} == /* ]]; then
		rel=${rel#/}
	fi
	# refuse uniquement un composant '..' (un fichier nommé 'a..b' reste valide)
	if [[ /${rel}/ == */../* ]]; then
		die "${EX_USAGE}" "path refused (.. component): ${rel}"
	fi
	if ! repo_file_exists "$(repo_rel "${part_root}")/${rel}" &&
		! repo_dir_exists "$(repo_rel "${part_root}")/${rel}"; then
		die "${EX_PREFLIGHT}" "path missing from the snapshot: ${rel}"
	fi
	local -a args
	read -r -a args <<<"$(_restore_flags "${RESTORE_TARGET:-${dest}}")"
	args+=(--numeric-ids -R)
	log_info_row "targeted restore" "${rel} → ${dest}/"
	local rc=0
	local -a netargs=()
	local src="${part_root}/./${rel}"
	if dest_is_remote; then
		src="$(dest_target "$(repo_rel "${part_root}")")/./${rel}"
		netargs=(--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" --stderr=errors)
	fi
	run_cmd "${RESTORE_LOG}" "restore of ${rel}" nice -n "${CFG[NICENESS]}" \
		rsync "${args[@]}" "${netargs[@]}" "${src}" "${dest}/" || rc=$?
	return "${rc}"
}

# Racine d'un snapshot data : meta/root.conf, écrit à la sauvegarde.
#
# Sans ce fichier, la destination ne se déduit pas : deviner /home restaurerait
# au mauvais endroit un snapshot venu d'un DATA_ROOT=/srv, et sans un mot.
RESTORE_DATA_ROOT=""
restore_data_root() {
	local snap=$1 text root
	text=$(repo_cat "$(repo_rel "${snap}/meta/root.conf")" 2>/dev/null) || text=""
	root=$(printf '%s\n' "${text}" | sed -n 's/^DATA_ROOT=//p' | head -n1)
	if [[ -z ${root} ]]; then
		die "${EX_PREFLIGHT}" "snapshot has no recorded data root (meta/root.conf: DATA_ROOT= is missing): refusing to guess where its trees belong. Take a new data snapshot with this version; --to is not enough, the snapshot does not say where its paths start."
	fi
	if ! is_abs "${root}"; then
		die "${EX_PREFLIGHT}" "snapshot records an invalid data root (meta/root.conf): ${root}"
	fi
	RESTORE_DATA_ROOT=${root}
	RESTORE_DATA_ROOT=${RESTORE_DATA_ROOT%/}
	[[ -n ${RESTORE_DATA_ROOT} ]] || RESTORE_DATA_ROOT=/
	return 0
}

# Entrées du snapshot data, relatives à RESTORE_DATA_ROOT. La liste écrite à la
# sauvegarde fait foi ; à défaut (root.conf d'une version antérieure), ce que
# l'arbre contient la donne.
declare -ga RESTORE_DATA_ENTRIES=()
restore_data_entries() {
	local snap=$1 text line type name
	RESTORE_DATA_ENTRIES=()
	text=$(repo_cat "$(repo_rel "${snap}/meta/root.conf")" 2>/dev/null) || text=""
	line=$(printf '%s\n' "${text}" | sed -n 's/^DATA_PATHS=//p' | head -n1)
	if [[ -n ${line} ]]; then
		local -a raw=()
		read -r -a raw <<<"${line}"
		local r
		for r in "${raw[@]}"; do
			[[ -n ${r} ]] && RESTORE_DATA_ENTRIES+=("$(data_entry_norm "${r}")")
		done
		return 0
	fi
	while IFS=$'\t' read -r type name; do
		[[ ${type} == d && -n ${name} ]] && RESTORE_DATA_ENTRIES+=("${name}")
	done < <(repo_list "$(repo_rel "${snap}/data")")
	return 0
}

cmd_restore() {
	require_admin_or_user
	need_cmd rsync
	need_cmd findmnt

	ctx_load

	if user_mode_on; then
		# Un compte restaure des données, pas une machine : le système, les
		# montages de l'image et le relabeling SELinux ne sont pas de son ressort,
		# et les demi-mesures (restaurer /etc en tant que compte) n'ont pas de
		# sens.
		case ${OPT_PART:-} in
		system)
			die "${EX_USAGE}" "--user restores data only: --part system needs root."
			;;
		all)
			die "${EX_USAGE}" "--user restores data only: --part all carries the system tree too (use --part data)."
			;;
		*) ;;
		esac
		if ((${OPT_IN_PLACE:-0} != 0)); then
			die "${EX_USAGE}" "--user: --in-place restores over the recorded root of the tree — give --to instead."
		fi
	fi

	# Le journal s'ouvre AVANT la première ligne. Ouvert plus tard, il laissait
	# hors du journal livré le titre de début et la ligne du transport — le
	# fichier commençait à « from », sans dire quand le run avait commencé ni
	# par où il parlait au dépôt. Rien n'est écrit sur le dépôt ici : le
	# fichier est local au run et n'y est livré qu'à la sortie.
	local runid run_dir=""
	runid=$(snap_ts)
	RESTORE_LOG_DEST=${LOG_DIR}/restore-${runid}.log
	if ((${OPT_DRY_RUN:-0} == 0)); then
		run_dir=$(bsng_run_dir) || run_dir=""
	fi
	if [[ -n ${run_dir} ]]; then
		RESTORE_LOG=${run_dir}/restore-${runid}.log
	else
		RESTORE_LOG=${RESTORE_LOG_DEST}
	fi
	log_open "${RESTORE_LOG}" noshare
	trap '_restore_exit' EXIT
	trap '_restore_on_signal INT' INT
	trap '_restore_on_signal TERM' TERM

	# Même cadre que la sauvegarde : deux horodatages, la durée se lit sans
	# calcul, et un run qui échoue juste après dit quand même quand il a
	# commencé. Le bloc de contexte vient après une ligne vide, comme en backup.
	local started_local
	local -i run_start=${SECONDS}
	started_local=$(now_local)
	log_title "${BSNG_APP} ${BSNG_VERSION} — start ${started_local}"
	ui_blank

	dest_verify_identity

	if ((${OPT_DELETE:-0} != 0)); then
		die "${EX_USAGE}" "--delete is not supported in restore; it is supported in backup only"
	fi
	if [[ -n ${OPT_ONLY:-} ]]; then
		case ${OPT_PART:-} in
		system | data) ;;
		*)
			die "${EX_USAGE}" "--only needs --part system or --part data: the path is relative to the root of the tree it names (/ for system, DATA_ROOT for data)."
			;;
		esac
	fi
	if [[ -n ${OPT_SOURCE:-} && ${OPT_PART} != "data" ]]; then
		die "${EX_USAGE}" "--source only applies to --part data."
	fi

	local id snap
	# 2e argument : « --part all » doit pouvoir résoudre un identifiant présent
	# dans les DEUX arbres (il en restaure un de chaque) au lieu de le refuser.
	# La ligne vient de la CONFIGURATION, pas d'une sonde : `dest_check_transport`
	# ouvre une session ssh (et son coût se payait avant la première ligne, sans
	# rien à lire). Le contrôle lui-même rejoint la phase de préparation.
	case $(dest_transport) in
	ssh) _restore_ctx "transport (ssh)" "${CFG[SSH_HOST]:-}" ;;
	*) _restore_ctx "transport (local)" "${DEST_RAW}" ;;
	esac
	# La résolution interroge le dépôt : sous une ligne d'avancement, plutôt que
	# plusieurs secondes d'écran figé juste après la ligne « transport ».
	local rs_state rs_out rc_res=0
	rs_state=$(mktemp) || rs_state=""
	rs_out=$(mktemp) || rs_out=""
	if [[ -n ${rs_state} && -n ${rs_out} ]]; then
		UI_SPIN_BYTES=0
		ui_spin_capture "repository" "${rs_out}" \
			_restore_resolve "${OPT_SNAPSHOT}" "${rs_state}" || rc_res=$?
		UI_SPIN_BYTES=1
		[[ -s ${rs_out} ]] && cat -- "${rs_out}"
	fi
	rm -f -- "${rs_out}"
	if ((rc_res != 0)); then
		rm -f -- "${rs_state}"
		exit "${rc_res}"
	fi
	while IFS='=' read -r need_k need_v; do
		case ${need_k} in
		id) SNAP_ID=${need_v} ;;
		fam) SNAP_FAMILY=${need_v} ;;
		*) : ;;
		esac
	done <"${rs_state}"
	rm -f -- "${rs_state}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")
	# À partir d'ici le run a un sujet : son journal mérite d'être livré même
	# s'il échoue en préflight.
	BSNG_RESTORE_RESOLVED=1

	# Progression live, comme pendant une sauvegarde : un fichier volatile
	# local que `tail -f` suit. Restaurer un arbre complet dure, et le seul
	# chrono ne dit pas où l'on en est.
	PROGRESS_FILE=""
	local pdir=""
	if pdir=$(bsng_run_dir); then
		PROGRESS_FILE="${pdir}/${id}.restore.progress"
		: >"${PROGRESS_FILE}" 2>/dev/null || PROGRESS_FILE=""
		# Même partage que pendant une sauvegarde : le groupe de journaux doit
		# pouvoir suivre le fichier, sinon `tail -f` sur la ligne annoncée
		# répond « Permission denied » à l'utilisateur qui a lancé le run.
		[[ -n ${PROGRESS_FILE} ]] && _run_file_share "${PROGRESS_FILE}"
	fi

	# en ssh les journaux du dépôt se créent par le transport
	if dest_is_remote; then
		repo_mkdir "${LOG_DIR}" 700 || log_warn_row "log directory" "inaccessible: $(dest_path "${LOG_DIR}")"
	else
		mkdir -p -- "${LOG_DIR}"
	fi


	# Chaque famille a SON arbre, et la partie porte le nom de l'arbre : system
	# dans snapshots/system, data dans snapshots/data. Une partie explicite
	# choisit donc l'arbre. « --part all » restaure tout ce que porte cet
	# identifiant, arbre par arbre. Sans --part, snap_resolve a déjà refusé (4)
	# quand l'identifiant existe des deux côtés : deviner l'arbre serait pire
	# que le demander.
	local -a fams=()
	if [[ ${OPT_PART} == "all" ]]; then
		SNAP_FAMILY=system
		snap_ref_has "${id}" && fams+=(system)
		SNAP_FAMILY=data
		snap_ref_has "${id}" && fams+=(data)
		((${#fams[@]} > 0)) || fams=(system)
	else
		fams=("${SNAP_FAMILY}")
	fi

	# En-tête : les mêmes lignes libellé/valeur que la sauvegarde, plutôt qu'une
	# phrase à rallonge qui mélange l'identifiant et un chemin.
	local from_row family_label
	if ((${#fams[@]} == 1)); then
		SNAP_FAMILY=${fams[0]}
		from_row=$(snap_dir "${id}")
	else
		from_row=$(dirname -- "$(dirname -- "$(snap_dir "${id}")")")
	fi
	# `IFS=', '` ne joint qu'avec son PREMIER caractère : il rendait « system,data ».
	family_label=$(printf '%s, ' "${fams[@]}")
	family_label=${family_label%, }
	# Le transport D'ABORD, comme pour la sauvegarde : on atteint le dépôt par un
	# transport, puis on nomme le chemin. Sans cette ligne, un run ssh faisait
	# croire à un chemin local.
	_restore_ctx "from" "${from_row}"
	_restore_ctx "host" "${HOST_SAFE}"
	_restore_ctx "snapshot" "${id}"
	_restore_ctx "trees" "${family_label}"
	local target_row=""
	if [[ -n ${OPT_TO:-} ]]; then
		target_row=${OPT_TO}
	else
		local -a dirs=()
		for fam in "${fams[@]}"; do
			case ${fam} in
			system) dirs+=("${CFG[RESTORE_DIR_SYSTEM]}") ;;
			data) dirs+=("${CFG[RESTORE_DIR_DATA]}") ;;
			*) : ;;
			esac
		done
		local one
		# Une cible par arbre, jointes par « , » — l'IFS par défaut ne joint
		# qu'avec son PREMIER caractère : `${dirs[*]}` avec IFS=', ' rendait
		# « a,b », sans l'espace demandé par la grille.
		for one in "${dirs[@]}"; do
			target_row+="${target_row:+, }${one}"
		done
	fi
	RESTORE_TARGET_ROW=${target_row}
	_restore_ctx "target" "${target_row}"
	[[ -n ${PROGRESS_FILE} ]] && _restore_ctx "progress" "$(progress_follow_cmd "${PROGRESS_FILE}")"

	# La partie system a pu être écrite sans les arbres déjà couverts par la
	# partie data : restaurer `system` seul donnerait un système sans /home.
	# Quand les DEUX arbres sont restaurés, l'avertissement n'a plus d'objet :
	# /home revient par la partie data. Et sous --only, il n'a pas de sens non
	# plus : on redemande UN chemin, pas un système — l'avertissement parlait
	# d'arbres entiers à quelqu'un qui vient de nommer un fichier.
	if [[ -z ${OPT_ONLY:-} ]] &&
		[[ " ${fams[*]} " == *" system "* && " ${fams[*]} " != *" data " ]]; then
		SNAP_FAMILY=system
		local excluded
		excluded=$(snap_manifest_get "${id}" SYSTEM_EXCLUDES 2>/dev/null || true)
		if [[ -n ${excluded} ]]; then
			log_warn_row "system part only" \
				"no ${excluded} trees in it (they are in the ${excluded} part) — also restore --part ${excluded} to get them back"
		fi
	fi

	# --to avec plusieurs cibles n'a pas de sens
	if [[ -n ${OPT_TO:-} && ${OPT_PART} == "all" ]]; then
		die "${EX_USAGE}" "--to cannot be used with --part all (system and data go into different directories)."
	fi

	local part rc=0 system_dest="" fam
	# L'espace de la cible : un rsync qui tombe en ENOSPC laisse une restauration
	# partielle sans que personne ne l'ait annoncé. On le dit avant, en sommant
	# la taille des arbres réellement restaurés.
	if ((${OPT_DRY_RUN:-0} == 0)); then
		# Une seule étape chronométrée : c'est ici qu'on attendait sans rien
		# dire, le temps de mesurer les arbres du snapshot sur le dépôt.
		local t_prep=${SECONDS} prep_state prep_out rc_prep=0
		prep_state=$(mktemp) || prep_state=""
		prep_out=$(mktemp) || prep_out=""
		if [[ -n ${prep_state} && -n ${prep_out} ]]; then
			# Le contrôle du transport (une session ssh) se paie ici, sous la
			# ligne d'avancement, au lieu de bloquer avant le premier affichage.
			dest_check_transport 2>/dev/null || true
			UI_SPIN_BYTES=0
			ui_spin_capture "preparation" "${prep_out}" \
				_restore_measure "${id}" "${prep_state}" "${fams[@]}" || rc_prep=$?
			UI_SPIN_BYTES=1
			[[ -s ${prep_out} ]] && cat -- "${prep_out}"
		fi
		rm -f -- "${prep_out}"
		local need avail one
		need=$(cat -- "${prep_state}" 2>/dev/null) || need=0
		# Taille par arbre : elle sert au pourcentage monotone du transfert.
		if [[ -s ${prep_state}.fams ]]; then
			while IFS='=' read -r one need_fam; do
				case ${one} in
				fam:*) RESTORE_SIZE_OF["${one#fam:}"]=${need_fam} ;;
				*) : ;;
				esac
			done <"${prep_state}.fams"
		fi
		rm -f -- "${prep_state}.fams"
		rm -f -- "${prep_state}"
		[[ ${need} =~ ^[0-9]+$ ]] || need=0
		if [[ -n ${OPT_TO:-} && -d ${OPT_TO} ]]; then
			avail=$(df -P -B1 --output=avail -- "${OPT_TO}" 2>/dev/null | tail -1 | tr -d ' ') || avail=""
			if [[ ! ${avail} =~ ^[0-9]+$ ]]; then
				# La garde d'espace ne peut PAS se prononcer. Le dire : sans cela,
				# « target, size and space ready » s'affichait quand même, et le
				# manque de place apparaissait en plein rsync, des heures plus tard.
				log_warn_row "free space" "cannot measure the space left on ${OPT_TO}: restoring without that check"
			fi
			if [[ ${avail} =~ ^[0-9]+$ ]] && ((need > avail)); then
				local msg
				msg="not enough space in ${OPT_TO}: $(fmt_bytes "${need}") to restore, $(fmt_bytes "${avail}") available"
				if ((${OPT_FORCE:-0} != 0)); then
					log_warn_row "disk space" "${msg} — continuing (--force)"
				else
					die "${EX_PREFLIGHT}" "${msg}. Free some space, point --to elsewhere, or use --force to try anyway."
				fi
			fi
		fi
		_restore_ok "preparation" \
			"target, size and space ready · $(fmt_duration $((SECONDS - t_prep)))"
	fi
	for fam in "${fams[@]}"; do
		# Pose explicite : on restaure CET arbre (chemin, parties, manifeste).
		SNAP_FAMILY=${fam}
		snap=$(snap_dir "${id}")
		local -a parts=()
		if [[ ${OPT_PART} == "all" ]]; then
			case ${SNAP_FAMILY} in
			system) parts=(system) ;;
			data) parts=(data) ;;
			*) ;;
			esac
		else
			parts=("${OPT_PART}")
		fi
		for part in "${parts[@]}"; do
			# en mode 'all', une partie absente du snapshot est signalée puis ignorée ;
			# en mode explicite (--part X), son absence est une erreur.
			# En ssh, ${snap}/${part} est un chemin du MONTAGE local : absent par
			# construction dans le mode sans montage. Le tester localement faisait
			# sauter la partie system en silence, avec un code de sortie 0.
			if [[ ${OPT_PART} == "all" ]] && ! repo_dir_exists "$(repo_rel "${snap}/${part}")"; then
				log_warn_row "part ${part}" "missing from snapshot ${id}, skipped"
				continue
			fi
			# --only sur la partie data : UN fichier ou UN dossier, chemin
			# relatif à la racine des données du snapshot (`data/<rel>`). Traité
			# avant le case, pour deux raisons : un chemin nommé n'a pas à
			# figurer dans DATA_PATHS, et la sélection des arbres — qui décide
			# quelle cible reçoit quel arbre — ne le concerne pas. C'est le
			# pendant exact de `restore_one …/system` plus bas.
			if [[ ${part} == data && -n ${OPT_ONLY:-} ]]; then
				local only_to=${OPT_TO:-${CFG[RESTORE_DIR_DATA]}}
				if ((${OPT_IN_PLACE:-0} != 0)); then
					# EN PLACE : la cible est la racine de données ENREGISTRÉE
					# dans le snapshot, puisque c'est elle que le chemin nomme.
					# Écrire ailleurs laisserait croire à une restauration faite.
					restore_data_root "${snap}"
					only_to=${RESTORE_DATA_ROOT}
				fi
				restore_target "${only_to}" "${OPT_IN_PLACE:-0}"
				local t_only=${SECONDS}
				PROGRESS_TOTAL_BYTES=${RESTORE_SIZE_OF[data]:-0}
				restore_one "${snap}" "${snap}/data" "${OPT_ONLY}" "${RESTORE_TARGET}" || rc=$?
				if ((rc == 0 && OPT_DRY_RUN == 0)); then
					local st nf nsz
					st=$(_restore_stats "${RESTORE_LOG}")
					nf=${st% *} nsz=${st#* }
					_restore_ok "data restore (${OPT_ONLY})" "$(plural "${nf}" "file" "files") · $(fmt_bytes "${nsz}") · $(fmt_duration $((SECONDS - t_only)))"
					ui_blank
				fi
				continue
			fi
			case ${part} in
			system)
				restore_target "${OPT_TO:-${CFG[RESTORE_DIR_SYSTEM]}}" "${OPT_IN_PLACE:-0}"
				local dest_root=${RESTORE_TARGET}
				system_dest=${dest_root}
				# La sauvegarde est une image FICHIER : sans décision explicite, une
				# restauration dans un dossier aplatit /boot/efi, /home, /var… On lit
				# l'fstab du snapshot et on annonce — puis on monte si l'opérateur valide.
				local fstab_snap mounts_snap storage_snap
				if ((OPT_IN_PLACE)); then
					# Restaurer sur / : les partitions de l'fstab sont celles qui sont DÉJÀ
					# montées. Les remonter n'a pas de sens ; l'arbre est fidèle par
					# construction puisque rsync écrit au travers des montages.
					log_info "in-place restore: the layout is already that of the running system, nothing to mount"
				elif [[ -n ${OPT_ONLY:-} ]]; then
					# Une sélection de chemins ne reconstitue pas un système : rsync
					# dépose les fichiers demandés sous la cible, en chemins ordinaires.
					# Il n'y a donc aucune partition à remonter, aucune disposition à
					# proposer, et rien qui puisse s'aplatir — la question « the restore
					# will be FLAT » posée pour un seul fichier n'avait pas d'objet.
					# Rien à dire ici : la ligne « targeted restore » du transfert nomme
					# déjà le chemin et la cible. Le silence est la bonne réponse.
					:
				else
					fstab_snap=$(restore_fstab_of "${snap}")
					mounts_snap=$(restore_meta_file "${snap}" "meta/mounts.txt")
					storage_snap=$(restore_meta_file "${snap}" "meta/storage.txt")
					if [[ -n ${fstab_snap} ]]; then
						restore_layout "${fstab_snap}" "${dest_root}" "${snap}/system" "${mounts_snap}" "${storage_snap}" || true
						rm -f -- "${fstab_snap}" "${mounts_snap}" "${storage_snap}"
						# Rien n'a été monté : l'arbre est plat, mais son fstab décrit
						# encore les systèmes de fichiers d'origine. Le dire ici, avant
						# que l'opérateur ne démarre dessus.
						if ((${#_LAYOUT_MOUNTS[@]} == 0)) && ((${OPT_DRY_RUN:-0} == 0)); then
							log_warn_row "flattened restore" \
								"/etc/fstab still describes the original filesystems — fix it before booting this tree"
						fi
					fi
				fi
				if [[ -n ${OPT_ONLY:-} ]]; then
					restore_one "${snap}" "${snap}/system" "${OPT_ONLY}" "${dest_root}" || rc=$?
				else
					local t_tree=${SECONDS}
					PROGRESS_TOTAL_BYTES=${RESTORE_SIZE_OF[system]:-0}
					restore_tree "${snap}/system" "${dest_root}" "system restore" || rc=$?
					if ((rc == 0 && OPT_DRY_RUN == 0)); then
						local st nf nsz
						st=$(_restore_stats "${RESTORE_LOG}")
						nf=${st% *} nsz=${st#* }
						_restore_ok "system restore" "$(plural "${nf}" "file" "files") · $(fmt_bytes "${nsz}") · $(fmt_duration $((SECONDS - t_tree)))"
						ui_blank
					fi
				fi
				# Une partition recréée porte un UUID neuf : sans réécriture, le
				# système restauré ne redémarrerait pas. L'original est conservé.
				if ((rc == 0)); then
					layout_rewrite_fstab "${dest_root}/etc" || rc=$?
					# Réécrire l'fstab ne suffit PAS quand la racine change de support
					# (LVM → partition, partition → LVM, conteneur chiffré). Le noyau
					# reçoit son root= du chargeur, et l'initramfs doit savoir ouvrir le
					# support : trois fichiers que l'fstab ne pilote pas.
					if ((${_LAYOUT_ROOT_REWRITTEN:-0} != 0)); then
						if [[ -s ${dest_root}/etc/crypttab ]]; then
							# Chiffré : le cas le plus dur. L'en-tête LUKS n'est pas dans la
							# sauvegarde — on sauvegarde des FICHIERS, pas un conteneur — donc
							# l'UUID du nouveau conteneur est inconnu de crypttab et de root=.
							log_warn_row "boot" "encrypted root on a new medium: the LUKS header is NOT in the backup (files only). Recreate the container, report its UUID in etc/crypttab and root=, regenerate the initramfs (crypt hook) — from inside the chroot"
						else
							log_warn_row "boot" "the root moves to a new medium: fstab is rewritten, but NOT the bootloader's root=, nor the initramfs, nor lvm.conf — fix these in the chroot before booting"
						fi
					fi
				fi
				;;
			data)
				local rel tree dest srcpath
				local -a selected=()
				# La racine du SNAPSHOT, jamais celle de la configuration : un
				# snapshot pris avec DATA_ROOT=/srv doit atterrir sous /srv,
				# même si la machine lit aujourd'hui une autre racine.
				restore_data_root "${snap}"
				restore_data_entries "${snap}"
				if [[ -n ${OPT_SOURCE:-} ]]; then
					# « ./alice » et « alice/ » valent « alice » : la comparaison
					# porte sur la forme canonique, comme partout ailleurs.
					local want=${OPT_SOURCE}
					[[ ${want} == /* ]] || want=$(data_entry_norm "${want}")
					for rel in "${RESTORE_DATA_ENTRIES[@]}"; do
						srcpath=${RESTORE_DATA_ROOT}
						[[ ${rel} == "." ]] || srcpath+="/${rel}"
						if [[ ${want} == "${srcpath}" || ${want} == "${rel}" ]]; then
							selected+=("${rel}")
						fi
					done
					if ((${#selected[@]} == 0)); then
						die "${EX_USAGE}" "source not in this snapshot: ${OPT_SOURCE} (recorded entries: ${RESTORE_DATA_ENTRIES[*]})"
					fi
				else
					selected=("${RESTORE_DATA_ENTRIES[@]}")
				fi
				if ((${#selected[@]} == 0)); then
					# --part data demandé explicitement : « rien restauré » n'est
					# pas un succès. Un script ou un opérateur lirait rc=0 comme
					# « les données sont revenues ». Avec --part all, l'absence de
					# cet arbre dans ce snapshot est normale, d'où le WARN.
					if [[ ${OPT_PART} == data ]]; then
						die "${EX_PREFLIGHT}" "no data path recorded in this snapshot: nothing would be restored (meta/root.conf has no DATA_PATHS=). Restore the system part, or take a new data snapshot."
					fi
					log_warn_row "data part" "no data path recorded in this snapshot, part skipped"
					continue
				fi
				# Plusieurs entrées dans un même --to mélangeraient leurs arbres.
				if [[ -n ${OPT_TO:-} ]] && ((${#selected[@]} > 1)); then
					die "${EX_USAGE}" "--to with $(plural "${#selected[@]}" "data path" "data paths"): restore one entry at a time with --source, or without --to (one target per entry)."
				fi
				for rel in "${selected[@]}"; do
					# Le snapshot range les arbres sous leur chemin RELATIF :
					# data/ pour la racine elle-même, data/<rel> sinon.
					if [[ ${rel} == "." ]]; then
						tree=data
						srcpath=${RESTORE_DATA_ROOT}
						dest=${RESTORE_DATA_ROOT}
					else
						tree="data/${rel}"
						srcpath="${RESTORE_DATA_ROOT}/${rel}"
						dest="${RESTORE_DATA_ROOT}/${rel}"
					fi
					if [[ -n ${OPT_TO:-} ]]; then
						dest=${OPT_TO}
						# « --to » sur une racine système DÉJÀ RESTAURÉE : les données
						# reprennent leur chemin absolu dans cette racine. Les poser à plat
						# donnerait un système où /home/user1 n'existe pas — c'est-à-dire
						# une restauration qui a l'air complète et ne l'est pas.
						if [[ -d ${dest}/etc && -d ${dest}/usr ]]; then
							dest="${dest%/}${RESTORE_DATA_ROOT}"
							[[ ${rel} == "." ]] || dest="${dest}/${rel}"
							_restore_ctx "data laid under" "${dest}"
							# Le système restauré n'a PAS de /home : par construction, la
							# partie system l'exclut. Exiger --mkdir pour un répertoire que
							# l'outil vient lui-même de rendre nécessaire serait absurde.
							if ((${OPT_DRY_RUN:-0} != 0)); then
								ui_dry "creating the data directory ${dest}"
							else
								mkdir -p -- "${dest}"
							fi
						fi
					elif ((${OPT_IN_PLACE:-0} != 0)); then
						# EN PLACE, et demandé comme tel : les données reprennent
						# leur chemin d'origine.
						dest=${RESTORE_DATA_ROOT}
						[[ ${rel} == "." ]] || dest="${dest}/${rel}"
					else
						# Sans --to ni --in-place, on construit une IMAGE : la
						# partie data va dans son propre répertoire
						# (RESTORE_DIR_DATA). Prendre la racine de données du
						# snapshot comme cible écrivait dans l'arbre VIVANT — refusé
						# quand c'est aussi une source configurée, mais accepté en
						# silence dès que la configuration a changé de racine.
						dest=${CFG[RESTORE_DIR_DATA]}
						[[ ${rel} == "." ]] || dest="${dest}/${rel}"
					fi
					if ! repo_dir_exists "$(repo_rel "${snap}/${tree}")"; then
						# Même règle : demandé nommément, l'absence est une erreur.
						if [[ ${OPT_PART} == "${tree}" ]]; then
							die "${EX_PREFLIGHT}" "part missing from the snapshot: ${tree} (${snap}) — nothing would be restored. List the snapshot to see what it holds."
						fi
						log_warn_row "part" "part missing from the snapshot: ${tree}, skipped"
						continue
					fi
					restore_target "${dest}" "${OPT_IN_PLACE:-0}"
					dest=${RESTORE_TARGET}
					local t_tree=${SECONDS}
					PROGRESS_TOTAL_BYTES=${RESTORE_SIZE_OF[data]:-0}
					restore_tree "${snap}/${tree}" "${dest}" "data restore of ${srcpath}" || rc=$?
					if ((rc == 0 && OPT_DRY_RUN == 0)); then
						local st nf nsz
						st=$(_restore_stats "${RESTORE_LOG}")
						nf=${st% *} nsz=${st#* }
						_restore_ok "data restore" "$(plural "${nf}" "file" "files") · $(fmt_bytes "${nsz}") · $(fmt_duration $((SECONDS - t_tree)))"
					ui_blank
					fi
				done
				;;
			*)
				die "${EX_USAGE}" "unknown part: ${part}"
				;;
			esac
			if ((rc != 0)); then
				break
			fi
		done
		((rc == 0)) || break
	done

	if ((rc != 0)); then
		die "${EX_RESTORE}" "restore failed (see ${RESTORE_LOG_DEST:-${RESTORE_LOG}})."
	fi

	# Capacités, SELinux et paquets décrivent la MACHINE : ils se lisent dans
	# l'arbre system, quel que soit le dernier arbre restauré (le chemin ${snap}
	# pointe sur data après une restauration --part all).
	local sys_snap
	SNAP_FAMILY=system   # pose explicite : métadonnées de la machine
	sys_snap=$(snap_dir "${id}")

	# Les capacités ne traversent pas un dépôt NFS : on les repose nous-mêmes sur
	# l'arborescence restaurée (préfixée par le dossier de restauration).
	if ((${OPT_NO_CAPABILITIES:-0} == 0)) && [[ -n ${system_dest} ]]; then
		restore_capabilities "${sys_snap}" "${system_dest}"
	fi
	if [[ -n ${system_dest} ]]; then
		restore_selinux "${sys_snap}" "${system_dest}"
		restore_autorelabel "${sys_snap}" "${system_dest}"
	fi

	# Outils installés via mise : la configuration les demande en « latest », donc
	# aucune version n'y est écrite. Le relevé du snapshot est la seule trace, et il
	# porte la commande exacte — on la nomme au lieu de laisser l'utilisateur la
	# reconstituer de tête.
	local idx="${sys_snap}/meta/packages/README"
	if [[ -f ${idx} ]]; then
		local n
		n=$(find "${sys_snap}/meta/packages" -name '*.list' 2>/dev/null | wc -l)
		RESTORE_PKGS_N=${n:-0}
		RESTORE_PKGS_IDX=${idx}
	fi

	ui_blank
	log_ok "restore finished"
	ui_kv "snapshot" "${id}"
	ui_kv "trees" "${family_label}"
	# Même écriture que la sauvegarde (« 6m40s », pas des secondes nues) : avec
	# les deux titres horodatés, la durée se lit sans soustraction. Bornée à 0,
	# une étape qui aurait remis SECONDS sans le rendre ne doit pas s'afficher
	# en négatif.
	local -i run_dur=$((SECONDS - run_start))
	((run_dur >= 0)) || run_dur=0
	# Durée, capacités et paquets hors dépôt : au JOURNAL seulement. À l'écran,
	# ils doublonnaient le récit du run (qui les porte déjà) et trois chiffres de
	# plus dans un bloc de fin n'apprennent rien à qui vient de lancer la
	# commande. Le journal, lui, est relu des mois après.
	_log_file INFO "duration: $(fmt_duration "${run_dur}")"
	ui_kv "target" "${RESTORE_TARGET_ROW:-${OPT_TO:-${CFG[RESTORE_DIR_SYSTEM]}}}"
	if [[ ${RESTORE_CAPS_APPLIED:-0} -gt 0 ]]; then
		_log_file INFO "capabilities: $(plural "${RESTORE_CAPS_APPLIED}" "binary" "binaries") reapplied"
	fi
	[[ -n ${RESTORE_PKGS_IDX:-} ]] &&
		_log_file INFO "packages outside pacman: ${RESTORE_PKGS_N} recorded — rebuild commands in ${RESTORE_PKGS_IDX}"
	# Le journal est livré au dépôt par le piège EXIT, juste après : le chemin
	# annoncé est celui du dépôt, qui existe à la sortie du processus.
	local shown_log=${RESTORE_LOG}
	if ((${OPT_DRY_RUN:-0} == 0)) && [[ -n ${RESTORE_LOG_DEST:-} ]]; then
		shown_log=${RESTORE_LOG_DEST}
	fi
	ui_kv "log" "${shown_log}"
	# L'amorceur vient en dernier, après le journal, et détaché : c'est le seul
	# point du bloc qui demande une action avant de démarrer sur l'arbre.
	# Un système restauré dans un dossier ne démarre pas de lui-même : GRUB ou
	# systemd-boot vivent dans la partition EFI, et leur entrée NVRAM appartient
	# à la machine.
	# Une sélection de chemins ne produit pas un arbre amorçable : dire que le
	# chargeur « n'a pas été restauré » annoncerait un manque là où rien de tel
	# n'était demandé. L'avertissement ne concerne que la restauration d'un arbre.
	if ((${OPT_IN_PLACE:-0} == 0)) && [[ -n ${system_dest:-} ]] && [[ -z ${OPT_ONLY:-} ]]; then
		local boot_hint="not restored: GRUB/systemd-boot lives in the EFI partition and its NVRAM entry is specific to the machine"
		if [[ -x ${system_dest}/bin/sh ]]; then
			boot_hint+=" — to reinstall it: backupsystem chroot --to ${system_dest}"
		fi
		ui_blank
		log_warn_row "bootloader" "${boot_hint}"
	fi
	# Le pendant du titre de début, avec l'heure de fin : la sortie est encadrée
	# par deux horodatages, et la durée se lit sans calcul. Il vient après
	# l'avertissement du chargeur, qui est le dernier point demandant une action.
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	# --chroot : entrer dans ce qu'on vient de restaurer. Le shell reste un geste
	# demandé — jamais un effet de bord d'une restauration.
	if ((${OPT_CHROOT:-0} != 0)); then
		OPT_TO_DIR=${RESTORE_TARGET:-${OPT_TO:-}}
		cmd_chroot
	fi
	return "${EX_OK}"
}
