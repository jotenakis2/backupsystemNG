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
		log_warn_row "journal de restauration non copié" \
			"conservé dans ${RESTORE_LOG}"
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
		log_warn_row "restauration interrompue" \
			"SIG${BSNG_RESTORE_SIGNAL} — les fichiers déjà restaurés sont conservés"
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
		die "${EX_USAGE}" "dossier de restauration manquant (--to)."
	fi
	if ! is_abs "${to}"; then
		die "${EX_USAGE}" "le dossier de restauration doit être absolu : ${to}"
	fi
	to=$(realpath -m -- "${to}")
	if [[ ${to} == "/" ]] && ((in_place == 0)); then
		die "${EX_PREFLIGHT}" "restauration vers / refusée sans --in-place."
	fi
	if [[ ! -d ${to} ]]; then
		if ((${OPT_MKDIR:-0} != 0)); then
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry "création du dossier de restauration ${to}"
			else
				mkdir -p -- "${to}"
				log_info "dossier de restauration créé : ${to}"
			fi
		else
			die "${EX_PREFLIGHT}" "dossier de restauration absent : ${to} (utiliser --mkdir)."
		fi
	fi
	local src
	while IFS= read -r src; do
		if [[ ${to} == "${src}" ]] && ((in_place == 0)); then
			die "${EX_PREFLIGHT}" "restauration vers ${to} : c'est la source elle-même, utiliser --in-place."
		fi
	done < <(config_sources)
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
		die "${EX_PREFLIGHT}" "partie absente du snapshot : $(dest_path "${src}")"
	fi
	local -a args
	read -r -a args <<<"$(_restore_flags "${dest}")"
	local -i reduce=0
	[[ ${args[*]} == "-aHAX" ]] || reduce=1
	((reduce)) && log_info "cible ${dest} : options réduites à ${args[*]} (ACL/xattrs non stockables)"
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
restore_capabilities() {
	local snap=$1 dest=$2
	local caps=${snap}/meta/capabilities.txt
	if [[ ! -f ${caps} ]]; then
		return 0
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		local -i planned=0
		planned=$(grep -c '^/' "${caps}" 2>/dev/null || true)
		ui_dry "repose des capacités de fichier ($(plural "${planned}" "entrée relevée" "entrées relevées"))"
		return 0
	fi
	if ! have_cmd setcap; then
		log_warn "setcap absent : capacités de fichier non reposées (${caps})"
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
		log_warn "capacités de fichier : $(plural "${applied}" reposée), $(plural "${failed}" échec) (système de fichiers cible ?)"
	elif ((applied > 0)); then
		log_info "capacités de fichier reposées : ${applied}"
	fi
	if ((missing > 0)); then
		log_info "capacités non reposées : $(plural "${missing}" "fichier absent" "fichiers absents") de la restauration"
	fi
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
		log_info "SELinux inactif sur cette machine : les étiquettes du snapshot ne sont pas reposées"
		return 0
	fi
	if [[ -s ${meta}/semanage.txt ]]; then
		if have_cmd semanage; then
			log_warn "règles SELinux locales à réimporter : semanage import -f ${meta}/semanage.txt (non exécuté : la politique est globale)"
		else
			log_warn "semanage absent : règles SELinux locales à réimporter depuis ${meta}/semanage.txt"
		fi
	fi
	if ! have_cmd restorecon; then
		log_warn "restorecon absent : les fichiers restaurés gardent l'étiquette par défaut de leur parent"
		return 0
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		log_info "élargissement des étiquettes SELinux prévu (restorecon -R ${dest})"
		return 0
	fi
	if ! is_true "${CFG[SELINUX_RELABEL]:-false}"; then
		log_info "étiquettes SELinux non reposées : SELINUX_RELABEL=true (ou restorecon -R ${dest})"
		return 0
	fi
	if restorecon -R "${dest}" >/dev/null 2>&1; then
		log_ok "étiquettes SELinux reposées sur ${dest}"
	else
		log_warn "restorecon a échoué sur ${dest} : vérifier la politique avant de démarrer dessus"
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
	[[ -f ${snap}/meta/selinux/status.txt ]] || return 0
	local root=${dest%/}
	[[ -d ${root}/etc && -d ${root}/usr ]] || return 0
	if [[ -z ${root} ]]; then
		log_info "restauration dans / : pour relabeller, créer /.autorelabel puis redémarrer"
		return 0
	fi
	local marker="${root}/.autorelabel"
	if [[ -e ${marker} ]]; then
		log_info "la cible porte déjà ${marker} : le prochain démarrage relabellera"
		return 0
	fi
	local unit
	for unit in 		usr/lib/systemd/system/selinux-autorelabel.service 		lib/systemd/system/selinux-autorelabel.service; do
		[[ -f ${root}/${unit} ]] || continue
		if ((${OPT_DRY_RUN:-0} != 0)); then
			log_info "simulation : poserait ${marker} (relabel au prochain démarrage de la cible)"
			return 0
		fi
		if : >"${marker}" 2>/dev/null; then
			log_ok "étiquettes SELinux confiées à la cible : ${marker} (relabel à son prochain démarrage)"
		else
			log_warn "impossible d'écrire ${marker} : relabeller à la main avant de démarrer dessus"
		fi
		return 0
	done
	log_info "cible étiquetée mais sans selinux-autorelabel.service : étiquettes laissées par défaut"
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
		die "${EX_USAGE}" "chemin refusé (composant ..) : ${rel}"
	fi
	if ! repo_file_exists "$(repo_rel "${part_root}")/${rel}" &&
		! repo_dir_exists "$(repo_rel "${part_root}")/${rel}"; then
		die "${EX_PREFLIGHT}" "chemin absent du snapshot : ${rel}"
	fi
	local -a args
	read -r -a args <<<"$(_restore_flags "${RESTORE_TARGET:-${dest}}")"
	args+=(--numeric-ids -R)
	log_info "restauration ciblée : ${rel} → ${dest}/"
	local rc=0
	local -a netargs=()
	local src="${part_root}/./${rel}"
	if dest_is_remote; then
		src="$(dest_target "$(repo_rel "${part_root}")")/./${rel}"
		netargs=(--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)")
	fi
	run_cmd "${RESTORE_LOG}" "restauration de ${rel}" nice -n "${CFG[NICENESS]}" \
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
		die "${EX_USAGE}" "--delete n'est pas supporté en restauration ; il l'est uniquement en sauvegarde"
	fi
	if [[ -n ${OPT_ONLY:-} && ${OPT_PART} != "full" ]]; then
		die "${EX_USAGE}" "--only nécessite --part full (le chemin est relatif à la racine du snapshot complet)."
	fi
	if [[ -n ${OPT_SOURCE:-} && ${OPT_PART} != "specific" ]]; then
		die "${EX_USAGE}" "--source ne s'applique qu'à --part specific."
	fi

	local id snap
	snap_resolve "${OPT_SNAPSHOT}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")

	# en ssh les journaux du dépôt se créent par le transport
	if dest_is_remote; then
		repo_mkdir "${LOG_DIR}" 700 || log_warn "dossier de journaux du dépôt inaccessible : $(dest_path "${LOG_DIR}")"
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
	log_info "restauration du snapshot ${id} depuis ${snap}"

	local -a parts=()
	if [[ ${OPT_PART} == "all" ]]; then
		parts=(full meta specific)
	else
		parts=("${OPT_PART}")
	fi

	# La partie complète a pu être écrite sans les arbres déjà couverts par la
	# partie spécifique : restaurer `full` seul donnerait un système sans /home.
	if [[ " ${parts[*]} " == *" full "* ]]; then
		local excluded
		excluded=$(snap_manifest_get "${id}" FULL_EXCLUDES 2>/dev/null || true)
		if [[ -n ${excluded} ]]; then
			log_warn "ce snapshot a une partie complète sans ${excluded} (sauvegardé dans la partie ${excluded}) : restaurez aussi --part ${excluded} si vous voulez ces arbres"
		fi
	fi

	local -a srcs=()
	mapfile -t srcs < <(config_sources)

	# --to avec plusieurs cibles n'a pas de sens
	if [[ -n ${OPT_TO:-} && ${OPT_PART} == "all" ]]; then
		die "${EX_USAGE}" "--to ne peut pas être utilisé avec --part all (full et spécifique vont dans des dossiers différents)."
	fi

	local part rc=0 full_dest=""
	# L'espace de la cible : un rsync qui tombe en ENOSPC laisse une restauration
	# partielle sans que personne ne l'ait annoncé. On le dit avant.
	if ((${OPT_DRY_RUN:-0} == 0)); then
		local need avail
		if need=$(snap_size_bytes "${id}") && [[ -n ${OPT_TO:-} && -d ${OPT_TO} ]]; then
			avail=$(df -P -B1 --output=avail -- "${OPT_TO}" 2>/dev/null | tail -1 | tr -d ' ') || avail=""
			if [[ ${avail} =~ ^[0-9]+$ ]] && ((need > avail)); then
				local msg
				msg="espace insuffisant dans ${OPT_TO} : $(fmt_bytes "${need}") à restaurer, $(fmt_bytes "${avail}") disponibles"
				if ((${OPT_FORCE:-0} != 0)); then
					log_warn "${msg} — on continue (--force)"
				else
					die "${EX_PREFLIGHT}" "${msg}. Libérer de la place, viser un autre --to, ou --force pour tenter quand même."
				fi
			fi
		fi
	fi
	for part in "${parts[@]}"; do
		# en mode 'all', une partie absente du snapshot est signalée puis ignorée ;
		# en mode explicite (--part X), son absence est une erreur.
		if [[ ${OPT_PART} == "all" && ! -d ${snap}/${part} ]]; then
			log_warn "partie '${part}' absente du snapshot ${id}, ignorée"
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
				log_info "restauration en place : la disposition est déjà celle du système en cours, rien à monter"
			elif [[ -n ${fstab_snap} ]]; then
				restore_layout "${fstab_snap}" "${dest_root}" "${snap}/full" "${mounts_snap}" "${storage_snap}" || true
				rm -f -- "${fstab_snap}" "${mounts_snap}" "${storage_snap}"
			fi
			if [[ -n ${OPT_ONLY:-} ]]; then
				restore_one "${snap}" "${snap}/full" "${OPT_ONLY}" "${dest_root}" || rc=$?
			else
				restore_tree "${snap}/full" "${dest_root}" "restauration complète" || rc=$?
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
						log_warn_row "démarrage" "racine chiffrée sur un nouveau support : l'en-tête LUKS n'est PAS dans la sauvegarde (fichiers seuls). Recréer le conteneur, reporter son UUID dans etc/crypttab et root=, régénérer l'initramfs (hook crypt) — dans le chroot"
					else
						log_warn_row "démarrage" "la racine change de support : l'fstab est réécrit, mais PAS root= du chargeur, ni l'initramfs, ni lvm.conf — à reprendre dans le chroot avant de démarrer"
					fi
				fi
			fi
			;;
		meta)
			restore_target "${OPT_TO:-${CFG[RESTORE_DIR_ROOT]}/root}" 0
			local dest_meta=${RESTORE_TARGET}
			restore_tree "${snap}/meta" "${dest_meta}" "restauration des métadonnées du système" || rc=$?
			;;
		specific)
			local src rel dest
			local -a selected=()
			if [[ -n ${OPT_SOURCE:-} ]]; then
				in_array "${OPT_SOURCE}" "${srcs[@]}" || die "${EX_USAGE}" "source non configurée : ${OPT_SOURCE}"
				selected=("${OPT_SOURCE}")
			else
				selected=("${srcs[@]}")
			fi
			if ((${#selected[@]} == 0)); then
				log_warn "aucune source spécifique configurée, partie ignorée"
				continue
			fi
			# Plusieurs sources dans un même --to mélangeaient leurs arbres : /srv et
			# /opt se retrouvaient côte à côte au même niveau. Une cible par source,
			# ou --source.
			if [[ -n ${OPT_TO:-} ]] && ((${#selected[@]} > 1)); then
				die "${EX_USAGE}" "--to avec $(plural "${#selected[@]}" "source spécifique" "sources spécifiques") : restaurer une source à la fois avec --source, ou sans --to (une cible par source)."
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
						die "${EX_USAGE}" "sources de même nom '${base}' : restaurer une par une avec --source et --to."
					fi
					dest=${OPT_TO:-${CFG[RESTORE_DIR_SPECIFIC]}/${base}}
				fi
				restore_target "${dest}" "${OPT_IN_PLACE:-0}"
				dest=${RESTORE_TARGET}
				if ! repo_dir_exists "$(repo_rel "${snap}/${rel}")"; then
					log_warn "partie absente du snapshot : ${rel}, ignorée"
					continue
				fi
				restore_tree "${snap}/${rel}" "${dest}" "restauration spécifique de ${src}" || rc=$?
			done
			;;
		*)
			die "${EX_USAGE}" "partie inconnue : ${part}"
			;;
		esac
		if ((rc != 0)); then
			break
		fi
	done

	if ((rc != 0)); then
		die "${EX_RESTORE}" "restauration en échec (voir ${RESTORE_LOG_DEST:-${RESTORE_LOG}})."
	fi

	# Les capacités ne traversent pas un dépôt NFS : on les repose nous-mêmes sur
	# l'arborescence restaurée (préfixée par le dossier de restauration).
	if ((${OPT_NO_CAPABILITIES:-0} == 0)) && [[ -n ${full_dest} ]]; then
		restore_capabilities "${snap}" "${full_dest}"
	fi
	if [[ -n ${full_dest} ]]; then
		restore_selinux "${snap}" "${full_dest}"
		restore_autorelabel "${snap}" "${full_dest}"
	fi

	# Outils installés via mise : la configuration les demande en « latest », donc
	# aucune version n'y est écrite. Le relevé du snapshot est la seule trace, et il
	# porte la commande exacte — on la nomme au lieu de laisser l'utilisateur la
	# reconstituer de tête.
	local idx="${snap}/meta/packages/README"
	if [[ -f ${idx} ]]; then
		local n
		n=$(find "${snap}/meta/packages" -name '*.list' 2>/dev/null | wc -l)
		log_info "paquets hors pacman : ${n:-0} relevé(s) — commandes de reconstitution dans ${idx}"
	fi

	log_ok "restauration terminée (snapshot ${id})"
	# Un système restauré dans un dossier ne démarre pas de lui-même : l'amorceur
	# vit dans la partition EFI, et son entrée NVRAM appartient à la machine. Le
	# dire ici évite la surprise au premier redémarrage — et le chroot est là pour
	# ça, pas pour « réparer des fichiers ».
	if ((${OPT_IN_PLACE:-0} == 0)) && [[ -n ${full_dest:-} ]]; then
		local boot_hint="non restauré : GRUB/systemd-boot vit dans la partition EFI et son entrée NVRAM est propre à la machine"
		if [[ -x ${full_dest}/bin/sh ]]; then
			boot_hint+=" — pour le réinstaller : backupsystem chroot --to ${full_dest}"
		fi
		log_warn_row "amorceur" "${boot_hint}"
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
