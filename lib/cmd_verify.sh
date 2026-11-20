# shellcheck enable=all
# shellcheck shell=bash
#
# verify : contrôle d'intégrité d'un snapshot.
#
# Deux niveaux, indépendants de la source actuelle :
#   1. structure : manifeste lisible, statut, parties annoncées présentes ;
#   2. contenu : empreintes SHA-256 si le snapshot en contient, sinon lecture
#      d'un échantillon (détecte les erreurs d'E/S et les fichiers illisibles).

cmd_verify() {
	ctx_load
	dest_verify_identity
	need_cmd sha256sum

	if [[ -n ${OPT_SAMPLE_ARG:-} && ! ${OPT_SAMPLE_ARG} =~ ^[0-9]+$ ]]; then
		die "${EX_USAGE}" "--sample attend un entier positif (0 = tout) : '${OPT_SAMPLE_ARG}'."
	fi

	snap_resolve "${OPT_SNAPSHOT}"
	local id=${SNAP_ID}
	local dir
	dir=$(snap_dir "${id}")

	local -a problems=()
	local -i failed=0 checked=0

	# --- 1. structure ------------------------------------------------------
	local status parts files
	status=$(snap_manifest_get "${id}" STATUS) || status="absent"
	parts=$(snap_manifest_get "${id}" PARTS) || parts=""
	files=$(snap_manifest_get "${id}" FILES) || files="0"

	if [[ ! -f ${dir}/manifest.env ]]; then
		problems+=("manifeste absent (${dir}/manifest.env)")
	fi
	if [[ ${status} != "success" && ${status} != "success_warnings" ]]; then
		problems+=("statut du manifeste : ${status}")
	fi
	local part
	if [[ -z ${parts} ]]; then
		problems+=("aucune partie annoncée dans le manifeste")
	else
		local -a part_list=()
		read -r -a part_list <<<"${parts//,/ }"
		for part in "${part_list[@]}"; do
			if [[ ! -d ${dir}/${part} ]]; then
				problems+=("partie annoncée mais absente : ${part}")
			fi
		done
	fi

	# --- 2. contenu --------------------------------------------------------
	local sumfile=${dir}/checksums.sha256
	local -i used_checksums=0
	local -i claimed=0

	if ((${OPT_CHECKSUMS:-0} != 0)); then
		if [[ ! -f ${sumfile} ]]; then
			die "${EX_PREFLIGHT}" "le snapshot ${id} n'a pas d'empreintes : relancer 'backup --checksums' pour en produire."
		fi
		used_checksums=1

		local list=${sumfile}
		local tmp=""
		if [[ -n ${OPT_SAMPLE_ARG:-} && ${OPT_SAMPLE_ARG} != "0" ]]; then
			tmp=$(mktemp)
			shuf -n "${OPT_SAMPLE_ARG}" -- "${sumfile}" >"${tmp}"
			list=${tmp}
		fi
		claimed=$(wc -l <"${list}" | tr -d ' ')

		local out=""
		local -i rc=0
		out=$(
			cd "${dir}" || exit 1
			LC_ALL=C sha256sum -c --quiet -- "${list}"
		) 2>&1 || rc=$?
		if [[ -n ${tmp} ]]; then
			rm -f -- "${tmp}"
		fi
		if ((rc != 0)); then
			local line
			local -i seen=0
			while IFS= read -r line; do
				# seules les lignes de fichier sont retenues (pas le résumé)
				[[ ${line} == *FAILED* ]] || continue
				problems+=("empreinte : ${line}")
				failed=$((failed + 1))
				seen=1
			done <<<"${out}"
			# sha256sum peut échouer sans écrire « FAILED » (fichier de sommes
			# malformé, disque illisible) : le code seul fait alors foi.
			if ((seen == 0)); then
				problems+=("empreintes : sha256sum a échoué (code ${rc})")
				failed=$((failed + 1))
			fi
		fi
		checked=${claimed}
	else
		# Pas d'empreintes : on lit réellement un échantillon de fichiers.
		local -i sample=${OPT_SAMPLE_ARG:-100}
		if ((sample <= 0)); then
			sample=100
		fi
		local -a files_sample=()
		mapfile -d '' files_sample < <(find "${dir}" -type f -print0 | shuf -z -n "${sample}")
		local file
		for file in "${files_sample[@]}"; do
			checked=$((checked + 1))
			if ! cat -- "${file}" >/dev/null 2>&1; then
				failed=$((failed + 1))
				problems+=("illisible : ${file#"${dir}"/}")
			fi
		done
		if [[ -f ${sumfile} ]]; then
			log_info "des empreintes sont disponibles : relancer avec --checksums pour un contrôle complet."
		fi
	fi

	# --- rapport -----------------------------------------------------------
	local -i ok=0
	if ((failed == 0 && ${#problems[@]} == 0)); then
		ok=1
	fi

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"snapshot":"%s","status":"%s","checksums":%s,"checked":%s,"failed":%s,"ok":%s,"problems":[' \
			"$(json_escape "${id}")" "$(json_escape "${status}")" \
			"$([[ ${used_checksums} == 1 ]] && printf true || printf false)" \
			"${checked}" "${failed}" "$([[ ${ok} == 1 ]] && printf true || printf false)"
		local first=1 problem
		for problem in "${problems[@]}"; do
			((first == 1)) || printf ','
			first=0
			printf '"%s"' "$(json_escape "${problem}")"
		done
		printf ']}\n'
	else
		ui_kv "snapshot" "${id}"
		ui_kv "statut" "${status}"
		ui_kv "fichiers (manifeste)" "${files}"
		if ((used_checksums == 1)); then
			ui_kv "contrôle" "$(plural "${checked}" empreinte) SHA-256"
		else
			ui_kv "contrôle" "$(plural "${checked}" "fichier lu" "fichiers lus") (échantillon)"
		fi
		ui_kv "échecs" "${failed}"
		if ((${#problems[@]} > 0)); then
			local problem
			for problem in "${problems[@]}"; do
				ui_err "${problem}"
			done
		fi
	fi

	if ((ok == 1)); then
		log_ok "snapshot ${id} vérifié"
		return "${EX_OK}"
	fi
	die "${EX_VERIFY}" "vérification du snapshot ${id} en échec ($(plural "${#problems[@]}" problème))."
}
