# shellcheck enable=all
# shellcheck shell=bash
#
# verify : contrôle d'intégrité d'un snapshot.
#
# Deux niveaux, indépendants de la source actuelle :
#   1. structure : manifeste lisible, statut, parties annoncées présentes ;
#   2. contenu : empreintes SHA-256 si le snapshot en contient, sinon lecture
#      d'un échantillon (détecte les erreurs d'E/S et les fichiers illisibles).

# Volume couvert par les empreintes enregistrées : somme des tailles des
# fichiers listés dans checksums.sha256, croisée avec la liste du dépôt (un seul
# appel, quel que soit le transport). Sert à annoncer la part réellement
# contrôlée quand l'échantillon est partiel.
_verify_covered_bytes() {
	local id=$1
	local sumf listing
	sumf=$(mktemp) || return 1
	if ! repo_get "snapshots/${id}/checksums.sha256" "${sumf}" 2>/dev/null; then
		rm -f -- "${sumf}"
		return 1
	fi
	listing=$(repo_list_files "snapshots/${id}" 2>/dev/null) || listing=""
	if [[ -z ${listing} ]]; then
		rm -f -- "${sumf}"
		return 1
	fi
	printf '%s\n' "${listing}" | awk -F'\t' -v sumf="${sumf}" '
		BEGIN {
			while ((getline l < sumf) > 0) {
				# « <hash>  <chemin> » : le chemin commence à la 67e colonne
				sub(/^[0-9a-f]+  /, "", l)
				want[l] = 1
			}
			close(sumf)
		}
		{ if ($2 in want) s += $1 }
		END { printf "%d\n", s + 0 }'
	rm -f -- "${sumf}"
}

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

	if ! repo_file_exists "snapshots/${id}/manifest.env"; then
		problems+=("manifeste absent ($(dest_path "${dir}/manifest.env"))")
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
			if ! repo_dir_exists "snapshots/${id}/${part}"; then
				problems+=("partie annoncée mais absente : ${part}")
			fi
		done
	fi

	# --- 2. contenu --------------------------------------------------------
	local sumfile=${dir}/checksums.sha256
	local -i used_checksums=0
	local -i claimed=0

	# verify = INTÉGRITÉ. La référence est checksums.sha256, écrite au backup.
	# Sans elle il n'y a rien à comparer : refus net, avec les deux remèdes —
	# un repli silencieux sur la lisibilité donnerait un « vérifié » qui ne parle
	# pas de la même chose. --health est le contrôle léger, et il le dit.
	if ((${OPT_CHECKSUMS:-0} != 0)); then
		die "${EX_USAGE}" "verify n'accepte plus --checksums : c'est son comportement par défaut. Utiliser --health pour le contrôle de lisibilité."
	fi
	local -i use_checksums=0
	if ((${OPT_HEALTH:-0} == 0)); then
		if dest_is_remote; then
			if repo_file_exists "snapshots/${id}/checksums.sha256"; then
				use_checksums=1
			fi
		elif [[ -f ${sumfile} ]]; then
			use_checksums=1
		fi
		if ((use_checksums == 0)); then
			die "${EX_PREFLIGHT}" "le snapshot ${id} n'a pas d'empreintes : son intégrité ne peut pas être vérifiée. « backup --checksums » pour en produire, ou « verify --health » pour un contrôle de lisibilité (structure et lecture seule)."
		fi
	fi

	if dest_is_remote; then
		# Transport ssh : les fichiers du snapshot ne sont pas lisibles ici.
		# • Intégrité : l'assistant du serveur (bsng-verify) recalcule les
		#   empreintes sur SON disque — couverture complète, rien sur le réseau.
		# • --health : lisibilité seulement, et l'échantillon est rapatrié borné
		#   (≤ 8 Mio par fichier, ≤ 32 Mio au total, plafond annoncé) : lire tout
		#   pour constater qu'un fichier s'ouvre n'aurait aucun sens.
		local listing=""
		listing=$(repo_list_files "snapshots/${id}") || listing=""
		if [[ -z ${listing} ]]; then
			problems+=("lecture du dépôt impossible : $(dest_path "${dir}")")
		fi
		local -i sample=${OPT_SAMPLE_ARG:-100}
		((sample > 0)) || sample=100
		local -i cap_file=8388608 cap_total=33554432 pulled=0 total=0
		local picked
		picked=$(mktemp)
		if ((use_checksums != 0)); then
			# Le contrôle tourne SUR le serveur : lecture de son disque, rien sur le
			# réseau, et couverture complète — pas un échantillon rapatrié.
			if ! repo_file_exists "snapshots/${id}/checksums.sha256"; then
				die "${EX_PREFLIGHT}" "le snapshot ${id} n'a pas d'empreintes : son intégrité ne peut pas être vérifiée (backup --checksums)."
			fi
			local hout hrc=0
			hout=$(dest_verify_helper check "$(dest_path "${dir}")" 2>&1) || hrc=$?
			checked=$(printf '%s\n' "${hout}" | sed -n 's/^CHECKED=//p' | head -1)
			[[ ${checked} =~ ^[0-9]+$ ]] || checked=0
			local fl
			while IFS= read -r fl; do
				[[ -n ${fl} ]] || continue
				problems+=("empreinte : ${fl}")
				failed=$((failed + 1))
			done < <(printf '%s\n' "${hout}" | sed -n 's/^FAILED //p')
			if ((hrc != 0)) && ((failed == 0)); then
				# assistant absent, droits, disque : la raison est la dernière ligne
				local why
				why=$(printf '%s\n' "${hout}" | sed '/^CHECKED=/d' | sed '/^$/d' | tail -1)
				problems+=("contrôle des empreintes impossible (code ${hrc}) : ${why:-sans message}")
				failed=$((failed + 1))
			fi
			used_checksums=1
		else
			# sans empreintes : on rapatrie un échantillon et on le lit
			local size path
			while IFS=$'\t' read -r size path; do
				[[ ${size} == "-" ]] && continue
				((size > cap_file)) && continue
				((total + size > cap_total)) && break
				((pulled >= sample)) && break
				printf '%s\n' "${path}" >>"${picked}"
				total=$((total + size))
				pulled=$((pulled + 1))
			done < <(printf '%s\n' "${listing}" | shuf -n 400)
			if ((pulled > 0)); then
				local stage errf err=""
				stage=$(mktemp -d)
				errf=$(mktemp)
				if rsync -a --files-from="${picked}" --rsync-path="$(dest_rsync_path)" \
					-e "$(dest_ssh_cmd)" -- "$(dest_target "$(repo_rel "snapshots/${id}")")/" "${stage}/" \
					2>"${errf}"; then
					rm -f -- "${errf}"
					while IFS= read -r path; do
						checked=$((checked + 1))
						if ! cat -- "${stage}/${path}" >/dev/null 2>&1; then
							failed=$((failed + 1))
							problems+=("illisible : ${path}")
						fi
					done <"${picked}"
				else
					local prc=$?
					failed=$((failed + 1))
					err=$(grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
					problems+=("rapatriement de l'échantillon impossible (code ${prc}) : ${err:-sans message}")
					rm -f -- "${errf}"
				fi
				rm -rf -- "${stage}"
			fi
		fi
		rm -f -- "${picked}"
	elif ((use_checksums != 0)); then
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
			log_info "empreintes ignorées (--no-checksums) : contrôle de lisibilité seulement."
		fi
	fi

	# --- rapport -----------------------------------------------------------
	local -i ok=0
	if ((failed == 0 && ${#problems[@]} == 0)); then
		ok=1
	fi
	# Le mode est nommé dans les deux sorties : un rapport qui dit « vérifié »
	# sans dire de quoi est exactement le flou qu'on supprime.
	local mode_name
	if ((used_checksums == 1)); then
		local ck_m
		ck_m=$(snap_manifest_get "${id}" CHECKSUMS 2>/dev/null) || ck_m=""
		if [[ ${ck_m} == random ]]; then
			mode_name="checksums-random"
		else
			mode_name="checksums-full"
		fi
	else
		mode_name="health"
	fi

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"snapshot":"%s","status":"%s","mode":"%s","checksums":%s,"checked":%s,"failed":%s,"ok":%s,"problems":[' \
			"$(json_escape "${id}")" "$(json_escape "${status}")" "$(json_escape "${mode_name}")" \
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
		case ${mode_name} in
		checksums-full) ui_kv "contrôle" "$(plural "${checked}" empreinte) SHA-256 (tous les fichiers enregistrés)" ;;
		checksums-random)
			# Un échantillon n'est pas « presque complet » : on dit le volume
			# couvert et sa part du snapshot, plutôt que de laisser croire.
			local cov=0 tot=0 pct=""
			tot=$(snap_manifest_get "${id}" SIZE_BYTES 2>/dev/null) || tot=0
			[[ ${tot} =~ ^[0-9]+$ ]] || tot=0
			cov=$(_verify_covered_bytes "${id}")
			[[ ${cov} =~ ^[0-9]+$ ]] || cov=0
			if ((tot > 0)); then
				pct=$(awk -v c="${cov}" -v t="${tot}" 'BEGIN { printf "%.1f", (100 * c / t) }')
				ui_kv "contrôle" "$(plural "${checked}" empreinte) SHA-256 — $(fmt_bytes "${cov}") sur $(fmt_bytes "${tot}") (${pct} %)"
			else
				ui_kv "contrôle" "$(plural "${checked}" empreinte) SHA-256 d'un échantillon ($(fmt_bytes "${cov}"))"
			fi
			;;
		*) ui_kv "contrôle" "structure + lisibilité, $(plural "${checked}" "fichier lu" "fichiers lus") (--health)" ;;
		esac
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
