# shellcheck enable=all
# shellcheck shell=bash
#
# list : snapshots, parties, fichiers. Sortie tableau ou JSON.
#
# Les snapshots vivent dans DEUX arbres (snapshots/system, snapshots/data) :
# la liste les montre tous les deux avec une colonne FAMILY, et le JSON porte un
# champ « family » par snapshot. Sans cela, deux snapshots de même identifiant
# (un par arbre) seraient indiscernables.

_list_json_escape() {
	json_escape "$1"
}

cmd_list() {
	local what=${ARGS[0]:-snapshots}

	ctx_load
	dest_verify_identity

	case ${what} in
	snapshots) list_snapshots ;;
	parts | parts-of) list_parts ;;
	files) list_files ;;
	*)
		die "${EX_USAGE}" "unknown object for list: ${what} (snapshots, parts, files)"
		;;
	esac
}

list_snapshots() {
	# Une passe par arbre : les identifiants et le « latest » sont propres à
	# chacun. Les lignes sont (famille, identifiant), dans l'ordre system puis
	# data, du plus récent au plus ancien dans chaque arbre.
	local -a rows=() ids=()
	local -A latest_of=()
	local fam id latest row
	local -i any=0
	for fam in "${SNAP_FAMILIES[@]}"; do
		# Pose explicite : on lit CET arbre (liste, manifestes, lien latest).
		SNAP_FAMILY=${fam}
		latest=$(snap_latest) || latest=""
		latest_of["${fam}"]=${latest}
		mapfile -t ids < <(snap_order_newest_first)
		for id in "${ids[@]}"; do
			rows+=("${fam}"$'\t'"${id}")
			any=1
		done
	done

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"hostname":"%s","snapshots":[' "$(_list_json_escape "${HOST_SAFE}")"
		local first=1 size status parts wcodes
		for row in "${rows[@]}"; do
			fam=${row%%$'\t'*}
			id=${row#*$'\t'}
			# Pose explicite : le manifeste lu est celui de l'arbre annoncé.
			SNAP_FAMILY=${fam}
			latest=${latest_of[${fam}]}
			size=$(snap_size_bytes "${id}") || size=0
			status=$(snap_manifest_get "${id}" STATUS) || status="unknown"
			parts=$(snap_manifest_get "${id}" PARTS) || parts=""
			wcodes=$(snap_manifest_get "${id}" WARNING_CODES) || wcodes=""
			((first == 1)) || printf ','
			first=0
			printf '{"id":"%s","family":"%s","size_bytes":%s,"status":"%s","parts":"%s","latest":%s' \
				"$(_list_json_escape "${id}")" "$(_list_json_escape "${fam}")" "${size}" \
				"$(_list_json_escape "${status}")" "$(_list_json_escape "${parts}")" \
				"$([[ ${id} == "${latest}" ]] && printf true || printf false)"
			if [[ -n ${wcodes} ]]; then
				printf ',"warning_codes":"%s"' "$(_list_json_escape "${wcodes}")"
			fi
			printf '}'
		done
		printf ']}\n'
		return "${EX_OK}"
	fi

	if ((any == 0)); then
		ui_info "no snapshot in ${SNAP_ROOT} (system, data)"
		return "${EX_OK}"
	fi

	local size status parts mark display_status wcodes
	printf '%-28s %-7s %-22s %-12s %-20s %s\n' "SNAPSHOT" "FAMILY" "STATUS" "SIZE" "PARTS" "MARKER"
	for row in "${rows[@]}"; do
		fam=${row%%$'\t'*}
		id=${row#*$'\t'}
		# Pose explicite : chaque ligne lit l'arbre qu'elle annonce.
		SNAP_FAMILY=${fam}
		latest=${latest_of[${fam}]}
		size=$(snap_size_bytes "${id}") || size=0
		status=$(snap_manifest_get "${id}" STATUS) || status="unknown"
		parts=$(snap_manifest_get "${id}" PARTS) || parts=""
		display_status=${status}
		if [[ ${status} == "success_warnings" ]]; then
			wcodes=$(snap_manifest_get "${id}" WARNING_CODES) || wcodes=""
			if [[ -n ${wcodes} ]]; then
				display_status="success_warnings (${wcodes})"
			fi
		fi
		mark=""
		if [[ -n ${latest} && ${id} == "${latest}" ]]; then
			mark="← latest"
		fi
		# ui_pad mesure des caractères visibles : `printf '%-22s'` compterait des
		# octets, et un statut accentué (« réussi ») décalerait la colonne.
		printf '%s %s %s %s %s %s\n' \
			"$(ui_pad "${id}" 28)" "$(ui_pad "${fam}" 7)" "$(ui_pad "${display_status}" 22)" \
			"$(ui_pad "$(fmt_bytes "${size}")" 12)" "$(ui_pad "${parts}" 20)" "${mark}"
	done
	return "${EX_OK}"
}

list_parts() {
	local id snap
	# snap_resolve pose SNAP_FAMILY (--part choisit l'arbre lu).
	snap_resolve "${OPT_SNAPSHOT}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"snapshot":"%s","family":"%s","parts":[' \
			"$(_list_json_escape "${id}")" "$(_list_json_escape "${SNAP_FAMILY}")"
		local first=1 part
		while IFS= read -r part; do
			((first == 1)) || printf ','
			first=0
			printf '"%s"' "$(_list_json_escape "${part}")"
		done < <(snap_parts "${id}")
		printf ']}\n'
		return "${EX_OK}"
	fi

	ui_kv "snapshot" "${id}"
	ui_kv "family" "${SNAP_FAMILY}"
	ui_kv "path" "$(dest_path "${snap}")"
	local part
	while IFS= read -r part; do
		local size
		# même mesure que le bilan (rsync --stats côté serveur) : un du local
		# relirait tout le snapshot par le montage, et serait faux en ssh.
		size=$(snap_size_bytes "$(snap_dir "${id}")/${part}") || size=0
		ui_kv "${part}" "$(fmt_bytes "${size}")"
	done < <(snap_parts "${id}")

	# meta/ n'est pas une partie, mais son volume est une information : il est
	# affiché à part, sous son nom de dossier.
	if repo_dir_exists "$(snap_rel "${id}")/meta"; then
		local meta_size
		meta_size=$(snap_size_bytes "$(snap_dir "${id}")/meta") || meta_size=0
		ui_kv "metadata" "$(fmt_bytes "${meta_size}")"
	fi

	local src rel
	while IFS= read -r src; do
		rel=$(source_rel "${src}") || continue
		# existence par le dépôt, jamais par un chemin local : en ssh, le
		# montage n'existe pas (même règle que le reste du module).
		if repo_dir_exists "$(repo_rel "${snap}/${rel}")"; then
			ui_kv "data path" "${src}"
		fi
	done < <(config_sources)
	return "${EX_OK}"
}

list_files() {
	local id snap part
	snap_resolve "${OPT_SNAPSHOT}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")
	# Sans --part, on liste la partie NATURELLE de l'arbre résolu : elle porte
	# le nom de l'arbre (system ou data). Un --part explicite reste prioritaire.
	if ((${OPT_PART_SET:-0} != 0)) && [[ ${OPT_PART} != "all" ]]; then
		part=${OPT_PART}
	else
		part=${SNAP_FAMILY}
	fi

	if ! repo_dir_exists "$(repo_rel "${snap}/${part}")"; then
		die "${EX_PREFLIGHT}" "part missing from the ${SNAP_FAMILY} snapshot: ${part}"
	fi

	local -i limit=0
	if [[ -n ${ARGS[1]:-} && ${ARGS[1]} =~ ^[0-9]+$ ]]; then
		limit=${ARGS[1]}
	fi

	# Une seule requête au dépôt (rsync --list-only en ssh, find en local) :
	# parcourir le montage rendrait la commande muette en transport ssh.
	local -i count=0
	local size path
	while IFS=$'\t' read -r size path; do
		[[ -n ${path} ]] || continue
		printf '/%s\n' "${path}"
		count=$((count + 1))
		if ((limit > 0 && count >= limit)); then
			break
		fi
	done < <(repo_list_files "$(repo_rel "${snap}/${part}")")
	return "${EX_OK}"
}
