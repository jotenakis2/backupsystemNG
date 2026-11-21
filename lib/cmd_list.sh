# shellcheck enable=all
# shellcheck shell=bash
#
# list : snapshots, parties, fichiers. Sortie tableau ou JSON.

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
		die "${EX_USAGE}" "objet inconnu pour list : ${what} (snapshots, parts, files)"
		;;
	esac
}

list_snapshots() {
	local -a ids=()
	mapfile -t ids < <(snap_list)
	local latest=""
	latest=$(snap_latest) || latest=""

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"hostname":"%s","snapshots":[' "$(_list_json_escape "${HOST_SAFE}")"
		local first=1 id
		for id in "${ids[@]}"; do
			local size status parts wcodes
			size=$(snap_size_bytes "${id}") || size=0
			status=$(snap_manifest_get "${id}" STATUS) || status="unknown"
			parts=$(snap_manifest_get "${id}" PARTS) || parts=""
			wcodes=$(snap_manifest_get "${id}" WARNING_CODES) || wcodes=""
			((first == 1)) || printf ','
			first=0
			printf '{"id":"%s","size_bytes":%s,"status":"%s","parts":"%s","latest":%s' \
				"$(_list_json_escape "${id}")" "${size}" \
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

	if ((${#ids[@]} == 0)); then
		ui_info "aucun snapshot dans ${SNAP_ROOT}"
		return "${EX_OK}"
	fi

	local id
	printf '%-28s %-22s %-12s %-20s %s\n' "SNAPSHOT" "STATUT" "TAILLE" "PARTIES" "MARQUEUR"
	for id in "${ids[@]}"; do
		local size status parts mark="" display_status wcodes
		size=$(snap_size_bytes "${id}") || size=0
		status=$(snap_manifest_get "${id}" STATUS) || status="inconnu"
		parts=$(snap_manifest_get "${id}" PARTS) || parts=""
		display_status=${status}
		if [[ ${status} == "success_warnings" ]]; then
			wcodes=$(snap_manifest_get "${id}" WARNING_CODES) || wcodes=""
			if [[ -n ${wcodes} ]]; then
				display_status="success_warnings (${wcodes})"
			fi
		fi
		if [[ ${id} == "${latest}" ]]; then
			mark="← latest"
		fi
		# ui_pad mesure des caractères visibles : `printf '%-22s'` compterait des
		# octets, et un statut accentué (« réussi ») décalerait la colonne.
		printf '%s %s %s %s %s\n' \
			"$(ui_pad "${id}" 28)" "$(ui_pad "${display_status}" 22)" \
			"$(ui_pad "$(fmt_bytes "${size}")" 12)" "$(ui_pad "${parts}" 20)" "${mark}"
	done
	return "${EX_OK}"
}

list_parts() {
	local id snap
	snap_resolve "${OPT_SNAPSHOT}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"snapshot":"%s","parts":[' "$(_list_json_escape "${id}")"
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
	ui_kv "chemin" "$(dest_path "${snap}")"
	local part
	while IFS= read -r part; do
		local size
		# même mesure que le bilan (rsync --stats côté serveur) : un du local
		# relirait tout le snapshot par le montage, et serait faux en ssh.
		size=$(snap_size_bytes "$(snap_dir "${id}")/${part}") || size=0
		ui_kv "${part}" "$(fmt_bytes "${size}")"
	done < <(snap_parts "${id}")

	local src rel
	while IFS= read -r src; do
		rel=$(source_rel "${src}")
		if [[ -d ${snap}/${rel} ]]; then
			ui_kv "source (specific)" "${src}"
		fi
	done < <(config_sources)
	return "${EX_OK}"
}

list_files() {
	local id snap part
	snap_resolve "${OPT_SNAPSHOT}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")
	part=${OPT_PART:-full}
	[[ ${part} == "all" ]] && part="full"

	local root=${snap}/${part}
	if [[ ! -d ${root} ]]; then
		die "${EX_PREFLIGHT}" "partie absente du snapshot : ${part}"
	fi

	local -i limit=0
	if [[ -n ${ARGS[1]:-} && ${ARGS[1]} =~ ^[0-9]+$ ]]; then
		limit=${ARGS[1]}
	fi

	local -i count=0
	local path rel
	while IFS= read -r path; do
		rel=${path#"${root}"}
		printf '%s\n' "${rel:-/}"
		count=$((count + 1))
		if ((limit > 0 && count >= limit)); then
			break
		fi
	done < <(find "${root}" -mindepth 1 2>/dev/null | sort)
	return "${EX_OK}"
}
