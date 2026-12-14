# shellcheck enable=all
# shellcheck shell=bash
#
# prune : applique la politique de rétention. Les snapshots à supprimer sont
# calculés d'abord, affichés, confirmés, puis supprimés un par un.
#
# La rétention est PAR ARBRE (SNAP_FAMILY) : une passe dans system, une passe
# dans data, chacune avec sa liste, ses victimes et son lien `latest`. Un
# snapshot du système ne peut donc pas être supprimé parce qu'un snapshot de
# données a pris sa place dans le plan.

_safe_rm_tree() {
	local path=$1 root=$2
	local rp rr
	rp=$(realpath -m -- "${path}") || die "${EX_FAIL}" "invalid path: ${path}"
	rr=$(realpath -m -- "${root}") || die "${EX_FAIL}" "invalid root: ${root}"
	if [[ -z ${rp} || ${rp} == "/" ]]; then
		die "${EX_FAIL}" "refusing to delete ${path}"
	fi
	if [[ ${rp} != "${rr}/"* ]]; then
		die "${EX_FAIL}" "refusing to delete ${rp}: outside ${rr}"
	fi
	if [[ -L ${rp} ]]; then
		rm -f -- "${rp}"
		return 0
	fi
	# Une suppression de snapshot peut durer : indicateur obligatoire. Mais
	# AUCUNE colonne de débit : `rm` n'écrit rien, et « 0 B written · 0 B/s »
	# à côté d'un chrono qui tourne se lit comme une progression à zéro. Le
	# chrono seul dit que ça avance.
	local rc=0
	UI_SPIN_BYTES=0
	ui_run_with_spinner "deleting $(basename -- "${rp}")" dest_rm_tree "${rp}" || rc=$?
	UI_SPIN_BYTES=1
	return "${rc}"
}

# Journaux du dépôt dont le snapshot n'existe plus : un fichier par run, jamais
# purgé jusqu'ici. Sans cela ils s'accumulent indéfiniment sur le disque de
# sauvegarde, à côté des snapshots.
#
# Un journal n'est orphelin que si AUCUN arbre ne porte son identifiant : la
# même exécution écrit un snapshot dans system et un dans data.
_prune_orphan_logs() {
	local f base id n=0 fam alive
	for f in "${LOG_DIR}"/*.log; do
		[[ -f ${f} ]] || continue
		base=$(basename -- "${f}")
		id=${base%.rsync.log}
		id=${id%.log}
		is_snap_id "${id}" || continue
		alive=0
		for fam in "${SNAP_FAMILIES[@]}"; do
			# existence par le dépôt, pas par un chemin local (transport ssh).
			if repo_dir_exists "snapshots/${fam}/${id}"; then
				alive=1
				break
			fi
		done
		((alive == 0)) || continue
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "deleting orphan log ${base}"
			continue
		fi
		if rm -f -- "${f}"; then
			n=$((n + 1))
		fi
	done
	if ((n > 0)); then
		log_info_row "orphan logs deleted" "${n} · ${LOG_DIR}"
	fi
	return 0
}

# Répare le lien `latest` de l'arbre courant (SNAP_FAMILY) s'il est cassé.
# Appelé par prune dans deux cas : après une suppression, et même quand il n'y a
# rien à élaguer — un lien mort ne se répare pas tout seul, et
# `restore --snapshot latest` échouerait jusqu'au prochain backup.
_prune_repair_latest() {
	# En transport ssh, le pointeur local n'existe pas (personne ne peut le lire
	# sans montage) et « latest » est dérivé de la liste : rien à réparer, et
	# surtout rien à aller lire sur le montage.
	dest_is_remote && return 0
	local tree latest_target=""
	tree=$(snap_tree_root)
	latest_target=$(readlink -f -- "${tree}/latest" 2>/dev/null) || latest_target=""
	[[ -n ${latest_target} && ! -d ${latest_target} ]] || return 0
	# snap_latest() rendrait ici l'id DISPARU (readlink -f résout le lien
	# mort) : on ne répare pas en repointant vers la même cible. STARTED_UTC
	# du manifeste fait foi, les ids « Z » et « +0100 » ne se comparant pas
	# lexicographiquement.
	local newest="" candidate start best_start=""
	while IFS= read -r candidate; do
		[[ -n ${candidate} ]] || continue
		start=$(snap_manifest_get "${candidate}" STARTED_UTC 2>/dev/null) || start=""
		[[ -n ${start} ]] || start=${candidate:0:19}
		if [[ -z ${best_start} || ${start} > ${best_start} ]]; then
			best_start=${start}
			newest=${candidate}
		fi
	done < <(snap_list)
	if [[ -n ${newest} ]]; then
		snap_set_latest "${newest}"
		log_info "latest link repointed to ${newest} (${SNAP_FAMILY} tree)"
	else
		rm -f -- "${tree}/latest"
	fi
	return 0
}

# Le plan d'une passe, en une ligne de JSON : la TUI (et un script) n'ont pas à
# lire une grille pour savoir s'il y a quelque chose à supprimer. Une ligne par
# arbre, comme `list --json` : rien à assembler, rien à parser deux fois.
_prune_json_plan() {
	local -a doomed=("$@")
	local -i snapshots=${#PRUNE_JSON_ALL[@]} kept=${#PRUNE_JSON_KEEP[@]}
	local first=1 id
	printf '{"family":"%s","policy":{"last":%d,"daily":%d,"weekly":%d,"monthly":%d},"snapshots":%d,"kept":%d,"to_delete":%d,"to_delete_ids":[' \
		"$(json_escape "${SNAP_FAMILY}")" \
		"${PRUNE_JSON_POLICY[0]}" "${PRUNE_JSON_POLICY[1]}" "${PRUNE_JSON_POLICY[2]}" "${PRUNE_JSON_POLICY[3]}" \
		"${snapshots}" "${kept}" "${#doomed[@]}"
	for id in "${doomed[@]}"; do
		((first == 1)) || printf ','
		first=0
		printf '"%s"' "$(json_escape "${id}")"
	done
	printf ']}\n'
}

# Piège EXIT du run : déverrouiller, puis annoncer. Le code de sortie est déjà
# décidé quand ceci s'exécute ; l'annonce ne le change pas et ne peut pas le
# changer (voir lib/notify.sh).
_prune_exit() {
	local rc=$?
	dest_unlock || true
	notify_run_end "${rc}" prune "${OPT_PARTS:-all}"
	return 0
}

# Une passe d'élagage, dans l'arbre déjà posé par l'appelant (SNAP_FAMILY).
# $1..$4 = keep_last keep_daily keep_weekly keep_monthly.
_prune_one_tree() {
	local -i keep_last=$1 keep_daily=$2 keep_weekly=$3 keep_monthly=$4
	# Durée de la passe dans CET arbre : le bilan porte ce qu'elle a coûté, comme
	# les autres verbes. Le chrono d'avancement, lui, ne dure que la phase.
	local -i tree_started=${SECONDS}

	# Une seule liste, et elle est ordonnée sur l'instant UTC : les deux calculs
	# partent du même état, donc aucun snapshot ne peut changer de camp entre eux.
	local listfile
	listfile=$(mktemp "${BSNG_RUN_DIR:-/tmp}/prune.XXXXXX") || \
		die "${EX_PREFLIGHT}" "cannot create a temporary file for the snapshot list"
	# Chrono : cette phase ne dit rien pendant qu'elle travaille — une liste à
	# demander au dépôt, puis un manifeste par snapshot — et l'élagage d'un gros
	# dépôt laisse donc la console muette après le titre de début.
	local -i bad=0
	ui_ticker_start "reading (${SNAP_FAMILY} tree)"
	if ! snap_order_newest_first >"${listfile}"; then
		rm -f -- "${listfile}"
		die "${EX_PREFLIGHT}" "cannot list the snapshots of the ${SNAP_FAMILY} tree: retention was NOT applied (repository unreachable?)."
	fi

	local -a keep=() doomed=() all=()
	mapfile -t keep < <(snap_keep_set "${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}" "${listfile}")
	mapfile -t doomed < <(snap_prune_plan "${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}" "${listfile}")
	mapfile -t all <"${listfile}"

	# Snapshots dont le manifeste est ILLISIBLE : ils sont gardés (voir
	# snap_health), et le dire — sinon la rétention paraît ne pas s'appliquer, et
	# la raison (droits, NFS, manifeste abîmé) reste invisible.
	local -a unknown=() _u
	for _u in "${all[@]}"; do
		[[ $(snap_health "${_u}") == unknown ]] && unknown+=("${_u}")
	done
	if ((${#unknown[@]} > 0)); then
		log_warn_row "unreadable manifest (${SNAP_FAMILY})" \
			"$(plural "${#unknown[@]}" snapshot snapshots) kept, never pruned: ${unknown[*]}"
	fi
	rm -f -- "${listfile}"
	ui_ticker_stop

	if ((${#all[@]} == 0)); then
		if ((${OPT_JSON:-0} != 0)); then
			PRUNE_JSON_ALL=("${all[@]}")
			PRUNE_JSON_KEEP=("${keep[@]}")
			PRUNE_JSON_POLICY=("${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}")
			_prune_json_plan
			log_conclusion "prune (${SNAP_FAMILY}): no snapshot in the tree, nothing done$(dest_conclusion_context)"
			return "${EX_OK}"
		fi
		log_ok_row "nothing to prune (${SNAP_FAMILY})" "no snapshot"
		log_conclusion "prune (${SNAP_FAMILY}): no snapshot in the tree, nothing done$(dest_conclusion_context)"
		return "${EX_OK}"
	fi
	if ((${#keep[@]} == 0)); then
		die "${EX_PREFLIGHT}" "prune refused in the ${SNAP_FAMILY} tree: no healthy snapshot would be kept."
	fi

	local -i kept_warnings=0 kept_ok=0
	local id st
	for id in "${keep[@]}"; do
		st=$(snap_manifest_get "${id}" STATUS) || st=""
		if [[ ${st} == "success_warnings" ]]; then
			kept_warnings=$((kept_warnings + 1))
		elif [[ ${st} == "success" ]]; then
			kept_ok=$((kept_ok + 1))
		fi
	done
	if ((kept_ok + kept_warnings == 0)); then
		die "${EX_PREFLIGHT}" "prune refused in the ${SNAP_FAMILY} tree: no healthy snapshot would be kept."
	fi

	if ((${OPT_JSON:-0} != 0)); then
		PRUNE_JSON_ALL=("${all[@]}")
		PRUNE_JSON_KEEP=("${keep[@]}")
		PRUNE_JSON_POLICY=("${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}")
		_prune_json_plan "${doomed[@]}"
		log_conclusion "prune (${SNAP_FAMILY}): dry run, $(plural "${#doomed[@]}" snapshot) to delete$(dest_conclusion_context)"
		return "${EX_OK}"
	fi

	if ((${#doomed[@]} == 0)); then
		# un « a && b » qui échoue en (a) rendrait 1 et déclencherait le piège ERR
		if ((${OPT_DRY_RUN:-0} == 0)); then
			_prune_repair_latest
		fi
		# La politique est déjà dans le bloc, en deux colonnes : la répéter ici
		# en « 3/7/4/6 » donnait deux écritures du même fait dans la même sortie.
		log_ok_row "nothing to prune (${SNAP_FAMILY})" "retention satisfied"
		log_conclusion "prune (${SNAP_FAMILY}): 0 snapshot deleted, retention satisfied (policy ${keep_last}/${keep_daily}/${keep_weekly}/${keep_monthly})$(dest_conclusion_context)"
		return "${EX_OK}"
	fi

	# Deux colonnes, comme le reste du bloc : la politique est une valeur, pas
	# une phrase à plat entre deux lignes alignées.
	log_info_row "policy (${SNAP_FAMILY})" \
		"last ${keep_last}, daily ${keep_daily}, weekly ${keep_weekly}, monthly ${keep_monthly}"
	if ((kept_ok == 0 && kept_warnings > 0)); then
		log_warn_row "retention" "the retention plan only keeps success_warnings snapshots."
	fi
	# Un seul libellé, puis la liste dans la colonne des valeurs : répéter
	# « to delete » sur chaque ligne noyait les identifiants sous un texte
	# identique, et le bloc se lisait mal au milieu de lignes alignées.
	log_info_row "to delete" "$(plural "${#doomed[@]}" snapshot)"
	for id in "${doomed[@]}"; do
		is_snap_id "${id}" || die "${EX_FAIL}" "invalid snapshot id: ${id}"
		ui_row "" "      " "" "${id}"
	done

	# L'arbre, pas son chemin : la destination est en tête de bloc, et le chemin
	# complet dans la question remplissait la colonne des valeurs sans rien
	# apprendre. La question reste explicite sur ce qui part, et sur combien.
	if ! ui_confirm "Delete $(plural "${#doomed[@]}" snapshot) (${SNAP_FAMILY} tree)?" no; then
		die "${EX_CANCELLED}" "prune cancelled."
	fi

	# Deux chiffres, parce qu'ils ne disent pas la même chose : la SOMME des
	# tailles enregistrées (ce que les snapshots occupaient en apparence) et
	# l'écart d'espace libre du disque, seul chiffre vrai quand des blocs sont
	# partagés par liens durs (`--link-dest`) avec les snapshots conservés.
	local -i freed=0 size=0 free_before=-1
	free_before=$(dest_free_bytes "${DEST_RAW}" 2>/dev/null) || free_before=-1
	for id in "${doomed[@]}"; do
		# La taille vient du MANIFESTE : elle y a été écrite au moment de la
		# sauvegarde. La mesurer ici coûtait un parcours complet de l'arbre en
		# ssh AVANT CHAQUE suppression — le silence de plusieurs secondes (voire
		# minutes) entre deux lignes « deleting snapshot ».
		size=$(snap_manifest_get "${id}" SIZE_BYTES 2>/dev/null) || size=""
		if [[ ! ${size} =~ ^[0-9]+$ ]]; then
			# Repli pour un snapshot d'avant cette clé : on mesure, et on le dit
			# — cette mesure-là est lente, elle ne doit pas être muette.
			ui_ticker_start "measuring ${id}"
			size=$(snap_size_bytes "${id}") || size=0
			ui_ticker_stop
		fi
		freed=$((freed + size))
		# Deux colonnes : l'arbre est le libellé, l'identifiant la valeur. En
		# phrase, vingt identifiants alignés à gauche se lisaient comme un
		# paragraphe.
		log_info_row "deleting snapshot (${SNAP_FAMILY} tree)" "${id}"
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "delete ${id}"
			continue
		fi
		# une suppression qui échoue ne doit pas tuer l'élagage en cours :
		# le code d'erreur est rendu par la commande, pas par le piège ERR
		local rrc=0
		# La suppression d'un snapshot prend des minutes sur le disque du NAS et
		# n'écrit rien : le chrono dit qu'elle avance.
		ui_ticker_start "deleting ${id}"
		_safe_rm_tree "$(snap_dir "${id}")" "${SNAP_ROOT}" || rrc=$?
		ui_ticker_stop
		if ((rrc != 0)); then
			# Un snapshot qu'on n'a pas pu supprimer n'est pas un snapshot
			# supprimé : il sort du compte et de l'espace « libéré », et le run
			# finira en erreur (sinon le minuteur croit la rétention appliquée,
			# le disque se remplit, et personne ne le sait).
			bad=$((bad + 1))
			freed=$((freed - size))
			log_warn_row "deletion" "incomplete deletion: ${id} (code ${rrc})"
		fi
	done

	# hors simulation : une réparation est une écriture
	if ((${OPT_DRY_RUN:-0} == 0)); then
		_prune_repair_latest
	fi

	if ((${OPT_DRY_RUN:-0} != 0)); then
		log_ok "dry run (${SNAP_FAMILY} tree): $(plural "${#doomed[@]}" snapshot) would be deleted ($(fmt_bytes "${freed}") recorded, less if blocks are shared)"
		log_conclusion "prune (${SNAP_FAMILY}): dry run, $(plural "${#doomed[@]}" snapshot) would be deleted · $(fmt_bytes "${freed}") recorded$(dest_conclusion_context)"
		return "${EX_OK}"
	fi
	local -i free_after=-1 reclaimed=-1
	free_after=$(dest_free_bytes "${DEST_RAW}" 2>/dev/null) || free_after=-1
	if ((free_before >= 0 && free_after >= 0)); then
		reclaimed=$((free_after - free_before))
		((reclaimed < 0)) && reclaimed=0
	fi
	if ((reclaimed >= 0)); then
		# L'écart peut être plus petit que la somme : les blocs partagés avec un
		# snapshot conservé ne disparaissent pas avec celui qu'on supprime.
		log_ok_row "prune finished (${SNAP_FAMILY} tree)" \
			"$(plural "$(( ${#doomed[@]} - bad ))" snapshot) · $(fmt_bytes "${freed}") recorded · $(fmt_bytes "${reclaimed}") freed on disk · $(fmt_duration "$((SECONDS - tree_started))")"
		log_conclusion "prune (${SNAP_FAMILY}): $(plural "$(( ${#doomed[@]} - bad ))" snapshot) deleted · $(fmt_bytes "${freed}") recorded · $(fmt_bytes "${reclaimed}") freed on disk · $(fmt_duration "$((SECONDS - tree_started))")$(dest_conclusion_context)"
	else
		log_ok_row "prune finished (${SNAP_FAMILY} tree)" \
			"$(plural "$(( ${#doomed[@]} - bad ))" snapshot) · $(fmt_bytes "${freed}") recorded · $(fmt_duration "$((SECONDS - tree_started))")"
		log_conclusion "prune (${SNAP_FAMILY}): $(plural "$(( ${#doomed[@]} - bad ))" snapshot) deleted · $(fmt_bytes "${freed}") recorded · $(fmt_duration "$((SECONDS - tree_started))")$(dest_conclusion_context)"
	fi
	# Une suppression ratée est un échec de la commande, pas un détail : c'est
	# le seul signal qu'un minuteur peut voir.
	if ((bad > 0)); then
		log_error "${SNAP_FAMILY} tree: $(plural "${bad}" snapshot) could not be deleted (kept on disk, retention NOT satisfied)"
		# Le piège ERR transformerait ce code DOCUMENTÉ en « unexpected failure
		# (code 1) » : mesuré, `return 5` était rapporté comme 1 et le vrai code
		# perdu. On le désarme avant de rendre la main.
		core_untrap_err
		return "${EX_BACKUP}"
	fi
	return "${EX_OK}"
}

# Politique de rétention d'une famille : l'option de la ligne de commande si
# elle a été donnée, sinon la clé de configuration de CETTE famille. Un
# compteur n'est jamais partagé entre les deux arbres.
# $1 = famille (system|data), $2 = classe (last|daily|weekly|monthly).
_prune_policy_raw() {
	local fam=$1 class=$2
	local famu classu opt key raw
	famu=${fam^^}
	classu=${class^^}
	opt="OPT_KEEP_${famu}_${classu}"
	key="KEEP_${famu}_${classu}"
	raw=${!opt:-}
	if [[ -z ${raw} ]]; then
		raw=${CFG[${key}]:-}
	fi
	printf '%s\n' "${raw}"
}

# Même cadre que backup, restore, list, verify et doctor : un titre au début,
# un à la fin. Un élagage dit quand il a commencé et quand il s'arrête, y compris
# quand aucune rétention ne retire rien.
_prune_end_title() {
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return 0
}

cmd_prune() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank

	ctx_load
	dest_verify_identity
	# prune SUPPRIME des snapshots : sans le verrou, il décide sur une liste
	# pendant qu'une sauvegarde écrit, et peut effacer le snapshot qui vient de
	# se terminer. Même verrou que backup, même code de sortie en cas de conflit.
	require_admin_or_user
	# Hors simulation seulement : prendre le verrou RÉÉCRIT son fichier (mesuré :
	# le pid changeait après un dry-run) et un dry-run était refusé en 8 parce
	# qu'un run tenait le verrou — un plan n'a rien à verrouiller.
	if ((${OPT_DRY_RUN:-0} == 0)); then
		dest_lock
		trap '_prune_exit' EXIT
	fi

	# --json décrit un PLAN : sans --dry-run il faudrait rendre compte de chaque
	# suppression, et un seul chiffre ne le ferait pas honnêtement.
	if ((${OPT_JSON:-0} != 0)) && ((${OPT_DRY_RUN:-0} == 0)); then
		die "${EX_USAGE}" "prune --json describes a plan: add --dry-run (or drop --json to delete)."
	fi

	# --only limite l'élagage à une famille : un arbre élagué, l'autre intact.
	# Sans --only les deux passes ont lieu, chacune avec SA politique.
	local -a families=()
	if user_mode_on && [[ -z ${OPT_PARTS:-} ]]; then
		# Un dépôt de compte ne contient que data : annoncer « nothing to prune
		# (system) » y décrit un arbre qui n'existe pas et n'existera jamais.
		families=(data)
	elif user_mode_on && [[ " ${OPT_PARTS} " == *" system "* ]]; then
		die "${EX_USAGE}" "--user prunes the data family only (got --only ${OPT_PARTS})."
	elif [[ -n ${OPT_PARTS:-} ]]; then
		read -r -a families <<<"${OPT_PARTS}"
	else
		# Sans --only, seules les familles ACTIVES sont élaguées. Une famille
		# éteinte (BACKUP_SYSTEM=false / BACKUP_DATA=false) n'est plus
		# sauvegardée : décider de supprimer son historique parce qu'un drapeau
		# est passé à false serait une suppression que personne n'a demandée, et
		# le bloc « nothing to prune in the system tree (no snapshot) » annonçait
		# un arbre que cette configuration ne touche plus. `--only system` reste
		# la façon explicite de faire le ménage dans une famille éteinte.
		local fam_on
		for fam_on in "${SNAP_FAMILIES[@]}"; do
			case ${fam_on} in
			system) is_true "${CFG[BACKUP_SYSTEM]:-true}" || continue ;;
			data) is_true "${CFG[BACKUP_DATA]:-true}" || continue ;;
			*) ;;
			esac
			families+=("${fam_on}")
		done
		if ((${#families[@]} == 0)); then
			die "${EX_USAGE}" "no family selected: without --only, BACKUP_SYSTEM and BACKUP_DATA are both false."
		fi
	fi

	# Toutes les politiques sont validées AVANT la première suppression : un
	# compteur invalide dans la seconde famille ne doit pas laisser la première
	# à moitié élaguée.
	local -a p_last=() p_daily=() p_weekly=() p_monthly=()
	local fam raw
	local -i i=0
	for fam in "${families[@]}"; do
		local -a vals=()
		local class
		for class in last daily weekly monthly; do
			raw=$(_prune_policy_raw "${fam}" "${class}")
			if [[ ! ${raw} =~ ^[0-9]+$ ]]; then
				die "${EX_USAGE}" "invalid retention value for the ${fam} family: '${raw}' (positive integer expected)."
			fi
			vals+=("${raw}")
		done
		if ((vals[0] + vals[1] + vals[2] + vals[3] == 0)); then
			die "${EX_USAGE}" "empty retention policy for the ${fam} tree: at least one KEEP_${fam^^}_* (or --keep-${fam}-*) must be greater than zero."
		fi
		p_last+=("${vals[0]}")
		p_daily+=("${vals[1]}")
		p_weekly+=("${vals[2]}")
		p_monthly+=("${vals[3]}")
	done

	# Une passe par arbre sélectionné. Un refus dans l'une arrête tout :
	# continuer à supprimer ailleurs après un « aucun snapshot sain à garder »
	# serait pire que s'arrêter.
	local -i rc=0
	for ((i = 0; i < ${#families[@]}; i++)); do
		# Une ligne vide entre les arbres : chaque bloc (politique, liste,
		# suppressions, bilan) se lit séparément, comme dans `verify`.
		((i > 0)) && ui_blank
		# Pose explicite : cette passe travaille dans CET arbre (liste,
		# manifestes, latest, suppression).
		SNAP_FAMILY=${families[i]}
		_prune_one_tree "${p_last[i]}" "${p_daily[i]}" "${p_weekly[i]}" "${p_monthly[i]}" || rc=$?
		((rc == 0)) || break
	done

	# Les journaux sont communs aux deux arbres : une seule passe, à la fin.
	# Elle interroge les deux arbres pour ne jamais supprimer le journal d'un
	# snapshot encore vivant dans l'autre — ce n'est pas la rétention, qui, elle,
	# ne regarde que l'arbre de la passe en cours.
	if ((rc == 0)); then
		_prune_orphan_logs
	fi
	_prune_end_title
	return "${rc}"
}
