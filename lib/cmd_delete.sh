# shellcheck enable=all
# shellcheck shell=bash
#
# delete : suppressions explicites, toujours confirmées, toujours cantonnées
# à leur racine. Aucune suppression n'est un effet de bord d'une sauvegarde.

# Refuse les chemins système comme cible de vidage (RESTORE_DIR_SYSTEM/DATA).
_delete_critical_path() {
	local path
	path=$(realpath -m -- "$1")
	case ${path} in
	/ | /bin | /boot | /dev | /etc | /home | /lib | /lib64 | /opt | /proc | /root | /run | /sbin | /srv | /sys | /usr | /var) return 0 ;;
	*) ;;
	esac
	# refuser aussi tout parent direct d'un répertoire système
	local critical
	for critical in /etc /home /root /usr /var /boot /dev /proc /sys /run; do
		if [[ ${critical} == "${path}/"* ]]; then
			return 0
		fi
	done
	return 1
}

_delete_entries() {
	local dir=$1 entry rel
	local -i bad=0
	local rrc=0
	# En ssh, ${dir} est un chemin du SERVEUR : `[[ -d ]]` et `find` regardaient
	# donc le poste, ne trouvaient rien, et la commande annonçait « logs deleted »
	# avec un code 0 sans avoir rien supprimé. Mesuré : le journal restait.
	if dest_is_remote; then
		rel=$(repo_rel "${dir}")
		local -a names=() listing
		# Le listing passe par une VARIABLE avant mapfile : dans `< <(repo_list
		# …)`, un échec du listing mourait dans le sous-shell — et `2>/dev/null`
		# en plus masquait son message. `names` restait vide, la boucle ne faisait
		# rien, et la commande annonçait « logs deleted » avec un code 0.
		if ! listing=$(repo_list "${rel}"); then
			die "${EX_PREFLIGHT}" "cannot list ${dir}: nothing was deleted (repository unreachable?)."
		fi
		if [[ -n ${listing} ]]; then
			mapfile -t names < <(printf '%s\n' "${listing}" | cut -f2 | sed '/^$/d')
		fi
		for entry in "${names[@]}"; do
			rrc=0
			ui_ticker_start "deleting ${entry}"
			_safe_rm_tree "$(dest_path "${dir}")/${entry}" "${dir}" || rrc=$?
			ui_ticker_stop
			if ((rrc != 0)); then
				bad=$((bad + 1))
				log_warn_row "incomplete deletion" "${entry} (code ${rrc})"
			fi
		done
		((bad == 0)) || return 1
		return 0
	fi
	[[ -d ${dir} ]] || return 0
	while IFS= read -r entry; do
		[[ -n ${entry} ]] || continue
		# un échec est rendu à l'appelant, il ne tue pas la boucle (piège ERR)
		rrc=0
		ui_ticker_start "deleting $(basename -- "${entry}")"
		_safe_rm_tree "${entry}" "${dir}" || rrc=$?
		ui_ticker_stop
		if ((rrc != 0)); then
			bad=$((bad + 1))
			log_warn_row "incomplete deletion" "${entry} (code ${rrc})"
		fi
	done < <(find "${dir}" -mindepth 1 -maxdepth 1)
	((bad == 0)) || return 1
	return 0
}

# Supprime des entrées NOMMÉES d'un répertoire du dépôt (rotation des
# journaux). Même chemin qu'une suppression complète — distante ou locale : un
# `find` local sur un chemin de SERVEUR ne trouvait rien et annonçait
# « deleted » sans avoir rien supprimé.
_delete_named() {
	local dir=$1
	shift
	local entry rrc
	local -i bad=0
	if dest_is_remote; then
		for entry in "$@"; do
			rrc=0
			ui_ticker_start "deleting ${entry}"
			_safe_rm_tree "$(dest_path "${dir}")/${entry}" "${dir}" || rrc=$?
			ui_ticker_stop
			if ((rrc != 0)); then
				bad=$((bad + 1))
				log_warn_row "incomplete deletion" "${entry} (code ${rrc})"
			fi
		done
		((bad == 0)) || return 1
		return 0
	fi
	for entry in "$@"; do
		rrc=0
		ui_ticker_start "deleting ${entry}"
		_safe_rm_tree "${dir}/${entry}" "${dir}" || rrc=$?
		ui_ticker_stop
		if ((rrc != 0)); then
			bad=$((bad + 1))
			log_warn_row "incomplete deletion" "${entry} (code ${rrc})"
		fi
	done
	((bad == 0)) || return 1
	return 0
}

# --- delete backups --older-than -------------------------------------------
# L'âge se lit dans l'IDENTIFIANT du snapshot (« 2026-11-18T18-07-54+0100 »),
# jamais dans la date des fichiers : l'identifiant dit quand le run a eu lieu,
# et il survit à une copie du dépôt. Les identifiants antérieurs portent « Z ».
_delete_snap_epoch() {
	local id=$1 day rest tz hms
	day=${id%%T*}
	rest=${id#*T}
	if [[ ${rest} == *Z ]]; then
		tz="+0000"
		rest=${rest%Z}
	elif ((${#rest} > 8)); then
		tz=${rest:8}
		rest=${rest:0:8}
	else
		tz="+0000"
	fi
	hms=${rest//-/:}
	date -d "${day} ${hms} ${tz}" +%s 2>/dev/null
}

# « 3d », « 12h », « 4w » ; un nombre seul vaut des jours. Le calcul vit dans
# l'appelant : un `die` lancé depuis une substitution de commande meurt dans le
# sous-shell, et l'ERR trap rend 1 au lieu du code d'usage.
delete_backups_older_than() {
	local DEST_REPO_NAME=${DEST_REPO##*/}
	local age=${OPT_OLDER_THAN} n unit
	[[ ${age} =~ ^([0-9]{1,6})([hdw]?)$ ]] ||
		die "${EX_USAGE}" "bad age: '${age}' (expected 3d, 12h or 4w)"
	n=${BASH_REMATCH[1]}
	unit=${BASH_REMATCH[2]:-d}
	local -i cutoff seconds
	case ${unit} in
	h) seconds=$((n * 3600)) ;;
	d) seconds=$((n * 86400)) ;;
	w) seconds=$((n * 604800)) ;;
	*) ;;
	esac
	cutoff=$(( $(date +%s) - seconds ))
	local -a fams=() ids=() dirs=()
	local fam id epoch
	for fam in "${SNAP_FAMILIES[@]}"; do
		SNAP_FAMILY=${fam}
		local -a all=() picked=() listing
		if ! listing=$(snap_list); then
			die "${EX_PREFLIGHT}" "cannot list the ${fam} tree: nothing was deleted (repository unreachable?)."
		fi
		if [[ -n ${listing} ]]; then
			mapfile -t all <<<"${listing}"
		fi
		for id in "${all[@]}"; do
			epoch=$(_delete_snap_epoch "${id}") || continue
			((epoch < cutoff)) || continue
			picked+=("${id}")
			fams+=("${fam}")
			ids+=("${id}")
		done
		# Ne JAMAIS vider un arbre par surprise : un âge qui emporte tout
		# ressemble à une faute de frappe (3d pour 3w), et « tout » a déjà son
		# mot, explicite et barré par le nom du dépôt.
		if ((${#picked[@]} > 0 && ${#picked[@]} == ${#all[@]})); then
			die "${EX_PREFLIGHT}" "refusing to empty the ${fam} tree: all ${#all[@]} snapshots are older than ${age}. Use 'delete backups all' for that, explicitly."
		fi
	done
	if ((${#ids[@]} == 0)); then
		log_info_row "nothing to delete" "no snapshot older than ${age}"
		return 0
	fi
	local -i i
	for ((i = 0; i < ${#ids[@]}; i++)); do
		SNAP_FAMILY=${fams[i]}
		dirs+=("$(snap_dir "${ids[i]}")")
	done
	# Une ligne d'en-tête COURTE, puis une ligne par snapshot sur la grille :
	# tout mettre dans l'en-tête la faisait dépasser la largeur du terminal, et
	# sa fin restait collée à côté du chrono du compteur, réécrite à chaque
	# seconde — le fragment « (system) » qui clignote.
	log_info_row "deleting older than ${age}" "$(plural "${#dirs[@]}" "snapshot")"
	for ((i = 0; i < ${#ids[@]}; i++)); do
		log_info_row "snapshot (${fams[i]})" "${ids[i]}"
	done
	ui_confirm "Delete these $(plural "${#dirs[@]}" "snapshot")?" no || die "${EX_CANCELLED}" "deletion cancelled."
	# Même barrière que « all » : une suppression en masse ne se franchit pas
	# avec --yes. Le mot est celui du dépôt, pas « yes ».
	ui_type_confirm "This erases every snapshot older than ${age}" "${DEST_REPO_NAME}" ||
		die "${EX_CANCELLED}" "deletion cancelled."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		for ((i = 0; i < ${#dirs[@]}; i++)); do
			ui_dry_row "would delete" "$(dest_rm_preview "${dirs[i]}")"
		done
		return 0
	fi
	local rrc=0
	for ((i = 0; i < ${#fams[@]}; i++)); do
		SNAP_FAMILY=${fams[i]}
		ui_ticker_start "deleting ${ids[i]} (${fams[i]})"
		_safe_rm_tree "${dirs[i]}" "${SNAP_ROOT}" || rrc=$?
		ui_ticker_stop
		((rrc == 0)) || die "${EX_BACKUP}" "deletion failed: ${dirs[i]} (code ${rrc})"
		_prune_repair_latest
		log_ok_row "snapshot deleted (${fams[i]} tree)" "${ids[i]}"
	done
	return 0
}

delete_backups() {
	if ((${OPT_OLDER_THAN_SET:-0} != 0)); then
		delete_backups_older_than
		return 0
	fi
	# Le mot à recopier pour emporter tout le dépôt : son nom, pas « yes ».
	local DEST_REPO_NAME=${DEST_REPO##*/}
	# « delete backups --snapshot REF » : un identifiant appartient à un RUN, et
	# le même run écrit l'arbre system et l'arbre data sous cet identifiant.
	# Sans --part, la suppression porte donc sur les DEUX arbres ; refuser en
	# réclamant --part obligeait à deux commandes pour défaire un seul run.
	# --part restreint à un arbre. Sans --snapshot, on supprime le dépôt entier.
	# Un snapshot nommé, ou TOUS avec le mot « all » : l'élagage complet ne se
	# déduit plus de l'absence de référence (voir le refus dans cmd_delete).
	if ((${OPT_SNAPSHOT_SET:-0} != 0)) && [[ ${OPT_SNAPSHOT:-} != all ]]; then
		local -a fams=() ids=() dirs=()
		local fam id saved_part saved_set dir
		# Attention : OPT_PART vaut « all » par défaut. Ce qui dit qu'un arbre a été
		# DEMANDÉ, c'est OPT_PART_SET — pas une valeur non vide.
		if ((${OPT_PART_SET:-0} != 0)) && [[ ${OPT_PART:-all} != all ]]; then
			snap_resolve_deletable "${OPT_SNAPSHOT}"
			fams=("${SNAP_FAMILY}")
			ids=("${SNAP_ID}")
		else
			for fam in "${SNAP_FAMILIES[@]}"; do
				SNAP_FAMILY=${fam}
				snap_ref_has "${OPT_SNAPSHOT}" || continue
				# La résolution ne lit --part que si l'option a été DONNÉE
				# (OPT_PART_SET) : on pose les deux le temps d'un arbre, sinon elle
				# refuserait une référence présente des deux côtés.
				saved_part=${OPT_PART:-}
				saved_set=${OPT_PART_SET:-0}
				OPT_PART=${fam}
				OPT_PART_SET=1
				snap_resolve_deletable "${OPT_SNAPSHOT}"
				OPT_PART=${saved_part}
				OPT_PART_SET=${saved_set}
				fams+=("${fam}")
				ids+=("${SNAP_ID}")
			done
			if ((${#fams[@]} == 0)); then
				die "${EX_PREFLIGHT}" "snapshot not found: ${OPT_SNAPSHOT:-latest} (neither system nor data tree)"
			fi
		fi
		local -i i
		local listing=""
		for ((i = 0; i < ${#fams[@]}; i++)); do
			SNAP_FAMILY=${fams[i]}
			log_info_row "deleting snapshot (${fams[i]} tree)" "${ids[i]}"
			dirs+=("$(snap_dir "${ids[i]}")")
			listing+="${listing:+, }$(dest_path "${dirs[i]}")"
		done
		ui_confirm "Delete $(plural "${#dirs[@]}" snapshot) (${listing})?" no || die "${EX_CANCELLED}" "deletion cancelled."
		if ((${OPT_DRY_RUN:-0} != 0)); then
			for dir in "${dirs[@]}"; do
				ui_dry_row "would delete" "$(dest_rm_preview "${dir}")"
			done
			return 0
		fi
		local rrc=0
		for ((i = 0; i < ${#fams[@]}; i++)); do
			SNAP_FAMILY=${fams[i]}
			# Une suppression prend des minutes sur un arbre de plusieurs
			# giga-octets (et, en ssh, passe par le serveur) : sans compteur, la
			# console restait muette entre l'annonce et le résultat.
			ui_ticker_start "deleting ${ids[i]} (${fams[i]})"
			_safe_rm_tree "${dirs[i]}" "${SNAP_ROOT}" || rrc=$?
			ui_ticker_stop
			((rrc == 0)) || die "${EX_BACKUP}" "deletion failed: ${dirs[i]} (code ${rrc})"
			# le lien latest de CET arbre peut désigner le snapshot supprimé
			_prune_repair_latest
			log_ok_row "snapshot deleted (${fams[i]} tree)" "${ids[i]}"
		done
		return 0
	fi
	log_info_row "deleting every snapshot" "$(dest_path "${DEST_REPO}")"
	ui_confirm "Delete every snapshot in ${DEST_REPO}?" no ||
		die "${EX_CANCELLED}" "deletion cancelled."
	# Seconde barrière : le mot du dépôt recopié. `--yes` ne la franchit pas —
	# c'est précisément ce qui la rend utile sur la seule commande qui emporte
	# tous les snapshots d'un coup. Déjà franchie par « delete all », qui la pose
	# avant d'enchaîner les trois suppressions.
	if ((${DELETE_EVERY_CONFIRMED:-0} == 0)); then
		ui_type_confirm "This erases every snapshot of ${DEST_REPO}" "${DEST_REPO_NAME}" ||
			die "${EX_CANCELLED}" "deletion cancelled."
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry_row "would delete" "$(dest_rm_preview "${DEST_REPO}")"
		return 0
	fi
	local rrc=0
	ui_ticker_start "deleting every snapshot in ${DEST_REPO_NAME}"
	_safe_rm_tree "${DEST_REPO}" "${DEST_RAW}" || rrc=$?
	ui_ticker_stop
	((rrc == 0)) || die "${EX_BACKUP}" "deletion failed: ${DEST_REPO} (code ${rrc})"
	log_ok_row "snapshots deleted" "$(dest_path "${DEST_REPO}")"
}

delete_part() {
	local part=$1
	# La partie porte le nom de son arbre : system vit dans snapshots/system,
	# data dans snapshots/data. Posé explicitement — sinon on supprimerait la
	# partie d'un autre arbre. meta n'est pas une partie : il accompagne la
	# famille et se supprime avec elle.
	case ${part} in
	data) SNAP_FAMILY=data ;;
	system) SNAP_FAMILY=system ;;
	*) die "${EX_USAGE}" "unknown part: ${part} (expected: system, data)" ;;
	esac
	local -a ids=() listing
	if ! listing=$(snap_list); then
		die "${EX_PREFLIGHT}" "cannot list the ${SNAP_FAMILY} tree: nothing was deleted (repository unreachable?)."
	fi
	if [[ -n ${listing} ]]; then
		mapfile -t ids <<<"${listing}"
	fi
	if ((${#ids[@]} == 0)); then
		log_info_row "nothing to delete" "no snapshot in the ${SNAP_FAMILY} tree"
		return 0
	fi
	log_info_row "deleting part (${SNAP_FAMILY} tree)" "${part} · from $(plural "${#ids[@]}" "snapshot" "snapshots")"
	ui_confirm "Delete part '${part}' from all ${SNAP_FAMILY} snapshots?" no || die "${EX_CANCELLED}" "deletion cancelled."
	local id
	for id in "${ids[@]}"; do
		local target
		target=$(snap_dir "${id}")/${part}
		# existence par le dépôt : en ssh, le chemin local n'existe pas.
		if repo_dir_exists "$(repo_rel "${target}")"; then
			if ((${OPT_DRY_RUN:-0} != 0)); then
				ui_dry_row "would delete" "$(dest_rm_preview "${target}")"
			else
				local rrc=0
				ui_ticker_start "deleting $(basename -- "${target}")"
				_safe_rm_tree "${target}" "${SNAP_ROOT}" || rrc=$?
				ui_ticker_stop
				((rrc == 0)) || die "${EX_BACKUP}" "deletion failed: ${target} (code ${rrc})"
			fi
		fi
	done
	# --dry-run n'a rien supprimé : l'annoncer comme fait était le même mensonge
	# que « logs deleted » sur un vidage partiel — la grille le rend visible.
	if ((${OPT_DRY_RUN:-0} != 0)); then
		log_ok_row "part (dry run)" "${part} (${SNAP_FAMILY} tree) · nothing deleted"
		return 0
	fi
	log_ok_row "part deleted" "${part} (${SNAP_FAMILY} tree)"
}

delete_restore() {
	local -a dirs=("${CFG[RESTORE_DIR_SYSTEM]}" "${CFG[RESTORE_DIR_DATA]}")
	local dir
	for dir in "${dirs[@]}"; do
		[[ -d ${dir} ]] || continue
		if _delete_critical_path "${dir}"; then
			die "${EX_PREFLIGHT}" "restore directory refused (system path): '${dir}'. Fix RESTORE_DIR_SYSTEM / RESTORE_DIR_DATA in the configuration."
		fi
	done
	# Une ligne par répertoire, dans la grille : une phrase puis deux `ui_say`
	# décalés cassaient la colonne des valeurs sur un bloc déjà aligné.
	local -i ndirs=0
	for dir in "${dirs[@]}"; do
		[[ -d ${dir} ]] || continue
		ndirs=$((ndirs + 1))
		log_info_row "emptying (restore)" "${dir}"
	done
	# Aucun répertoire : demander « vider ceux-ci ? » pour zéro répertoire ferait
	# confirmer du vent — le refus de principe est le même que pour `logs`.
	if ((ndirs == 0)); then
		log_info_row "nothing to delete" "no restore directory exists"
		return 0
	fi
	ui_confirm "Empty these directories?" no || die "${EX_CANCELLED}" "deletion cancelled."
	for dir in "${dirs[@]}"; do
		[[ -d ${dir} ]] || continue
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry_row "would empty" "${dir}"
			continue
		fi
		# Un vidage partiel n'est pas un vidage : avant, l'échec était un WARN
		# et la commande annonçait « restore directories emptied » en 0.
		if ! _delete_entries "${dir}"; then
			die "${EX_BACKUP}" "restore directory not emptied: ${dir} (see the warnings above)."
		fi
	done
	if ((${OPT_DRY_RUN:-0} != 0)); then
		log_ok_row "restore (dry run)" "$(plural "${ndirs}" "directory" "directories") · nothing emptied"
		return 0
	fi
	log_ok_row "restore directories emptied" "$(plural "${ndirs}" "directory" "directories")"
}

delete_logs() {
	local rel
	rel=$(repo_rel "${LOG_DIR}")
	if ! repo_dir_exists "${rel}"; then
		log_info_row "nothing to delete" "no log at the repository level"
		return 0
	fi
	# Ce dossier ne se remplit que par EXCEPTION : un run de sauvegarde échoué
	# (ses arbres sont supprimés, il faut garder une trace) et les restaurations.
	# Un dépôt qui n'a connu que des sauvegardes réussies le laisse VIDE — les
	# journaux vivent dans l'arbre de leur partie. Annoncer « deleting logs » puis
	# demander confirmation pour zéro fichier faisait confirmer du vent.
	local -i nlog=0
	local listing
	if ! listing=$(repo_list "${rel}"); then
		die "${EX_PREFLIGHT}" "cannot list ${LOG_DIR}: nothing was deleted (repository unreachable?)."
	fi
	nlog=$(printf '%s\n' "${listing}" | cut -f2 | grep -c . || true)
	if ((nlog == 0)); then
		log_info_row "nothing to delete" "no log at the repository level (journals live in each snapshot tree)"
		return 0
	fi
	# --keep N : rotation. Les journaux sont nommés d'après l'identifiant du
	# run, qui porte sa date — l'ordre décroissant du nom est donc l'ordre du
	# plus récent au plus ancien, sans lire les dates des fichiers.
	local -i keep=0
	if ((${OPT_KEEP_SET:-0} != 0)); then
		keep=${OPT_KEEP}
	fi
	if ((keep > 0)); then
		local -a names=() victims=()
		if [[ -n ${listing} ]]; then
			mapfile -t names < <(printf '%s\n' "${listing}" | cut -f2 | sed '/^$/d' | sort -r)
		fi
		if ((${#names[@]} <= keep)); then
			log_info_row "nothing to rotate" "$(plural "${#names[@]}" log logs) · --keep ${keep}"
			return 0
		fi
		victims=("${names[@]:keep}")
		log_info_row "rotating logs" "$(plural "${#names[@]}" log logs) · keeping the ${keep} most recent"
		ui_confirm "Delete the ${#victims[@]} oldest?" no || die "${EX_CANCELLED}" "deletion cancelled."
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry_row "would delete" "${#victims[@]} logs in ${LOG_DIR}, keep the ${keep} most recent"
			return 0
		fi
		if ! _delete_named "${LOG_DIR}" "${victims[@]}"; then
			die "${EX_BACKUP}" "logs could not all be rotated: some entries are still in ${LOG_DIR} (see the warnings above)."
		fi
		log_ok_row "logs rotated" "${#victims[@]} deleted, ${keep} kept"
		return 0
	fi
	log_info_row "deleting logs" "$(plural "${nlog}" log logs) · ${LOG_DIR}"
	ui_confirm "Delete all logs?" no || die "${EX_CANCELLED}" "deletion cancelled."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry_row "would empty" "${LOG_DIR}"
		return 0
	fi
	if ! _delete_entries "${LOG_DIR}"; then
		die "${EX_BACKUP}" "logs could not all be deleted: some entries are still in ${LOG_DIR} (see the warnings above)."
	fi
	log_ok_row "logs deleted" "$(plural "${nlog}" log logs) · ${LOG_DIR}"
}

# Supprime le dépôt désigné par CETTE configuration, et lui seul : l'arbre de
# cet hôte (`<destination>/<hôte>`) et les métadonnées du dépôt (identité,
# verrou, journaux). Le fichier de configuration RESTE — c'est `delete config`
# qui le retire, et `delete all` qui fait les deux.
delete_store() {
	local root=${DEST_RAW:-}
	local repo=${DEST_REPO:-}
	local meta=${DEST_META:-}
	[[ -n ${root} && -n ${repo} && -n ${meta} ]] ||
		die "${EX_FAIL}" "cannot locate the store for this configuration"
	if _delete_critical_path "${root}"; then
		die "${EX_USAGE}" "system directory, deletion refused: ${root}"
	fi
	if [[ ${repo} == "${root}" || ${meta} == "${root}" ]]; then
		die "${EX_USAGE}" "refusing to erase the destination root itself: ${root}"
	fi
	local word=${repo##*/}
	log_info_row "store" "${root}"
	ui_type_confirm "This erases the store (snapshots, logs, repository metadata); the configuration file is kept" \
		"${word:-all}" || die "${EX_CANCELLED}" "deletion cancelled."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry_row "would delete" "${repo} ${meta}"
		return 0
	fi
	local rc=0
	ui_ticker_start "deleting the store"
	# `[[ -d ${repo} ]]` ne voyait rien en ssh : ${repo} est un chemin du
	# SERVEUR, donc la commande annonçait « store deleted » sans avoir touché un
	# seul fichier (mesuré : .backupsystem/identity.json, logs et snapshots
	# toujours là). On interroge le dépôt, jamais le montage.
	if repo_dir_exists "$(repo_rel "${repo}")"; then
		_safe_rm_tree "${repo}" "${root}" || rc=$?
	fi
	((rc == 0)) || die "${EX_BACKUP}" "deletion failed: ${repo}"
	if repo_dir_exists "$(repo_rel "${meta}")"; then
		_safe_rm_tree "${meta}" "${root}" || rc=$?
	fi
	ui_ticker_stop
	((rc == 0)) || die "${EX_BACKUP}" "deletion failed: ${meta}"
	# La racine de destination RESTE : la configuration la désigne toujours, et la
	# retirer la rendait invalide (destination absente ⇒ migration en mountpoint,
	# puis refus). Vide, elle ne gêne personne ; `init` y reposera l'identité.
	log_ok_row "store deleted" "${root}"
	log_conclusion "delete store: ${root} erased (configuration file kept)"
}

delete_config() {
	local dir
	dir=$(dirname -- "$(config_file_path)")
	[[ -d ${dir} ]] || {
		log_info_row "nothing to delete" "no configuration directory"
		return 0
	}
	# On ne vide pas un répertoire : on retire les fichiers de l'outil. --config
	# est global et libre ; « delete config » sur /etc/foo.conf vidait /etc.
	if _delete_critical_path "${dir}"; then
		die "${EX_USAGE}" "system directory, deletion refused: ${dir}"
	fi
	# SEULEMENT le fichier de configuration de CE run. Le répertoire est partagé :
	# exclude-system.txt, exclude-data.txt et mail.conf servent à toutes les
	# configurations qui y vivent (local.conf, nfs.conf…). Les effacer au passage
	# cassait les autres — mesuré : `delete all -c /etc/backupsystemNG/nfs.conf`
	# a emporté les quatre fichiers du répertoire.
	local name cfg
	cfg=$(basename -- "$(config_file_path)")
	if [[ ! -f ${dir}/${cfg} ]]; then
		log_info_row "nothing to delete" "no ${BSNG_APP} configuration file in ${dir}"
		return 0
	fi
	log_info_row "deleting configuration" "${dir}/${cfg}"
	ui_confirm "Delete the ${BSNG_APP} configuration (${cfg})?" no || die "${EX_CANCELLED}" "deletion cancelled."
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry_row "would delete" "${dir}/${cfg}"
		return 0
	fi
	# La liste des fichiers PARTAGÉS n'est jamais touchée : elle n'appartient pas
	# à cette configuration-ci.
	local -a kept=()
	for name in exclude-system.txt exclude-data.txt mail.conf; do
		[[ -f ${dir}/${name} ]] && kept+=("${name}")
	done
	if ((${#kept[@]} > 0)); then
		log_info_row "kept (shared by every configuration)" "${kept[*]} · in ${dir}"
	fi
	rc=0
	_safe_rm_tree "${dir}/${cfg}" "${dir}" || rc=$?
	((rc == 0)) || die "${EX_BACKUP}" "deletion failed: ${dir}/${cfg}"
	# le répertoire n'est retiré que s'il est vide (il peut contenir autre chose)
	rmdir -- "${dir}" 2>/dev/null || true
	log_ok_row "configuration deleted" "${cfg}"
}

# Même cadre que backup, restore, list, verify, doctor et prune : un titre au
# début, un à la fin. Le titre passe avant la vérification de privilèges, pour
# qu'un refus dise AUSSI de quel run il s'agit.
_delete_end_title() {
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return 0
}

cmd_delete() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank
	require_admin_or_user
	local what=${ARGS[0]:-}
	if [[ -z ${what} ]]; then
		die "${EX_USAGE}" "missing target: backups, system, data, restore, logs, config, store, all"
	fi
	# `delete backups <référence>` vaut `--snapshot <référence>`.
	#
	# Un argument positionnel SILENCIEUSEMENT ignoré, sur une commande
	# destructive, ne laisse aucun recours : `delete backups latest --part data`
	# a supprimé le dépôt ENTIER, faute de --snapshot — le chemin « sans
	# référence » étant « tout le dépôt ». Un argument en trop est donc une
	# erreur d'usage, ici comme plus bas, et la référence est lue.
	local ref=${ARGS[1]:-}

	# En --user, la cible « system » désigne un arbre que le mode n'écrit jamais :
	# « no snapshot » y est vrai mais laisse croire qu'il y en a eu un. `all`
	# reste permis — il veut dire « tout ce dépôt-ci », et ce dépôt n'a que data.
	if user_mode_on && [[ ${what} == "system" ]]; then
		die "${EX_USAGE}" "--user has no system tree: nothing to delete (use 'data', 'backups', 'logs', 'store' or 'all')."
	fi

	# 'config' ne charge pas la configuration : elle peut être justement
	# cassée, et c'est le cas où l'on veut pouvoir la supprimer.
	case ${what} in
	backups | system | data | store | all)
		ctx_load
		dest_verify_identity
		# Ces cibles SUPPRIMENT. Sans le verrou, `delete backups` peut tomber au
		# milieu d'une sauvegarde et emporter le --link-dest du run en cours, et
		# `delete store` effacer le dépôt sous un rsync qui écrit. Mesuré : un
		# flock tenu sur DEST/.backupsystem/lock n'empêchait rien. Même verrou,
		# même code de sortie en cas de conflit que backup et prune.
		# `delete logs` et `delete restore` n'écrivent pas le dépôt : ils restent
		# sans verrou, pour pouvoir purger un journal pendant un run.
		if ((${OPT_DRY_RUN:-0} == 0)); then
			dest_lock
			trap 'dest_unlock' EXIT
		fi
		;;
	restore | logs) ctx_load ;;
	config) ;;
	*) die "${EX_USAGE}" "unknown target: ${what}" ;;
	esac

	((${#ARGS[@]} <= 2)) ||
		die "${EX_USAGE}" "unexpected argument: ${ARGS[2]}"
	if ((${OPT_OLDER_THAN_SET:-0} != 0)) && [[ ${what} != backups ]]; then
		die "${EX_USAGE}" "--older-than only applies to 'delete backups'."
	fi
	# --keep est une ROTATION : elle ne parle que des journaux du dépôt. Le
	# recevoir ailleurs en silence ferait croire à une rétention appliquée.
	if ((${OPT_KEEP_SET:-0} != 0)); then
		[[ ${what} == logs ]] ||
			die "${EX_USAGE}" "--keep only applies to 'delete logs' (it keeps the N most recent); to thin a tree, use 'prune --keep-<tree>-…'."
		[[ ${OPT_KEEP} =~ ^[0-9]+$ ]] ||
			die "${EX_USAGE}" "--keep wants a number of logs to keep (0 deletes them all), got: '${OPT_KEEP}'."
	fi
	# Une référence positionnelle n'a de sens que là où une cible UNIQUE existe :
	# 'backups REF' (les deux arbres), 'system REF' et 'data REF' (la partie de ce
	# snapshot). Ailleurs elle était ignorée en silence, sur une commande
	# destructive — même défaut que 'delete backups latest', qui a déjà coûté un
	# dépôt. Un identifiant donné doit être lu, ou refusé.
	if [[ -n ${ref} ]] && [[ ${what} != backups && ${what} != system && ${what} != data ]]; then
		die "${EX_USAGE}" "'delete ${what}' takes no reference: '${ref}' would be ignored. Name a snapshot with 'backups REF' (both trees), 'system REF' or 'data REF' (that part of it)."
	fi

	case ${what} in
	backups)
		if [[ -z ${ref} ]] && ((${OPT_SNAPSHOT_SET:-0} == 0)) && ((${OPT_OLDER_THAN_SET:-0} == 0)); then
			# Sans référence, la commande visait « tout le dépôt ». Deux noms
			# explicites valent mieux qu'un défaut qui emporte tout : le snapshot,
			# ou `delete all` pour le dépôt entier.
			die "${EX_USAGE}" "missing snapshot: 'delete backups REF' removes one snapshot (both trees); 'delete all' removes the whole repository, logs and configuration included."
		fi
		if ((${OPT_OLDER_THAN_SET:-0} != 0)); then
			[[ -z ${ref} ]] ||
				die "${EX_USAGE}" "'delete backups ${ref}' and --older-than exclude each other: name one snapshot, or an age."
			((${OPT_SNAPSHOT_SET:-0} == 0)) ||
				die "${EX_USAGE}" "--older-than and --snapshot exclude each other."
		fi
		if [[ -n ${ref} ]]; then
			((${OPT_SNAPSHOT_SET:-0} == 0)) ||
				die "${EX_USAGE}" "snapshot given twice: '${ref}' and --snapshot '${OPT_SNAPSHOT}'."
			OPT_SNAPSHOT=${ref}
			OPT_SNAPSHOT_SET=1
		fi
		delete_backups
		;;
	system | data)
		# Sans référence : la cible de MASSE — retirer cette partie de tous les
		# snapshots — d'où la question « from all data snapshots ? ».
		# Avec une référence : la partie de CE snapshot, c'est-à-dire exactement
		# 'delete backups REF --part TREE', sans avoir à s'en souvenir.
		if [[ -z ${ref} ]] && ((${OPT_SNAPSHOT_SET:-0} == 0)); then
			delete_part "${what}"
		else
			if [[ -n ${ref} ]]; then
				((${OPT_SNAPSHOT_SET:-0} == 0)) ||
					die "${EX_USAGE}" "snapshot given twice: '${ref}' and --snapshot '${OPT_SNAPSHOT}'."
				OPT_SNAPSHOT=${ref}
				OPT_SNAPSHOT_SET=1
			fi
			OPT_PART=${what}
			OPT_PART_SET=1
			delete_backups
		fi
		;;
	restore) delete_restore ;;
	logs) delete_logs ;;
	config) delete_config ;;
	store) delete_store ;;
	all)
		# Le mot du dépôt d'abord : une seule barrière, avant que quoi que ce
		# soit ne parte, plutôt qu'une confirmation par étape.
		local repo_word=${DEST_REPO:-}
		repo_word=${repo_word##*/}
		ui_type_confirm "This erases every snapshot, the logs and the configuration" \
			"${repo_word:-all}" || die "${EX_CANCELLED}" "deletion cancelled."
		OPT_SNAPSHOT=all
		OPT_SNAPSHOT_SET=1
		DELETE_EVERY_CONFIRMED=1
		delete_backups
		delete_logs
		# « all » doit être tout : l'identité et le verrou vivaient encore là
		# (mesuré : identity.json et lock après « delete all »), et un dépôt qui
		# garde son identité n'est pas un dépôt effacé. La racine reste, comme
		# pour `delete store` : la configuration peut encore la désigner.
		if ((${OPT_DRY_RUN:-0} == 0)) && repo_dir_exists "$(repo_rel "${DEST_META}")"; then
			local rrc=0
			_safe_rm_tree "${DEST_META}" "${DEST_RAW}" || rrc=$?
			((rrc == 0)) || die "${EX_BACKUP}" "deletion failed: ${DEST_META}"
		fi
		delete_config
		;;
		*) ;;
	esac
	_delete_end_title
	return "${EX_OK}"
}
