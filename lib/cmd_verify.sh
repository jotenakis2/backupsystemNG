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
	if ! repo_get "$(snap_rel "${id}")/checksums.sha256" "${sumf}" 2>/dev/null; then
		rm -f -- "${sumf}"
		return 1
	fi
	listing=$(repo_list_files "$(snap_rel "${id}")" 2>/dev/null) || listing=""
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

# verify — les DEUX arbres par défaut.
#
# Vérifier ne modifie rien : exiger un choix alors que la réponse ne coûte qu'une
# lecture serait une gêne sans contrepartie. --part restreint à un arbre ; sans
# --part, on vérifie tout ce que ce snapshot contient, et un identifiant absent
# d'un arbre n'est pas une erreur — un run '--only data' n'a pas d'arbre system.
cmd_verify() {
	# Le contexte doit être posé AVANT la boucle : sans lui, SNAP_ROOT est vide
	# et chaque arbre paraît absent — la vérification répondrait « rien à faire »
	# sur un dépôt plein.
	ctx_load
	dest_verify_identity
	need_cmd sha256sum
	local -a fams=()
	case ${OPT_PART:-} in
	system | data) fams=("${OPT_PART}") ;;
	all | "") fams=(system data) ;;
	*) die "${EX_USAGE}" "unknown part: ${OPT_PART}" ;;
	esac
	local -i rc=0 seen=0
	local fam
	for fam in "${fams[@]}"; do
		SNAP_FAMILY=${fam}
		if ! snap_ref_has "${OPT_SNAPSHOT}"; then
			if ((${#fams[@]} == 1)); then
				die "${EX_PREFLIGHT}" "snapshot ${OPT_SNAPSHOT} has no ${fam} tree"
			fi
			continue
		fi
		seen=$((seen + 1))
		log_info "family: ${fam}"
		_verify_tree || rc=$?
	done
	# Aucune famille ne porte cette référence : c'est un snapshot inconnu, pas
	# « rien à vérifier ».
	if ((seen == 0)); then
		die "${EX_PREFLIGHT}" "snapshot not found: ${OPT_SNAPSHOT:-latest} (neither system nor data tree)"
	fi
	return "${rc}"
}

# Vérification d'UN arbre (SNAP_FAMILY déjà posée et CONTEXTE DÉJÀ CHARGÉ).
#
# Surtout pas de ctx_load ici : il réinitialise SNAP_FAMILY à « system » (c'est
# son défaut neutre), donc la boucle appelante choisirait l'arbre data puis
# lirait le système — un verify silencieusement faux, qui plus est rassurant.
_verify_tree() {

	if [[ -n ${OPT_SAMPLE_ARG:-} && ! ${OPT_SAMPLE_ARG} =~ ^[0-9]+$ ]]; then
		die "${EX_USAGE}" "--sample expects a positive integer (0 = all): '${OPT_SAMPLE_ARG}'."
	fi

	# snap_resolve pose SNAP_FAMILY : --part choisit l'arbre (system ou data),
	# et sans --part un identifiant présent des deux
	# côtés est refusé (4) plutôt que deviné.
	# L'arbre est DÉJÀ décidé par l'appelant. La résolution lit --part et non un
	# paramètre : on le pose explicitement le temps de l'appel, sinon elle
	# chercherait l'identifiant dans les deux arbres, où il est ambigu.
	# On ne restaure PAS --part ensuite : les contrôles de structure s'en servent
	# pour savoir quel sous-arbre doit exister. Le remettre à vide après la
	# résolution leur ferait chercher un arbre que l'appelant a déjà choisi.
	OPT_PART=${SNAP_FAMILY}
	OPT_PART_SET=1
	snap_resolve "${OPT_SNAPSHOT}" || true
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

	if ! repo_file_exists "$(snap_rel "${id}")/manifest.env"; then
		problems+=("manifest missing ($(dest_path "${dir}/manifest.env"))")
	fi
	if [[ ${status} != "success" && ${status} != "success_warnings" ]]; then
		problems+=("manifest status: ${status}")
	fi
	local part
	if [[ -z ${parts} ]]; then
		problems+=("no part announced in the manifest")
	else
		local -a part_list=()
		read -r -a part_list <<<"${parts//,/ }"
		for part in "${part_list[@]}"; do
			if ! repo_dir_exists "$(snap_rel "${id}")/${part}"; then
				problems+=("part announced but missing: ${part}")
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
		die "${EX_USAGE}" "verify no longer accepts --checksums: that is its default behaviour. Use --health for the readability check."
	fi
	local -i use_checksums=0
	if ((${OPT_HEALTH:-0} == 0)); then
		if dest_is_remote; then
			if repo_file_exists "$(snap_rel "${id}")/checksums.sha256"; then
				use_checksums=1
			fi
		elif [[ -f ${sumfile} ]]; then
			use_checksums=1
		fi
		if ((use_checksums == 0)); then
			die "${EX_PREFLIGHT}" "snapshot ${id} has no checksums: its integrity cannot be verified. 'backup --checksums' to produce them, or 'verify --health' for a readability check (structure and read only)."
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
		listing=$(repo_list_files "$(snap_rel "${id}")") || listing=""
		if [[ -z ${listing} ]]; then
			problems+=("cannot read the repository: $(dest_path "${dir}")")
		fi
		local -i sample=${OPT_SAMPLE_ARG:-100}
		((sample > 0)) || sample=100
		local -i cap_file=8388608 cap_total=33554432 pulled=0 total=0
		local picked
		picked=$(mktemp)
		if ((use_checksums != 0)); then
			# Le contrôle tourne SUR le serveur : lecture de son disque, rien sur le
			# réseau, et couverture complète — pas un échantillon rapatrié.
			if ! repo_file_exists "$(snap_rel "${id}")/checksums.sha256"; then
				die "${EX_PREFLIGHT}" "snapshot ${id} has no checksums: its integrity cannot be verified (backup --checksums)."
			fi
			local hout hrc=0
			hout=$(dest_verify_helper check "$(dest_path "${dir}")" 2>&1) || hrc=$?
			checked=$(printf '%s\n' "${hout}" | sed -n 's/^CHECKED=//p' | head -1)
			[[ ${checked} =~ ^[0-9]+$ ]] || checked=0
			local fl
			while IFS= read -r fl; do
				[[ -n ${fl} ]] || continue
				problems+=("checksum: ${fl}")
				failed=$((failed + 1))
			done < <(printf '%s\n' "${hout}" | sed -n 's/^FAILED //p')
			if ((hrc != 0)) && ((failed == 0)); then
				# assistant absent, droits, disque : la raison est la dernière ligne
				local why
				why=$(printf '%s\n' "${hout}" | sed '/^CHECKED=/d' | sed '/^$/d' | tail -1)
				problems+=("checksum check impossible (code ${hrc}): ${why:-no message}")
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
					-e "$(dest_ssh_cmd)" -- "$(dest_target "$(repo_rel "$(snap_rel "${id}")")")/" "${stage}/" \
					2>"${errf}"; then
					rm -f -- "${errf}"
					while IFS= read -r path; do
						checked=$((checked + 1))
						if ! cat -- "${stage}/${path}" >/dev/null 2>&1; then
							failed=$((failed + 1))
							problems+=("unreadable: ${path}")
						fi
					done <"${picked}"
				else
					local prc=$?
					failed=$((failed + 1))
					err=$(grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
					problems+=("sample fetch failed (code ${prc}): ${err:-no message}")
					rm -f -- "${errf}"
				fi
				rm -rf -- "${stage}"
			fi
		fi
		rm -f -- "${picked}"
	elif ((use_checksums != 0)); then
		if [[ ! -f ${sumfile} ]]; then
			die "${EX_PREFLIGHT}" "snapshot ${id} has no checksums: run 'backup --checksums' to produce them."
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
				problems+=("checksum: ${line}")
				failed=$((failed + 1))
				seen=1
			done <<<"${out}"
			# sha256sum peut échouer sans écrire « FAILED » (fichier de sommes
			# malformé, disque illisible) : le code seul fait alors foi.
			if ((seen == 0)); then
				problems+=("checksums: sha256sum failed (code ${rc})")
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
				problems+=("unreadable: ${file#"${dir}"/}")
			fi
		done
		if [[ -f ${sumfile} ]]; then
			log_info "checksums ignored (--no-checksums): readability check only."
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
		ui_kv "status" "${status}"
		ui_kv "files (manifest)" "${files}"
		case ${mode_name} in
		checksums-full) ui_kv "check" "SHA-256 checksums: ${checked} (all recorded files)" ;;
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
				ui_kv "check" "SHA-256 checksums: ${checked} — $(fmt_bytes "${cov}") of $(fmt_bytes "${tot}") (${pct} %)"
			else
				ui_kv "check" "SHA-256 checksums from a sample ($(fmt_bytes "${cov}"))"
			fi
			;;
		*) ui_kv "check" "structure + readability, files read: ${checked} (--health)" ;;
		esac
		ui_kv "failures" "${failed}"
		if ((${#problems[@]} > 0)); then
			local problem
			for problem in "${problems[@]}"; do
				ui_err "${problem}"
			done
		fi
	fi

	if ((ok == 1)); then
		log_ok "snapshot ${id} verified"
		return "${EX_OK}"
	fi
	die "${EX_VERIFY}" "verification of snapshot ${id} failed ($(plural "${#problems[@]}" problem))."
}
