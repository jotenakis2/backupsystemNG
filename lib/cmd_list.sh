# shellcheck enable=all
# shellcheck shell=bash
#
# list : snapshots, parties, fichiers. Sortie tableau ou JSON.
#
# Les snapshots vivent dans DEUX arbres (snapshots/system, snapshots/data) :
# la liste les montre tous les deux avec une colonne FAMILY, et le JSON porte un
# champ « family » par snapshot. Sans cela, deux snapshots de même identifiant
# (un par arbre) seraient indiscernables.

# Repère de départ de la lecture du dépôt, posé par `cmd_list` : la durée
# annoncée couvre l'identité (ssh) et l'énumération des deux arbres, pas le
# rendu du tableau.
BSNG_LIST_T0=0

_list_json_escape() {
	json_escape "$1"
}

# Rapatrie EN UNE SESSION ce que le tableau affiche : l'identité du dépôt, le
# lien `latest` de chaque arbre et un manifeste par snapshot.
#
# Chaque manifeste lu séparément coûtait une session — une par snapshot pour le
# classement par date, trois de plus par ligne pour statut, parties et codes
# d'avertissement — plus une exploration complète de l'arbre pour la taille
# (2,7 s mesurées sur 209 000 fichiers, donc plusieurs secondes par ligne). Un
# seul rsync borné rapatrie tout, et le tableau se construit sur disque.
#
# Les filtres sont bornés en profondeur : `--include='*/'` descendrait dans les
# 600 000 répertoires des snapshots (une minute par appel, mesuré). Rien n'est
# écrit sur le dépôt, et un dépôt local se lit sur place sans copie.
_list_meta_fetch() { # $1=répertoire recevant la copie
	# Le rapatriement vit dans repo.sh : `verify` s'en sert aussi, pour ne pas
	# relire chaque manifeste en session séparée.
	repo_prefetch_meta "$1"
}

# Lignes du tableau, sur la sortie standard : rang de l'arbre, arbre,
# identifiant, statut, parties, codes d'avertissement, taille, date de départ.
# Un manifeste lu UNE fois fournit les cinq champs affichés : c'est son contrat,
# et il remplace trois lectures distantes par ligne.
_list_rows() { # $1=racine où chercher snapshots/ (copie rapatriée ou dépôt)
	local root=$1
	local -i fam_index=0
	local fam mf id started status parts wcodes size
	local -a lines=()
	for fam in "${SNAP_FAMILIES[@]}"; do
		fam_index=$((fam_index + 1))
		for mf in "${root}"/snapshots/"${fam}"/*/manifest.env; do
			[[ -f ${mf} ]] || continue
			# `latest` est un lien vers un snapshot déjà listé : le suivre
			# ajoutait une ligne « latest » à chaque arbre.
			[[ -L ${mf%/manifest.env} ]] && continue
			id=$(basename -- "$(dirname -- "${mf}")")
			# STARTED_UTC et non l'identifiant : à l'heure d'hiver, l'ordre des
			# identifiants n'est plus l'ordre du temps.
			started=$(sed -n 's/^STARTED_UTC=//p' "${mf}" | head -n1) || started=""
			[[ -n ${started} ]] || started=${id}
			status=$(sed -n 's/^STATUS=//p' "${mf}" | head -n1) || status=""
			parts=$(sed -n 's/^PARTS=//p' "${mf}" | head -n1) || parts=""
			wcodes=$(sed -n 's/^WARNING_CODES=//p' "${mf}" | head -n1) || wcodes=""
			size=$(sed -n 's/^SIZE_BYTES=//p' "${mf}" | head -n1) || size=""
			# Séparateur \x1f et non une tabulation : la tabulation est un blanc
			# pour `read`, donc un champ vide (codes d'avertissement absents)
			# fusionnait deux colonnes et décalait la taille dans la date.
			lines+=("$(printf '%d\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s' \
				"${fam_index}" "${fam}" "${id}" "${status}" "${parts}" "${wcodes}" "${size}" "${started}")")
		done
	done
	((${#lines[@]})) || return 0
	printf '%s\n' "${lines[@]}" | sort -t$'\x1f' -k1,1n -k8,8r
}

# « latest » d'un arbre, SANS aucun appel distant : le lien est dans la copie
# rapatriée (ou dans le dépôt, en transport local), on le lit sur disque.
#
# S'il manque, on retombe sur la ligne la plus récente de l'arbre — déjà triée
# localement — et jamais sur `snap_latest`, qui relisait un manifeste par
# snapshot (sept lectures pour sept snapshots, mesuré : cinq secondes).
_list_latest() { # $1=racine $2=arbre
	local link=$1/snapshots/$2/latest target
	if [[ -L ${link} ]]; then
		target=$(readlink -- "${link}") || target=""
		if [[ -n ${target} ]]; then
			printf '%s\n' "$(basename -- "${target}")"
			return 0
		fi
	fi
	printf '%s\n' "${LIST_NEWEST[$2]:-}"
}

# Tout ce que `list` doit aller chercher, en UNE étape annoncée : rapatriement,
# vérification de l'identité, puis lecture des manifestes. Séparer ces trois
# gestes laissait une attente muette entre deux lignes d'avancement — 2 s
# annoncées, puis 5 s de silence avant le compte.
_list_prepare() { # $1=copie rapatriée (vide : dépôt local) $2=fichier des lignes
	local meta=$1 out=$2
	local root=${DEST_REPO}
	if [[ -n ${meta} ]]; then
		_list_meta_fetch "${meta}" || true
		# Identité déjà rapatriée : la vérification la lit sur disque.
		if [[ -s ${meta}/.backupsystem/identity.json ]]; then
			_DEST_IDENTITY_CACHE=${meta}/.backupsystem/identity.json
		fi
		root=${meta}/${HOST_SAFE}
	fi
	dest_verify_identity
	_list_rows "${root}" >"${out}"
}

# Même cadre que backup, restore et verify : un titre au début, un à la fin.
_list_end_title() {
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return 0
}

cmd_list() {
	local what=${ARGS[0]:-snapshots}
	local meta_root=""

	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank

	ctx_load
	BSNG_LIST_T0=${SECONDS}

	# `list` n'a besoin que de l'identité et des manifestes : un rapatriement
	# unique, puis tout se lit sur disque. `list parts` et `list files` lisent
	# l'arbre lui-même : ils gardent leur chemin.
	local rows_file=""
	if [[ ${what} == snapshots ]]; then
		rows_file=$(mktemp) || die "${EX_FAIL}" "cannot create a temporary file"
		# Dépôt local : rien à rapatrier, on lit sur place.
		if dest_is_remote; then
			meta_root=$(mktemp -d) || die "${EX_FAIL}" "cannot create a temporary directory"
		fi
	fi

	# Pas de colonne d'octets sur la ligne d'avancement : rien ne circule, elle
	# n'annonce que l'attente. Une seule étape annoncée couvre le rapatriement,
	# l'identité et les manifestes.
	local rc=0
	if [[ -n ${rows_file} ]]; then
		UI_SPIN_BYTES=0
		ui_run_with_spinner "reading the repository" _list_prepare "${meta_root}" "${rows_file}" || rc=$?
		UI_SPIN_BYTES=1
		if ((rc != 0)); then
			rm -f -- "${rows_file}"
			if [[ -n ${meta_root} ]]; then rm -rf -- "${meta_root}"; fi
			exit "${rc}"
		fi
	fi

	case ${what} in
	snapshots)
		list_snapshots "${meta_root}" "${rows_file}"
		rm -f -- "${rows_file}"
		if [[ -n ${meta_root} ]]; then rm -rf -- "${meta_root}"; fi
		;;
	parts | parts-of) list_parts ;;
	files) list_files ;;
	archives) list_archives ;;
	*)
		die "${EX_USAGE}" "unknown object for list: ${what} (snapshots, parts, files, archives)"
		;;
	esac
	_list_end_title
}

list_snapshots() { # $1=copie rapatriée (vide : dépôt local) $2=fichier des lignes
	local root=${DEST_REPO}
	# La copie reproduit la racine du dépôt : les snapshots y sont sous le
	# dossier de l'hôte, comme sur le serveur.
	[[ -n ${1:-} ]] && root=$1/${HOST_SAFE}
	# Une passe par arbre : les identifiants et le « latest » sont propres à
	# chacun. L'ordre est celui de l'affichage : system puis data, du plus récent
	# au plus ancien dans chaque arbre.
	local -a rows=()
	local -A latest_of=() per_fam=()
	declare -gA LIST_NEWEST=()
	local fam id latest row
	local -i any=0
	local dump=${2:-}
	[[ -n ${dump} ]] || die "${EX_FAIL}" "missing snapshot rows"
	mapfile -t rows <"${dump}"
	# Les lignes arrivent triées : la première d'un arbre est la plus récente, et
	# sert de repli si le lien `latest` manque.
	for row in "${rows[@]}"; do
		IFS=$'\x1f' read -r _ fam id _ <<<"${row}"
		per_fam["${fam}"]=$((${per_fam[${fam}]:-0} + 1))
		[[ -n ${LIST_NEWEST[${fam}]:-} ]] || LIST_NEWEST["${fam}"]=${id}
		any=1
	done
	for fam in "${SNAP_FAMILIES[@]}"; do
		latest=$(_list_latest "${root}" "${fam}") || latest=""
		latest_of["${fam}"]=${latest}
	done

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"hostname":"%s","snapshots":[' "$(_list_json_escape "${HOST_SAFE}")"
		local first=1 status parts wcodes size started idx
		for row in "${rows[@]}"; do
			IFS=$'\x1f' read -r idx fam id status parts wcodes size started <<<"${row}"
			latest=${latest_of[${fam}]}
			((first == 1)) || printf ','
			first=0
			printf '{"id":"%s","family":"%s","size_bytes":%s,"status":"%s","parts":"%s","latest":%s' \
				"$(_list_json_escape "${id}")" "$(_list_json_escape "${fam}")" \
				"$([[ ${size} =~ ^[0-9]+$ ]] && printf '%s' "${size}" || printf 'null')" \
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

	# Où la lecture a eu lieu : le transport et la destination, en tête du
	# bloc, comme au démarrage d'une sauvegarde. Deux dépôts — ou deux
	# transports — ne rendent plus le même tableau sans le dire.
	log_info_row "transport ($(dest_transport))" "$(dest_transport_target)"
	log_info_row destination "${DEST_RAW}"

	if ((any == 0)); then
		ui_info "no snapshot in ${SNAP_ROOT} (system, data)"
		return "${EX_OK}"
	fi

	# Ce que la lecture a trouvé, avant le tableau, et en combien de temps : sur
	# un dépôt distant la commande passait dix secondes sans rien dire, puis
	# alignait des lignes sans qu'on sache combien elles étaient. Le compte est
	# donné par arbre — deux snapshots de même identifiant cohabitent.
	local -i dur=$((SECONDS - BSNG_LIST_T0))
	((dur >= 0)) || dur=0
	local fam_bits="" f
	for f in "${SNAP_FAMILIES[@]}"; do
		fam_bits+="${fam_bits:+, }${f} ${per_fam[${f}]:-0}"
	done
	log_info_row "snapshots" "${#rows[@]} (${fam_bits}) · $(fmt_duration "${dur}")"
	ui_blank

	# --quiet promet « une ligne sur la sortie standard : la conclusion du run ».
	# Le tableau partait quand même, donc le drapeau était ignoré, et un
	# `list --quiet` dans un script rendait trente lignes au lieu d'une. Qui veut
	# le tableau ne passe pas --quiet (ou lit --json).
	if ((${OPT_QUIET:-0} != 0)); then
		log_conclusion "list${OPT_PARTS:+ (${OPT_PARTS})}: $(plural "${#rows[@]}" snapshot) — ${fam_bits:-none} · $(fmt_duration "${dur}")"
		return "${EX_OK}"
	fi

	local status parts mark display_status wcodes size started idx
	# Largeur de la colonne STATUS calculée sur le CONTENU : un statut
	# « success_warnings (linkdest) » fait 28 caractères et débordait les 22
	# prévus, décalant toutes les colonnes suivantes. Le plancher reste 22 pour
	# que l'en-tête garde sa place sur un dépôt sans avertissement.
	local -i w_status=22
	# Même règle pour la colonne SNAPSHOT ID : 24 caractères pour un identifiant
	# ordinaire, mais un snapshot étiqueté (`--sample`) en fait 31, et débordait
	# sur FAMILY — mesuré sur `list` après deux `backup --sample`.
	local -i w_id=28
	local prow pstatus pcodes
	for prow in "${rows[@]}"; do
		IFS=$'\x1f' read -r idx fam id pstatus parts pcodes size started <<<"${prow}"
		[[ ${pstatus} == "success_warnings" && -n ${pcodes} ]] && pstatus="success_warnings (${pcodes})"
		((${#pstatus} > w_status)) && w_status=${#pstatus}
		((${#id} > w_id)) && w_id=${#id}
	done
	((w_status > 40)) && w_status=40
	((w_id > 48)) && w_id=48
	# Une colonne NUM : elle sert à désigner une ligne sans recopier un
	# identifiant de 24 caractères, et elle suit l'ordre d'affichage (system puis
	# data, du plus récent au plus ancien dans chaque arbre).
	printf '%3s %s %s %s %s %s %s\n' "NUM" "$(ui_pad "SNAPSHOT ID" "${w_id}")" \
		"$(ui_pad FAMILY 7)" "$(ui_pad STATUS "${w_status}")" "$(ui_pad SIZE 12)" \
		"$(ui_pad PARTS 20)" "MARKER"
	local -i num=0
	for row in "${rows[@]}"; do
		IFS=$'\x1f' read -r idx fam id status parts wcodes size started <<<"${row}"
		num=$((num + 1))
		latest=${latest_of[${fam}]}
		display_status=${status}
		if [[ ${status} == "success_warnings" && -n ${wcodes} ]]; then
			display_status="success_warnings (${wcodes})"
		fi
		mark=""
		[[ -n ${latest} && ${id} == "${latest}" ]] && mark="← latest"
		# Taille : celle que la sauvegarde a mesurée et écrite au manifeste, et
		# non une remesure de l'arbre. Un manifeste ancien sans la clé n'affiche
		# pas de taille plutôt qu'une fausse.
		local size_txt="-"
		[[ ${size} =~ ^[0-9]+$ ]] && size_txt=$(fmt_bytes "${size}")
		# ui_pad mesure des caractères visibles : `printf '%-22s'` compterait des
		# octets, et un statut accentué (« réussi ») décalerait la colonne.
		printf '%3d %s %s %s %s %s %s\n' "${num}" \
			"$(ui_pad "${id}" "${w_id}")" "$(ui_pad "${fam}" 7)" "$(ui_pad "${display_status}" "${w_status}")" \
			"$(ui_pad "${size_txt}" 12)" "$(ui_pad "${parts}" 20)" "${mark}"
	done
	return "${EX_OK}"
}

# Archives de sortie : les fichiers .tar.zst (et .tar.zst.age) du dossier que
# `archive` écrit — `--output`, sinon ARCHIVE_DIR (même résolution que la
# commande, archive_output_dir). Triées de la plus récente à la plus ancienne.
# Lecture seule : ni le dépôt ni la configuration ne sont modifiés.
list_archives() {
	local out
	out=$(archive_output_dir)
	[[ -n ${out} ]] || _archive_out_required
	if [[ ! -d ${out} ]]; then
		die "${EX_PREFLIGHT}" "archive directory missing: ${out}"
	fi
	local -a files=()
	mapfile -t files < <(find "${out}" -maxdepth 1 -type f \
		\( -name '*.tar.zst' -o -name '*.tar.zst.age' \) -printf '%T@	%f\n' 2>/dev/null |
		sort -rn | cut -f2-)
	if ((${#files[@]} == 0)); then
		if ((${OPT_JSON:-0} != 0)); then
			printf '{"directory":"%s","archives":[]}\n' "$(json_escape "${out}")"
			return "${EX_OK}"
		fi
		if ((${OPT_QUIET:-0} != 0)); then
			log_conclusion "list archives: 0 archive — ${out}"
			return "${EX_OK}"
		fi
		log_info_row "archives" "none in ${out}"
		return "${EX_OK}"
	fi

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"directory":"%s","archives":[' "$(json_escape "${out}")"
		local first=1 f size mtime encrypted
		for f in "${files[@]}"; do
			((first == 1)) || printf ','
			first=0
			size=$(stat -c '%s' -- "${out}/${f}" 2>/dev/null) || size=0
			mtime=$(stat -c '%Y' -- "${out}/${f}" 2>/dev/null) || mtime=0
			encrypted=false
			[[ ${f} == *.age ]] && encrypted=true
			printf '{"name":"%s","size_bytes":%s,"mtime":%s,"encrypted":%s}' \
				"$(json_escape "${f}")" "${size}" "${mtime}" "${encrypted}"
		done
		printf ']}\n'
		return "${EX_OK}"
	fi

	if ((${OPT_QUIET:-0} != 0)); then
		log_conclusion "list archives: $(plural "${#files[@]}" archive) — ${out}"
		return "${EX_OK}"
	fi

	ui_kv "directory" "${out}"
	ui_blank
	# Largeur de la colonne ARCHIVE sur la valeur la plus longue : un nom
	# d'hôte et un identifiant longs ne décalent pas les colonnes suivantes.
	local -i w_name=7
	local f
	for f in "${files[@]}"; do
		((${#f} > w_name)) && w_name=${#f}
	done
	((w_name > 72)) && w_name=72
	printf '%3s %s %s %s %s\n' "NUM" "$(ui_pad ARCHIVE "${w_name}")" \
		"$(ui_pad SIZE 12)" "$(ui_pad DATE 16)" ENCRYPTED
	local -i num=0
	local size size_txt date_txt encrypted
	for f in "${files[@]}"; do
		num=$((num + 1))
		size=$(stat -c '%s' -- "${out}/${f}" 2>/dev/null) || size=0
		mtime=$(stat -c '%Y' -- "${out}/${f}" 2>/dev/null) || mtime=0
		size_txt=$(fmt_bytes "${size}")
		date_txt=$(date -d "@${mtime}" '+%Y-%m-%d %H:%M' 2>/dev/null) || date_txt="${mtime}"
		encrypted="-"
		[[ ${f} == *.age ]] && encrypted="yes"
		printf '%3d %s %s %s %s\n' "${num}" "$(ui_pad "${f}" "${w_name}")" \
			"$(ui_pad "${size_txt}" 12)" "$(ui_pad "${date_txt}" 16)" "${encrypted}"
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
		# Les empreintes sont une donnée DU SNAPSHOT : la dire ici évite à un
		# appelant (la TUI) d'aller sonder le dépôt de son côté, et garde un seul
		# critère — le même que `verify`.
		local has_sum=false
		if repo_file_exists "$(snap_rel "${id}")/checksums.sha256"; then
			has_sum=true
		fi
		printf '],"checksums":%s}\n' "${has_sum}"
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
