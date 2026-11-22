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

_restore_on_signal() {
	BSNG_RESTORE_INTERRUPTED=1
	BSNG_RESTORE_SIGNAL=$1
	exit "${EX_CANCELLED}"
}

_restore_flush_log() {
	((BSNG_RESTORE_FLUSHED != 0)) && return 0
	BSNG_RESTORE_FLUSHED=1
	((${OPT_DRY_RUN:-0} == 0)) || return 0
	[[ -n ${RESTORE_LOG:-} && -n ${RESTORE_LOG_DEST:-} ]] || return 0
	_deliver_file "${RESTORE_LOG}" "${RESTORE_LOG_DEST}" ||
		log_warn_row "restore log not copied" \
			"kept in ${RESTORE_LOG}"
	return 0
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
				log_info "restore directory created: ${to}"
			fi
		else
			die "${EX_PREFLIGHT}" "restore directory missing: ${to} (use --mkdir)."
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
	# (--only, --part specific) dans un dossier existant reste légitime.
	# « --part all » ne compte comme complète que si l'arbre résolu est system :
	# côté data, « all » ne restaure que specific.
	local -i whole=0
	if [[ ${OPT_PART} == "full" ]]; then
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
		log_warn "restore directory not empty (--force): ${to} — stale files may survive"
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
	# meta/fstab.txt est la copie relevée à la sauvegarde ; full/etc/fstab est le
	# fichier restauré lui-même. Le second sert quand la partie meta n'a pas été
	# sauvegardée — sans lui, l'outil aplatirait en silence.
	for rel in "${snap}/meta/fstab.txt" "${snap}/full/etc/fstab"; do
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
	vfat | exfat | msdos | cifs | smb3 | smbfs | fuse.sshfs | fuse.rclone*)
		flags="-aH"
		;;
	nfs | nfs4)
		# Attributs nommés seulement à partir de NFS 4.2. La version se lit sur
		# la monture de la CIBLE : dest_nfs_version interroge DEST_RAW, or une
		# restauration peut viser un autre montage (dépôt local, cible NFS 4.1).
		vers=$(findmnt -n -o OPTIONS -T "${path}" 2>/dev/null | tr ',' '\n' |
			sed -n 's/^vers=//p' | head -1) || vers=""
		case ${vers} in
		4.2 | 4.2.* | 4.[3-9]*) flags="-aHX" ;;
		*) flags="-aH" ;;
		esac
		;;
	esac
	printf '%s\n' "${flags}"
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
	((reduce)) && log_info "target ${dest}: options reduced to ${args[*]} (ACL/xattrs cannot be stored)"
	args+=(--numeric-ids --stats)
	if ((${OPT_PROGRESS:-0} != 0)); then
		args+=(--info=progress2)
	fi
	log_info "${desc} : $(dest_path "${src}")/ → ${dest}/"
	mkdir -p -- "${dest}"
	local rc=0
	# En ssh la source est lue SUR le serveur : un seul transfert, avec les mêmes
	# attributs, sans jamais monter quoi que ce soit.
	local -a netargs=()
	if dest_is_remote; then
		src="$(dest_target "$(repo_rel "${src}")")"
		netargs=(--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)")
	fi
	# Une restauration dure : elle doit montrer qu'elle avance.
	ui_run_with_spinner "${desc}" run_cmd "${RESTORE_LOG}" "${desc}" \
		nice -n "${CFG[NICENESS]}" rsync "${args[@]}" "${netargs[@]}" "${src}/" "${dest}/" || rc=$?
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
		log_warn "setcap missing: file capabilities not reapplied (${caps})"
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
	if ((failed > 0)); then
		log_warn "file capabilities: $(plural "${applied}" "reapplied" "reapplied"), $(plural "${failed}" "failed" "failed") (target filesystem?)"
	elif ((applied > 0)); then
		log_info "file capabilities reapplied: ${applied}"
	fi
	if ((missing > 0)); then
		log_info "capabilities not reapplied: $(plural "${missing}" "missing file" "missing files") from the restore"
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
	[[ -d ${meta} ]] || return 0
	if ! selinux_enabled; then
		log_info "SELinux inactive on this machine: the snapshot's labels are not reapplied"
		return 0
	fi
	if [[ -s ${meta}/semanage.txt ]]; then
		if have_cmd semanage; then
			log_warn "local SELinux rules to re-import: semanage import -f ${meta}/semanage.txt (not run: the policy is global)"
		else
			log_warn "semanage missing: local SELinux rules to re-import from ${meta}/semanage.txt"
		fi
	fi
	if ! have_cmd restorecon; then
		log_warn "restorecon missing: restored files keep the default label of their parent"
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
		log_warn "restorecon failed on ${dest}: check the policy before booting it"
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
			log_warn "cannot write ${marker}: relabel by hand before booting it"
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
	log_info "targeted restore: ${rel} → ${dest}/"
	local rc=0
	local -a netargs=()
	local src="${part_root}/./${rel}"
	if dest_is_remote; then
		src="$(dest_target "$(repo_rel "${part_root}")")/./${rel}"
		netargs=(--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)")
	fi
	run_cmd "${RESTORE_LOG}" "restore of ${rel}" nice -n "${CFG[NICENESS]}" \
		rsync "${args[@]}" "${netargs[@]}" "${src}" "${dest}/" || rc=$?
	return "${rc}"
}

cmd_restore() {
	require_root
	need_cmd rsync
	need_cmd findmnt

	ctx_load
	dest_verify_identity

	if ((${OPT_DELETE:-0} != 0)); then
		die "${EX_USAGE}" "--delete is not supported in restore; it is supported in backup only"
	fi
	if [[ -n ${OPT_ONLY:-} && ${OPT_PART} != "full" ]]; then
		die "${EX_USAGE}" "--only requires --part full (the path is relative to the root of the full snapshot)."
	fi
	if [[ -n ${OPT_SOURCE:-} && ${OPT_PART} != "specific" ]]; then
		die "${EX_USAGE}" "--source only applies to --part specific."
	fi

	local id snap
	# 2e argument : « --part all » doit pouvoir résoudre un identifiant présent
	# dans les DEUX arbres (il en restaure un de chaque) au lieu de le refuser.
	snap_resolve "${OPT_SNAPSHOT}" 1
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")

	# en ssh les journaux du dépôt se créent par le transport
	if dest_is_remote; then
		repo_mkdir "${LOG_DIR}" 700 || log_warn "repository log directory inaccessible: $(dest_path "${LOG_DIR}")"
	else
		mkdir -p -- "${LOG_DIR}"
	fi
	local runid
	runid=$(snap_ts)
	RESTORE_LOG_DEST=${LOG_DIR}/restore-${runid}.log
	# Même traitement que la sauvegarde : rien n'est écrit sur le dépôt pendant
	# le transfert, le journal y est livré à la sortie.
	local run_dir=""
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
	log_info "restoring snapshot ${id} from ${snap}"

	# Les parties d'un snapshot appartiennent à UN arbre : system porte full et
	# meta, data porte specific. Une partie explicite choisit donc l'arbre.
	# « --part all » restaure tout ce que porte cet identifiant, arbre par
	# arbre. Sans --part, snap_resolve a déjà refusé (4) quand l'identifiant
	# existe des deux côtés : deviner l'arbre serait pire que le demander.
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

	# La partie complète a pu être écrite sans les arbres déjà couverts par la
	# partie spécifique : restaurer `full` seul donnerait un système sans /home.
	if [[ " ${fams[*]} " == *" system "* ]]; then
		SNAP_FAMILY=system
		local excluded
		excluded=$(snap_manifest_get "${id}" FULL_EXCLUDES 2>/dev/null || true)
		if [[ -n ${excluded} ]]; then
			log_warn "this snapshot has a full part without ${excluded} (saved in the ${excluded} part): also restore --part ${excluded} if you want those trees"
		fi
	fi

	local -a srcs=()
	mapfile -t srcs < <(config_sources)

	# --to avec plusieurs cibles n'a pas de sens
	if [[ -n ${OPT_TO:-} && ${OPT_PART} == "all" ]]; then
		die "${EX_USAGE}" "--to cannot be used with --part all (full and specific go into different directories)."
	fi

	local part rc=0 full_dest="" fam
	# L'espace de la cible : un rsync qui tombe en ENOSPC laisse une restauration
	# partielle sans que personne ne l'ait annoncé. On le dit avant, en sommant
	# la taille des arbres réellement restaurés.
	if ((${OPT_DRY_RUN:-0} == 0)); then
		local need avail one
		local -i total_need=0
		for fam in "${fams[@]}"; do
			# Pose explicite : la taille mesurée est celle de CET arbre.
			SNAP_FAMILY=${fam}
			if one=$(snap_size_bytes "${id}"); then
				total_need=$((total_need + one))
			fi
		done
		need=${total_need}
		if [[ -n ${OPT_TO:-} && -d ${OPT_TO} ]]; then
			avail=$(df -P -B1 --output=avail -- "${OPT_TO}" 2>/dev/null | tail -1 | tr -d ' ') || avail=""
			if [[ ${avail} =~ ^[0-9]+$ ]] && ((need > avail)); then
				local msg
				msg="not enough space in ${OPT_TO}: $(fmt_bytes "${need}") to restore, $(fmt_bytes "${avail}") available"
				if ((${OPT_FORCE:-0} != 0)); then
					log_warn "${msg} — continuing (--force)"
				else
					die "${EX_PREFLIGHT}" "${msg}. Free some space, point --to elsewhere, or use --force to try anyway."
				fi
			fi
		fi
	fi
	for fam in "${fams[@]}"; do
		# Pose explicite : on restaure CET arbre (chemin, parties, manifeste).
		SNAP_FAMILY=${fam}
		snap=$(snap_dir "${id}")
		local -a parts=()
		if [[ ${OPT_PART} == "all" ]]; then
			case ${SNAP_FAMILY} in
			system) parts=(full meta) ;;
			data) parts=(specific) ;;
			esac
		else
			parts=("${OPT_PART}")
		fi
		for part in "${parts[@]}"; do
			# en mode 'all', une partie absente du snapshot est signalée puis ignorée ;
			# en mode explicite (--part X), son absence est une erreur.
			# En ssh, ${snap}/${part} est un chemin du MONTAGE local : absent par
			# construction dans le mode sans montage. Le tester localement faisait
			# sauter full et meta en silence, avec un code de sortie 0.
			if [[ ${OPT_PART} == "all" ]] && ! repo_dir_exists "$(repo_rel "${snap}/${part}")"; then
				log_warn "part '${part}' missing from snapshot ${id}, skipped"
				continue
			fi
			case ${part} in
			full)
				restore_target "${OPT_TO:-${CFG[RESTORE_DIR_ROOT]}}" "${OPT_IN_PLACE:-0}"
				local dest_root=${RESTORE_TARGET}
				full_dest=${dest_root}
				# La sauvegarde est une image FICHIER : sans décision explicite, une
				# restauration dans un dossier aplatit /boot/efi, /home, /var… On lit
				# l'fstab du snapshot et on annonce — puis on monte si l'opérateur valide.
				local fstab_snap mounts_snap storage_snap
				fstab_snap=$(restore_fstab_of "${snap}")
				mounts_snap=$(restore_meta_file "${snap}" "meta/mounts.txt")
				storage_snap=$(restore_meta_file "${snap}" "meta/storage.txt")
				if ((OPT_IN_PLACE)); then
					# Restaurer sur / : les partitions de l'fstab sont celles qui sont DÉJÀ
					# montées. Les remonter n'a pas de sens ; l'arbre est fidèle par
					# construction puisque rsync écrit au travers des montages.
					log_info "in-place restore: the layout is already that of the running system, nothing to mount"
				elif [[ -n ${fstab_snap} ]]; then
					restore_layout "${fstab_snap}" "${dest_root}" "${snap}/full" "${mounts_snap}" "${storage_snap}" || true
					rm -f -- "${fstab_snap}" "${mounts_snap}" "${storage_snap}"
				fi
				if [[ -n ${OPT_ONLY:-} ]]; then
					restore_one "${snap}" "${snap}/full" "${OPT_ONLY}" "${dest_root}" || rc=$?
				else
					restore_tree "${snap}/full" "${dest_root}" "full restore" || rc=$?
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
			meta)
				restore_target "${OPT_TO:-${CFG[RESTORE_DIR_ROOT]}/root}" 0
				local dest_meta=${RESTORE_TARGET}
				restore_tree "${snap}/meta" "${dest_meta}" "restore of the system metadata" || rc=$?
				;;
			specific)
				local src rel dest
				local -a selected=()
				if [[ -n ${OPT_SOURCE:-} ]]; then
					in_array "${OPT_SOURCE}" "${srcs[@]}" || die "${EX_USAGE}" "source not configured: ${OPT_SOURCE}"
					selected=("${OPT_SOURCE}")
				else
					selected=("${srcs[@]}")
				fi
				if ((${#selected[@]} == 0)); then
					log_warn "no specific source configured, part skipped"
					continue
				fi
				# Plusieurs sources dans un même --to mélangeaient leurs arbres : /srv et
				# /opt se retrouvaient côte à côte au même niveau. Une cible par source,
				# ou --source.
				if [[ -n ${OPT_TO:-} ]] && ((${#selected[@]} > 1)); then
					die "${EX_USAGE}" "--to with $(plural "${#selected[@]}" "specific source" "specific sources"): restore one source at a time with --source, or without --to (one target per source)."
				fi
				for src in "${selected[@]}"; do
					rel=$(source_rel "${src}")
					if [[ ${#selected[@]} -eq 1 ]]; then
						dest=${OPT_TO:-${CFG[RESTORE_DIR_SPECIFIC]}}
					else
						local base
						base=$(basename -- "${src}")
						# deux sources de même nom écraseraient la même cible
						local other count=0
						for other in "${selected[@]}"; do
							if [[ $(basename -- "${other}") == "${base}" ]]; then
								count=$((count + 1))
							fi
						done
						if ((count > 1)); then
							die "${EX_USAGE}" "sources with the same name '${base}': restore them one by one with --source and --to."
						fi
						dest=${OPT_TO:-${CFG[RESTORE_DIR_SPECIFIC]}/${base}}
					fi
					restore_target "${dest}" "${OPT_IN_PLACE:-0}"
					dest=${RESTORE_TARGET}
					if ! repo_dir_exists "$(repo_rel "${snap}/${rel}")"; then
						log_warn "part missing from the snapshot: ${rel}, skipped"
						continue
					fi
					restore_tree "${snap}/${rel}" "${dest}" "specific restore of ${src}" || rc=$?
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
	if ((${OPT_NO_CAPABILITIES:-0} == 0)) && [[ -n ${full_dest} ]]; then
		restore_capabilities "${sys_snap}" "${full_dest}"
	fi
	if [[ -n ${full_dest} ]]; then
		restore_selinux "${sys_snap}" "${full_dest}"
		restore_autorelabel "${sys_snap}" "${full_dest}"
	fi

	# Outils installés via mise : la configuration les demande en « latest », donc
	# aucune version n'y est écrite. Le relevé du snapshot est la seule trace, et il
	# porte la commande exacte — on la nomme au lieu de laisser l'utilisateur la
	# reconstituer de tête.
	local idx="${sys_snap}/meta/packages/README"
	if [[ -f ${idx} ]]; then
		local n
		n=$(find "${sys_snap}/meta/packages" -name '*.list' 2>/dev/null | wc -l)
		log_info "packages outside pacman: ${n:-0} recorded — rebuild commands in ${idx}"
	fi

	log_ok "restore finished (snapshot ${id})"
	# Un système restauré dans un dossier ne démarre pas de lui-même : l'amorceur
	# vit dans la partition EFI, et son entrée NVRAM appartient à la machine. Le
	# dire ici évite la surprise au premier redémarrage — et le chroot est là pour
	# ça, pas pour « réparer des fichiers ».
	if ((${OPT_IN_PLACE:-0} == 0)) && [[ -n ${full_dest:-} ]]; then
		local boot_hint="not restored: GRUB/systemd-boot lives in the EFI partition and its NVRAM entry is specific to the machine"
		if [[ -x ${full_dest}/bin/sh ]]; then
			boot_hint+=" — to reinstall it: backupsystem chroot --to ${full_dest}"
		fi
		log_warn_row "bootloader" "${boot_hint}"
	fi
	# Le journal est livré au dépôt par le piège EXIT, juste après : le chemin
	# annoncé est celui du dépôt, qui existe à la sortie du processus.
	local shown_log=${RESTORE_LOG}
	if ((${OPT_DRY_RUN:-0} == 0)) && [[ -n ${RESTORE_LOG_DEST:-} ]]; then
		shown_log=${RESTORE_LOG_DEST}
	fi
	ui_kv "log" "${shown_log}"
	# --chroot : entrer dans ce qu'on vient de restaurer. Le shell reste un geste
	# demandé — jamais un effet de bord d'une restauration.
	if ((${OPT_CHROOT:-0} != 0)); then
		OPT_TO_DIR=${RESTORE_TARGET:-${OPT_TO:-}}
		cmd_chroot
	fi
	return "${EX_OK}"
}
