# shellcheck enable=all
# shellcheck shell=bash
#
# prune : applique la politique de rétention. Les snapshots à supprimer sont
# calculés d'abord, affichés, confirmés, puis supprimés un par un.

_safe_rm_tree() {
	local path=$1 root=$2
	local rp rr
	rp=$(realpath -m -- "${path}") || die "${EX_FAIL}" "chemin invalide : ${path}"
	rr=$(realpath -m -- "${root}") || die "${EX_FAIL}" "racine invalide : ${root}"
	if [[ -z ${rp} || ${rp} == "/" ]]; then
		die "${EX_FAIL}" "refus de supprimer ${path}"
	fi
	if [[ ${rp} != "${rr}/"* ]]; then
		die "${EX_FAIL}" "refus de supprimer ${rp} : hors de ${rr}"
	fi
	if [[ -L ${rp} ]]; then
		rm -f -- "${rp}"
		return 0
	fi
	# Une suppression de snapshot peut durer : indicateur obligatoire.
	local rc=0
	ui_run_with_spinner "suppression de $(basename -- "${rp}")" dest_rm_tree "${rp}" || rc=$?
	return "${rc}"
}

# Journaux du dépôt dont le snapshot n'existe plus : un fichier par run, jamais
# purgé jusqu'ici. Sans cela ils s'accumulent indéfiniment sur le disque de
# sauvegarde, à côté des snapshots.
_prune_orphan_logs() {
	local f base id n=0
	for f in "${LOG_DIR}"/*.log; do
		[[ -f ${f} ]] || continue
		base=$(basename -- "${f}")
		id=${base%.rsync.log}
		id=${id%.log}
		is_snap_id "${id}" || continue
		[[ -d $(snap_dir "${id}") ]] && continue
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "suppression du journal orphelin ${base}"
			continue
		fi
		if rm -f -- "${f}"; then
			n=$((n + 1))
		fi
	done
	if ((n > 0)); then
		log_info "$(plural "${n}" "journal orphelin supprimé" "journaux orphelins supprimés") dans ${LOG_DIR}"
	fi
	return 0
}

# Répare un lien `latest` cassé. Appelé par prune dans deux cas : après une
# suppression, et même quand il n'y a rien à élaguer — un lien mort ne se
# répare pas tout seul, et `restore --snapshot latest` échouerait jusqu'au
# prochain backup.
_prune_repair_latest() {
	# En transport ssh, le pointeur local n'existe pas (personne ne peut le lire
	# sans montage) et « latest » est dérivé de la liste : rien à réparer, et
	# surtout rien à aller lire sur le montage.
	dest_is_remote && return 0
	local latest_target=""
	latest_target=$(readlink -f -- "${DEST_REPO}/latest" 2>/dev/null) || latest_target=""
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
		log_info "lien latest repointé vers ${newest}"
	else
		rm -f -- "${DEST_REPO}/latest"
	fi
	return 0
}

cmd_prune() {
	ctx_load
	dest_verify_identity

	local last_raw=${OPT_KEEP_LAST:-${CFG[KEEP_LAST]}}
	local daily_raw=${OPT_KEEP_DAILY:-${CFG[KEEP_DAILY]}}
	local weekly_raw=${OPT_KEEP_WEEKLY:-${CFG[KEEP_WEEKLY]}}
	local monthly_raw=${OPT_KEEP_MONTHLY:-${CFG[KEEP_MONTHLY]}}
	local raw
	for raw in "${last_raw}" "${daily_raw}" "${weekly_raw}" "${monthly_raw}"; do
		if [[ ! ${raw} =~ ^[0-9]+$ ]]; then
			die "${EX_USAGE}" "valeur de rétention invalide : '${raw}' (entier positif attendu)."
		fi
	done
	local -i keep_last=${last_raw}
	local -i keep_daily=${daily_raw}
	local -i keep_weekly=${weekly_raw}
	local -i keep_monthly=${monthly_raw}
	if ((keep_last + keep_daily + keep_weekly + keep_monthly == 0)); then
		die "${EX_USAGE}" "politique de rétention vide : au moins un --keep-* doit être supérieur à zéro."
	fi

	local -a keep=() doomed=() all=()
	mapfile -t keep < <(snap_keep_set "${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}")
	mapfile -t doomed < <(snap_prune_plan "${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}")
	mapfile -t all < <(snap_list)

	if ((${#all[@]} == 0)); then
		ui_ok "rien à élaguer (aucun snapshot)"
		return "${EX_OK}"
	fi
	if ((${#keep[@]} == 0)); then
		die "${EX_PREFLIGHT}" "élagage refusé : aucun snapshot sain ne serait conservé."
	fi

	local -i kept_warnings=0 kept_ok=0
	local id
	for id in "${keep[@]}"; do
		local st
		st=$(snap_manifest_get "${id}" STATUS) || st=""
		if [[ ${st} == "success_warnings" ]]; then
			kept_warnings=$((kept_warnings + 1))
		elif [[ ${st} == "success" ]]; then
			kept_ok=$((kept_ok + 1))
		fi
	done
	if ((kept_ok + kept_warnings == 0)); then
		die "${EX_PREFLIGHT}" "élagage refusé : aucun snapshot sain ne serait conservé."
	fi

	if ((${#doomed[@]} == 0)); then
		# avant de dire « rien à élaguer », les journaux peuvent déjà être
		# orphelins (runs échoués, snapshots supprimés à la main) et `latest`
		# peut désigner un dossier qui n'existe plus
		_prune_orphan_logs
		# un « a && b » qui échoue en (a) rendrait 1 et déclencherait le piège ERR
		if ((${OPT_DRY_RUN:-0} == 0)); then
			_prune_repair_latest
		fi
		ui_ok "rien à élaguer (politique ${keep_last}/${keep_daily}/${keep_weekly}/${keep_monthly})"
		return "${EX_OK}"
	fi

	ui_info "politique : ${keep_last} derniers, ${keep_daily} jours, ${keep_weekly} semaines, ${keep_monthly} mois"
	if ((kept_ok == 0 && kept_warnings > 0)); then
		log_warn "le plan de rétention ne conserve que des snapshots success_warnings."
	fi
	local id
	for id in "${doomed[@]}"; do
		is_snap_id "${id}" || die "${EX_FAIL}" "identifiant de snapshot invalide : ${id}"
		ui_say "  à supprimer : ${id}"
	done

	if ! ui_confirm "Supprimer $(plural "${#doomed[@]}" snapshot) de ${SNAP_ROOT} ?"; then
		die "${EX_CANCELLED}" "élagage annulé."
	fi

	local -i freed=0 size=0
	for id in "${doomed[@]}"; do
		size=$(snap_size_bytes "${id}") || size=0
		freed=$((freed + size))
		log_info "suppression du snapshot ${id}"
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "suppression ${id}"
			continue
		fi
		# une suppression qui échoue ne doit pas tuer l'élagage en cours :
		# le code d'erreur est rendu par la commande, pas par le piège ERR
		local rrc=0
		_safe_rm_tree "$(snap_dir "${id}")" "${SNAP_ROOT}" || rrc=$?
		((rrc == 0)) || log_warn "suppression incomplète : ${id} (code ${rrc})"
	done

	# hors simulation : une réparation est une écriture
	if ((${OPT_DRY_RUN:-0} == 0)); then
		_prune_repair_latest
	fi

	if ((${OPT_DRY_RUN:-0} != 0)); then
		_prune_orphan_logs
		log_ok "simulation : $(plural "${#doomed[@]}" snapshot) seraient supprimés ($(fmt_bytes "${freed}"))"
		return "${EX_OK}"
	fi
	_prune_orphan_logs
	log_ok "élagage terminé : $(plural "${#doomed[@]}" snapshot), $(fmt_bytes "${freed}") récupérés"
	return "${EX_OK}"
}