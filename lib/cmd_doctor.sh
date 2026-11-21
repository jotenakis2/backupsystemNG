# shellcheck enable=all
# shellcheck shell=bash
#
# doctor : diagnostic sans effet de bord. Sortie lisible ou JSON.
# Code 0 si tout est vert, EX_PREFLIGHT si au moins un contrôle échoue.

DOC_FAILS=0
DOC_WARNS=0
DOC_ROWS=()

_doc_row() {
	local level=$1 label=$2 detail=$3
	DOC_ROWS+=("${level}"$'\x1f'"${label}"$'\x1f'"${detail}")
	case ${level} in
	FAIL) DOC_FAILS=$((DOC_FAILS + 1)) ;;
	WARN) DOC_WARNS=$((DOC_WARNS + 1)) ;;
	esac
}

# Un chemin est-il couvert par une des entrées d'une liste d'exclusion rsync ?
# Les motifs sont évalués simplement : '*' ne traverse pas '/', '**' si. Un
# motif non convertible est considéré comme excluant (prudence : on ne veut pas
# alerter à tort sur un instantané que l'utilisateur a déjà écarté).
_excl_match() {
	local rel=$1 file=$2 line pat re
	# on compare des chemins relatifs homogènes : sans « / » initial
	rel=${rel#/}
	[[ -r ${file} ]] || return 1
	while IFS= read -r line; do
		line=${line%%#*}
		line=${line#"${line%%[![:space:]]*}"}
		line=${line%"${line##*[![:space:]]}"}
		[[ -n ${line} ]] || continue
		# motif ancré : on compare au chemin relatif à la racine du transfert
		pat=${line#/}
		pat=${pat%/}
		# « /.snapshots/* » écarte tout le contenu : le dossier lui-même n'est
		# pas copié. Sans cette règle, doctor signalerait un instantané déjà exclu.
		[[ ${pat} == "${rel}/*" || ${pat} == "${rel}/**" ]] && return 0
		if [[ ${pat} == *"*"* ]]; then
			re=${pat//./\\.}
			re=${re//\*\*/.*}
			re=${re//\*/[^/]*}
			[[ ${rel} =~ ^${re}(/|$) ]] && return 0
		else
			[[ ${rel} == "${pat}" || ${rel} == "${pat}"/* ]] && return 0
		fi
	done <"${file}"
	return 1
}

# Un chemin est-il l'une des sources (partie spécifique) ou sous l'une d'elles ?
_is_source_tree() {
	local abs=$1 src
	for src in ${CFG[SOURCES]:-}; do
		src=${src%/}
		[[ ${abs} == "${src}" || ${abs} == "${src}"/* ]] && return 0
	done
	return 1
}

# Sous-volumes btrfs sous la source complète : les instantanés (snapper,
# timeshift, création manuelle) sont des sous-volumes. Sauvegardés, ils coûtent
# des heures et de l'espace ; il faut les exclure explicitement, et le dire.
# Chaîne ssh complète, testée étape par étape. Un run qui échoue à
# l'authentification, au sudo distant ou à la traduction de chemin ne doit pas
# se découvrir au moment de la sauvegarde.
_doc_ssh_chain() {
	if [[ $(dest_transport) != ssh ]]; then
	_doc_row OK "transport" "local (aucun ssh requis)"
		return 0
	fi
	if ! have_cmd ssh; then
		_doc_row FAIL "transport ssh" "commande ssh absente"
		return 0
	fi
	local err out
	err=$(mktemp)
	if ! dest_rsh true 2>"${err}"; then
		_doc_row FAIL "transport ssh" "connexion refusée : $(tr '\n' ' ' <"${err}" | cut -c1-120)"
		rm -f -- "${err}"
		return 0
	fi
	_doc_row OK "transport ssh · connexion" "${CFG[SSH_HOST]} joignable"

	if ! dest_rsh "$(dest_rsync_path)" --version >/dev/null 2>&1; then
		_doc_row FAIL "transport ssh · rsync" "refusé sur ${CFG[SSH_HOST]} (règle sudo NOPASSWD ?)"
	else
		_doc_row OK "transport ssh · rsync" "disponible en root"
	fi

	local remote l r
	remote=$(dest_path "${DEST_REPO}")
	if out=$(dest_rsh stat -c %i -- "${remote}" 2>"${err}"); then
		r=$(printf '%s\n' "${out}" | awk 'NF { v = $1 } END { print v }')
		l=$(stat -c %i -- "${DEST_REPO}" 2>/dev/null) || l=""
		if [[ -n ${r} && -n ${l} && ${r} != "${l}" ]]; then
			_doc_row FAIL "transport ssh · chemin" "${remote} (${r}) et ${DEST_REPO} (${l}) : pas la même arborescence"
		elif [[ -z ${r} ]]; then
			_doc_row FAIL "transport ssh · chemin" "${remote} invisible pour ${CFG[SSH_HOST]}"
		else
			_doc_row OK "transport ssh · chemin" "${remote} (inode ${r})"
		fi
	else
		_doc_row FAIL "chemin distant" "${remote} inaccessible : $(tr '\n' ' ' <"${err}" | cut -c1-120)"
	fi
	rm -f -- "${err}"

	# L'assistant de suppression : sans lui, une suppression de snapshot repasse
	# par NFS et prend des heures. Il refuse un chemin vide (code 2) : c'est la
	# réponse attendue, et la preuve que le sudo distant fonctionne.
	if have_cmd ssh; then
		# empreintes : sans cet assistant, CHECKSUMS est impossible en ssh
		if dest_rsh sudo -n /usr/local/sbin/bsng-verify >/dev/null 2>&1; then
			_doc_row OK "transport ssh · empreintes" "bsng-verify disponible (CHECKSUMS possible)"
		else
			_doc_row WARN "transport ssh · empreintes" "bsng-verify absent : CHECKSUMS indisponible en ssh (sudo bash prepare-nas.sh --apply)"
		fi
		if dest_rsh sudo -n /usr/local/sbin/bsng-rmtree >/dev/null 2>&1; then
			_doc_row OK "suppression distante" "bsng-rmtree disponible en root"
		else
			local rc=0
			dest_rsh sudo -n /usr/local/sbin/bsng-rmtree >/dev/null 2>&1 || rc=$?
			if ((rc == 2)); then
				_doc_row OK "transport ssh · suppression" "bsng-rmtree disponible"
			else
				_doc_row WARN "transport ssh · suppression" "bsng-rmtree absent ou non autorisé : les suppressions passeront par NFS"
			fi
		fi
	fi
	return 0
}

_doc_btrfs_snapshots() {
	local src=${CFG[FULL_SOURCE]:-/}
	[[ -n ${src} ]] || return 0
	[[ $(stat -f -c %T -- "${src}" 2>/dev/null) == btrfs ]] || return 0
	if ! have_cmd btrfs; then
		_doc_row WARN "sous-volumes btrfs" "btrfs-progs absent : instantanés non listables"
		return 0
	fi
	local mnt list
	mnt=$(findmnt -n -o TARGET -T "${src}" 2>/dev/null) || mnt=""
	[[ -n ${mnt} ]] || return 0
	if ! list=$(btrfs subvolume list -- "${mnt}" 2>/dev/null); then
		_doc_row WARN "sous-volumes btrfs" "liste illisible (droits root requis)"
		return 0
	fi
	local -a pending=()
	local path abs rel fsroot mntsrc
	fsroot=$(findmnt -n -o FSROOT -T "${src}" 2>/dev/null) || fsroot=""
	fsroot=${fsroot%/}
	mntsrc=$(findmnt -n -o TARGET -T "${src}" 2>/dev/null) || mntsrc=""
	while IFS= read -r path; do
		[[ -n ${path} ]] || continue
		# « btrfs subvolume list » donne des chemins depuis la RACINE du système
		# de fichiers (« @ », « @home »), pas depuis le montage. Sans la
		# traduction, /@home serait annoncé comme un instantané de /.
		# findmnt donne « /@ » (avec la barre), btrfs liste « @home » (sans) :
		# les deux formes doivent être ramenées à la même.
		local pre=${fsroot#/}
		if [[ -n ${pre} ]]; then
			[[ ${path} == "${pre}" || ${path} == "${pre}"/* ]] || continue
			rel=${path#"${pre}"}
		else
			rel="/${path#/}"
		fi
		[[ -z ${rel} || ${rel} == / ]] && continue
		[[ ${rel} == /* ]] || rel="/${rel}"
		abs="${src%/}${rel}"
		# un sous-volume monté ailleurs n'est pas dans ce parcours
		[[ -n ${mntsrc} && $(findmnt -n -o TARGET -T "${abs}" 2>/dev/null) == "${mntsrc}" ]] || continue
		# hors du périmètre sauvegardé : rien à dire
		[[ ${src} == / || ${abs} == "${src%/}"/* ]] || continue
		_is_source_tree "${abs}" && continue
		_excl_match "${abs#"${src%/}"}" "${CFG[EXCLUDE_FULL]:-}" && continue
		pending+=("${abs}")
	done < <(printf '%s\n' "${list}" | sed -n 's/.* path //p')
	if ((${#pending[@]} == 0)); then
		_doc_row OK "instantanés btrfs" "sous-volumes hors périmètre ou déjà exclus"
	else
		_doc_row WARN "instantanés btrfs" "$(plural "${#pending[@]}" "sous-volume non exclu") : ${pending[*]} — ajoutez-les à ${CFG[EXCLUDE_FULL]:-la liste de la configuration}, sinon ils sont sauvegardés en entier"
	fi
}

_doc_print() {
	local level=$1 label=$2 detail=$3
	case ${level} in
	# même étiquette que le reste de l'outil : la couleur verte porte le verdict
	OK) printf '%s%s%s %s %s\n' "${C_GREEN}" "$(ui_tag_pad INFO)" "${C_RESET}" "$(ui_pad "${label}" 28)" "${detail}" ;;
	WARN) printf '%s%s%s %s %s\n' "${C_YELLOW}" "$(ui_tag_pad WARN)" "${C_RESET}" "$(ui_pad "${label}" 28)" "${detail}" ;;
	FAIL) printf '%s%s%s %s %s\n' "${C_RED}" "$(ui_tag_pad ERROR)" "${C_RESET}" "$(ui_pad "${label}" 28)" "${detail}" ;;
	esac
}

cmd_doctor() {
	local -a required=(rsync tar zstd flock findmnt df awk sed grep find date cut sort cp mv rm mkdir install sha256sum mktemp realpath shuf xargs)
	local -a missing=()
	local cmd
	for cmd in "${required[@]}"; do
		have_cmd "${cmd}" || missing+=("${cmd}")
	done
	if ((${#missing[@]} > 0)); then
		_doc_row FAIL "dépendances" "manquantes : ${missing[*]}"
	else
		_doc_row OK "dépendances" "${#required[@]} commandes présentes"
	fi

	if ((BASH_VERSINFO[0] >= 5)); then
		_doc_row OK "bash" "${BASH_VERSION}"
	else
		_doc_row FAIL "bash" "${BASH_VERSION} : version 5 minimum requise"
	fi

	if [[ -f $(config_file_path) ]]; then
		_doc_row OK "configuration" "$(config_file_path)"
		local mode
		mode=$(stat -c '%a' -- "$(config_file_path)")
		# seuls les bits d'écriture groupe/autres sont dangereux
		local others=${mode: -1}
		local group=${mode: -2:1}
		if [[ ${others} =~ [2367] || ${group} =~ [2367] ]]; then
			_doc_row WARN "permissions" "$(config_file_path) est modifiable par le groupe/autres (${mode})"
		else
			_doc_row OK "permissions" "${mode}"
		fi
		CONFIG_SOFT=1
		local rc=0
		config_load "$(config_file_path)" || rc=$?
		CONFIG_SOFT=0
		if ((rc == 0)); then
			_doc_row OK "configuration lisible" "${#CFG[@]} clés"
			if config_validate relaxed >/dev/null; then
				_doc_row OK "configuration valide" ""
			else
				_doc_row FAIL "configuration invalide" "lancer 'backupsystem config check'"
			fi
		else
			_doc_row FAIL "configuration illisible" "$(config_file_path)"
		fi
	else
		_doc_row FAIL "configuration" "absente : lancer 'backupsystem init'"
	fi

	if [[ -n ${CFG[DESTINATION]:-} ]]; then
		ctx_load soft
		local dest=${DEST_RAW}
		if [[ -d ${dest} ]]; then
			_doc_row OK "destination" "${dest}"
		else
			_doc_row FAIL "destination" "absente : ${dest}"
		fi
		# Coût des empreintes : une information, pas un avertissement. Le nombre
		# n'est pas une promesse — c'est l'ordre de grandeur du calcul, et surtout
		# l'endroit où la lecture a lieu.
		if dest_is_remote; then
			_doc_row OK "coût des empreintes" "calcul et contrôle sur le disque du serveur : rien sur le réseau"
		else
			case $(dest_transport) in
			mountpoint)
				_doc_row OK "coût des empreintes" "lecture complète À TRAVERS LE RÉSEAU : dure le temps du snapshot"
				;;
		*)
				_doc_row OK "coût des empreintes" "lecture locale complète (~2 Gio/s ; disque lent : moins)"
				;;
			esac
		fi
		if dest_is_initialized; then
			dest_identity_fs
			local rec_uuid=${ID_FS_UUID} rec_dev=${ID_FS_DEVICE} rec_mount=${ID_FS_MOUNT} rec_kind=${ID_KIND}
			if dest_fs_read "${dest}"; then
				local cur_uuid=${DEST_FS_UUID} cur_dev=${DEST_FS_DEVICE} cur_mount=${DEST_FS_MOUNT}
				if [[ -n ${rec_uuid} ]]; then
					if [[ ${rec_uuid} == "${cur_uuid}" ]]; then
						_doc_row OK "système de fichiers" "uuid ${cur_uuid} (${cur_dev} sur ${cur_mount})"
					else
						_doc_row FAIL "système de fichiers" "enregistré ${rec_uuid}, trouvé ${cur_uuid:-aucun} (${cur_dev} sur ${cur_mount})"
					fi
				else
					if [[ ${rec_dev} == "${cur_dev}" && ${rec_mount} == "${cur_mount}" ]]; then
						# NFS, CIFS, tmpfs, exFAT : pas d'UUID de superbloc côté
						# client, l'identité repose sur l'export et son montage
						_doc_row OK "système de fichiers" "${cur_dev} sur ${cur_mount} (pas d'UUID : contrôlé par device + point de montage)"
					else
						_doc_row FAIL "système de fichiers" "enregistré ${rec_dev} sur ${rec_mount}, trouvé ${cur_dev} sur ${cur_mount}"
					fi
				fi
				if [[ ${rec_kind} == "local" ]]; then
					_doc_row WARN "destination locale" "sauvegarde sur le même système de fichiers que /"
				fi
			else
				_doc_row FAIL "système de fichiers" "illisible pour ${dest}"
			fi
		fi
		if dest_is_initialized; then
			_doc_row OK "identité" "$(dest_identity_value uuid || printf '?')"
		else
			_doc_row FAIL "identité" "destination non initialisée"
		fi
		local free
		if free=$(dest_free_bytes "${dest}"); then
			_doc_row OK "espace libre" "$(fmt_bytes "${free}")"
		else
			_doc_row WARN "espace libre" "illisible"
		fi
		if [[ -f ${CFG[EXCLUDE_FULL]} ]]; then
			_doc_row OK "exclusions full" "${CFG[EXCLUDE_FULL]}"
			# /.snapshots copié, c'est N copies du système (snapper) : coût et
			# durée multipliés sans le moindre avertissement.
			if [[ -d /.snapshots ]] && ! grep -qE '^/\.snapshots' "${CFG[EXCLUDE_FULL]}"; then
				_doc_row WARN "instantanés système" "/.snapshots existe et n'est pas exclu de EXCLUDE_FULL : chaque instantané serait copié"
			fi
		else
			_doc_row WARN "exclusions full" "absentes : ${CFG[EXCLUDE_FULL]}"
		fi
		if [[ -f ${CFG[EXCLUDE_SPECIFIC]} ]]; then
			_doc_row OK "exclusions specific" "${CFG[EXCLUDE_SPECIFIC]}"
		else
			_doc_row WARN "exclusions specific" "absentes : ${CFG[EXCLUDE_SPECIFIC]}"
		fi

		local -a srcs=()
		mapfile -t srcs < <(config_sources)
		local src label
		# une seule source = « source spécifique », plusieurs = « sources spécifiques »
		if ((${#srcs[@]} > 1)); then
			label="sources spécifiques"
		else
			label="source spécifique"
		fi
		for src in "${srcs[@]}"; do
			if [[ -d ${src} ]]; then
				_doc_row OK "${label}" "${src}"
			else
				_doc_row FAIL "${label}" "absente : ${src}"
			fi
		done

		# cohérence : /home exclu du full mais absent des sources spécifiques
		if [[ ${CFG[FULL_SOURCE]} == "/" ]] && is_true "${CFG[BACKUP_FULL]}" && [[ -f ${CFG[EXCLUDE_FULL]} ]] && grep -qxF '/home/*' "${CFG[EXCLUDE_FULL]}"; then
			local -i has_home=0
			for src in "${srcs[@]}"; do
				if [[ ${src} == "/home" ]]; then
					has_home=1
				fi
			done
			if ((has_home == 0)); then
				_doc_row WARN "couverture /home" "/home est exclu du full et absent de SOURCES : rien ne couvre /home"
			fi
		fi

		if dest_is_initialized; then
			local id latest
			id=$(snap_latest) || id=""
			if [[ -n ${id} ]]; then
				_doc_row OK "dernier snapshot" "${id}"
				local status display_status wcodes
				status=$(snap_manifest_get "${id}" STATUS) || status="?"
				display_status=${status}
				if [[ ${status} == "success_warnings" ]]; then
					wcodes=$(snap_manifest_get "${id}" WARNING_CODES) || wcodes=""
					if [[ -n ${wcodes} ]]; then
						display_status="success_warnings (${wcodes})"
					fi
					_doc_row WARN "statut dernier" "${display_status}"
				elif [[ ${status} == "success" ]]; then
					_doc_row OK "statut dernier" "${display_status}"
				else
					_doc_row WARN "statut dernier" "${display_status}"
				fi
			else
				_doc_row WARN "dernier snapshot" "aucun"
			fi
		fi

		if [[ -n ${CFG[RCLONE_REMOTE]:-} ]]; then
			if have_cmd rclone; then
				_doc_row OK "rclone" "${CFG[RCLONE_REMOTE]}"
			else
				_doc_row WARN "rclone" "configuré mais absent"
			fi
		fi
		if [[ -n ${CFG[EMAIL]:-} ]]; then
			if have_cmd "${CFG[MAIL_COMMAND]:-mail}"; then
				_doc_row OK "courriel" "${CFG[EMAIL]}"
			else
				_doc_row WARN "courriel" "configuré mais ${CFG[MAIL_COMMAND]:-mail} absent"
			fi
		fi
	fi

	_doc_ssh_chain
	_doc_btrfs_snapshots

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"fails":%s,"warns":%s,"checks":[' "${DOC_FAILS}" "${DOC_WARNS}"
		local first=1 row level label detail
		for row in "${DOC_ROWS[@]}"; do
			IFS=$'\x1f' read -r level label detail <<<"${row}"
			((first == 1)) || printf ','
			first=0
			printf '{"level":"%s","check":"%s","detail":"%s"}' \
				"$(_doc_json "${level}")" "$(_doc_json "${label}")" "$(_doc_json "${detail}")"
		done
		printf ']}\n'
	else
		local row
		for row in "${DOC_ROWS[@]}"; do
			IFS=$'\x1f' read -r level label detail <<<"${row}"
			_doc_print "${level}" "${label}" "${detail}"
		done
		printf '\n%s en échec, %s.\n' "$(plural "${DOC_FAILS}" contrôle)" "$(plural "${DOC_WARNS}" avertissement)"
	fi

	if ((DOC_FAILS > 0)); then
		# sortie directe : un 'return' non nul déclencherait le piège ERR
		exit "${EX_PREFLIGHT}"
	fi
	if ((${OPT_STRICT:-0} != 0 && DOC_WARNS > 0)); then
		exit "${EX_PREFLIGHT}"
	fi
	return "${EX_OK}"
}

_doc_json() {
	json_escape "$1"
}
