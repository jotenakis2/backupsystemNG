# shellcheck enable=all
# shellcheck shell=bash
#
# restore : restaure un snapshot (ou un seul chemin) vers un dossier.
# Refus explicite des cibles dangereuses ; --delete interdit sur /.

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

# restore_tree SRC_DIR DEST_DIR DESCRIPTION
restore_tree() {
	local src=$1
	local dest=$2
	local desc=$3
	if [[ ! -d ${src} ]]; then
		die "${EX_PREFLIGHT}" "partie absente du snapshot : ${src}"
	fi
	local -a args=(-aHAX --numeric-ids --stats)
	if ((${OPT_DELETE:-0} != 0)); then
		if [[ ${dest} == "/" ]]; then
			die "${EX_PREFLIGHT}" "--delete est interdit lors d'une restauration vers /."
		fi
		args+=(--delete)
	fi
	if ((${OPT_PROGRESS:-0} != 0)); then
		args+=(--info=progress2)
	fi
	log_info "${desc} : ${src}/ → ${dest}/"
	mkdir -p -- "${dest}"
	local rc=0
	run_cmd "${RESTORE_LOG}" "${desc}" nice -n "${CFG[NICENESS]}" rsync "${args[@]}" "${src}/" "${dest}/" || rc=$?
	if ((rc == 24)); then
		return 0
	fi
	return "${rc}"
}

# Restaure un seul chemin (relatif à la racine du snapshot).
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
	if [[ ! -e ${part_root}/${rel} ]]; then
		die "${EX_PREFLIGHT}" "chemin absent du snapshot : ${rel}"
	fi
	local -a args=(-aHAX --numeric-ids -R)
	if ((${OPT_DELETE:-0} != 0)); then
		die "${EX_USAGE}" "--delete ne peut pas être combiné avec --only."
	fi
	log_info "restauration ciblée : ${rel} → ${dest}/"
	local rc=0
	run_cmd "${RESTORE_LOG}" "restauration de ${rel}" nice -n "${CFG[NICENESS]}" rsync "${args[@]}" "${part_root}/./${rel}" "${dest}/" || rc=$?
	return "${rc}"
}

cmd_restore() {
	require_root
	need_cmd rsync
	need_cmd findmnt

	ctx_load
	dest_verify_identity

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

	mkdir -p -- "${LOG_DIR}"
	local runid
	runid=$(snap_ts)
	RESTORE_LOG=${LOG_DIR}/restore-${runid}.log
	log_open "${RESTORE_LOG}"
	log_info "restauration du snapshot ${id} depuis ${snap}"

	local -a parts=()
	if [[ ${OPT_PART} == "all" ]]; then
		parts=(full meta specific)
	else
		parts=("${OPT_PART}")
	fi

	local -a srcs=()
	mapfile -t srcs < <(config_sources)

	# --to avec plusieurs cibles n'a pas de sens
	if [[ -n ${OPT_TO:-} && ${OPT_PART} == "all" ]]; then
		die "${EX_USAGE}" "--to ne peut pas être utilisé avec --part all (full et spécifique vont dans des dossiers différents)."
	fi

	local part rc=0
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
			if [[ -n ${OPT_ONLY:-} ]]; then
				restore_one "${snap}" "${snap}/full" "${OPT_ONLY}" "${dest_root}" || rc=$?
			else
				restore_tree "${snap}/full" "${dest_root}" "restauration complète" || rc=$?
			fi
			;;
		meta)
			restore_target "${OPT_TO:-${CFG[RESTORE_DIR_ROOT]}/root}" 0
			local dest_meta=${RESTORE_TARGET}
			restore_tree "${snap}/meta" "${dest_meta}" "restauration additionnelle" || rc=$?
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
				if [[ ! -d ${snap}/${rel} ]]; then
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
		die "${EX_RESTORE}" "restauration en échec (voir ${RESTORE_LOG})."
	fi

	log_ok "restauration terminée (snapshot ${id})"
	ui_kv "log" "${RESTORE_LOG}"
	return "${EX_OK}"
}
