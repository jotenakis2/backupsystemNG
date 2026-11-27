# shellcheck enable=all
# shellcheck shell=bash
#
# archive : tar.zst d'un snapshot + empreinte SHA-256.
# push    : envoi de l'archive vers un remote rclone.

archive_output_dir() {
	local out=${OPT_OUTPUT:-${CFG[ARCHIVE_DIR]:-}}
	if [[ -z ${out} ]]; then
		out=${DEST_RAW}
	fi
	printf '%s\n' "${out%/}"
}

# Répertoire de transit du snapshot rapatrié (transport ssh).
#
# Il vit dans le dossier de SORTIE, jamais dans /tmp : /tmp est un tmpfs sur la
# plupart des machines, donc de la mémoire — un snapshot système de 15 Gio y
# saturait la RAM et le run mourait sur « No space left on device » au milieu du
# transfert. Le dossier de sortie doit de toute façon recevoir l'archive, et son
# espace libre est vérifié avant le premier octet copié.
_ARCHIVE_STAGE=""
_archive_stage_cleanup() {
	[[ -n ${_ARCHIVE_STAGE} ]] || return 0
	if ! rm -rf -- "${_ARCHIVE_STAGE}" 2>/dev/null; then
		log_warn_row "staging directory kept" "${_ARCHIVE_STAGE}"
	fi
	_ARCHIVE_STAGE=""
	return 0
}

# _archive_one OUT -- archive l'arbre SNAP_FAMILY du snapshot SNAP_ID.
# L'appelant a résolu l'identifiant ; cette fonction ne fait que le travail.
_archive_one() {
	local out=$1
	local id=${SNAP_ID}

	# Le nom porte l'ARBRE : un même identifiant peut exister dans system et dans
	# data, et deux archives ne doivent pas s'écraser l'une l'autre.
	local file=${out}/${HOST_SAFE}-${SNAP_FAMILY}-${id}.tar.zst
	if [[ -e ${file} ]] && ((${OPT_FORCE:-0} == 0)); then
		die "${EX_PREFLIGHT}" "archive already present: ${file} (use --force)."
	fi

	# Deux colonnes : le chemin est une valeur, pas la fin d'une phrase.
	log_info_row "creating archive (${SNAP_FAMILY})" "${file}"
	local rc=0
	# --acls/--xattrs : sans eux, capacités de fichier (security.capability) et
	# attributs utilisateur disparaissent de l'archive — donc des copies cloud.
	# tar + zstd sur un snapshot complet : long, donc indiqué.
	# En ssh le snapshot est rapatrié d'abord : tar a besoin de l'arbre, et le
	# transport est le seul chemin d'accès. Une simulation ne transfère rien.
	local tar_root stage=""
	tar_root=$(snap_tree_root)
	if dest_is_remote && ((${OPT_DRY_RUN:-0} == 0)); then
		local need avail guard
		need=$(snap_manifest_get "${id}" SIZE_BYTES 2>/dev/null) || need=""
		avail=$(df -B1 --output=avail -- "${out}" 2>/dev/null | awk 'END { print $1 }') || avail=""
		# Refus net plutôt qu'un rsync à moitié écrit : le message donne les
		# deux nombres, et le dossier de sortie est le seul qui doive les porter.
		# Marge de 10 % : le manifeste compte la somme des tailles de fichiers,
		# alors que la copie occupe des BLOCS — un arbre système compte des
		# centaines de milliers de petits fichiers qui arrondissent chacun au
		# bloc de 4 Kio.
		guard=0
		if [[ ${need} =~ ^[0-9]+$ ]] && ((need > 0)) &&
			[[ ${avail} =~ ^[0-9]+$ ]]; then
			guard=$((need + need / 10))
			if ((avail < guard)); then
				die "${EX_PREFLIGHT}" "not enough space in ${out} to stage the ${SNAP_FAMILY} snapshot: $(fmt_bytes "${guard}") needed, $(fmt_bytes "${avail}") free."
			elif ((avail < need * 2)); then
				# L'archive s'écrit À CÔTÉ du transit : tant que tar tourne, les
				# deux occupent le même système de fichiers. Le transit disparaît
				# ensuite, donc on prévient sans refuser.
				log_warn_row "tight space for the archive" \
					"$(fmt_bytes "$((need * 2))") needed at peak, $(fmt_bytes "${avail}") free"
			fi
		fi
		# Nom déterministe : un dossier abandonné par un run tué porte le même
		# nom, et on l'efface au lieu d'en empiler un second (un restant d'un
		# autre run ne doit pas se retrouver dans l'archive).
		stage=${out}/.backupsystem-stage-${SNAP_FAMILY}-${id}
		_ARCHIVE_STAGE=${stage}
		rm -rf -- "${stage}" 2>/dev/null || true
		local fetch_rc=0 fetch_start=${SECONDS}
		ui_run_with_spinner "fetching snapshot (${SNAP_FAMILY})" \
			repo_fetch_tree "$(snap_rel "${id}")" "${stage}/${id}" || fetch_rc=$?
		if ((fetch_rc != 0)); then
			die "${EX_BACKUP}" "cannot fetch snapshot ${id}"
		fi
		tar_root=${stage}
		local fetched
		fetched=$(fmt_duration "$((SECONDS - fetch_start))")
		if [[ ${need} =~ ^[0-9]+$ ]] && ((need > 0)); then
			fetched="$(fmt_bytes "${need}") · ${fetched}"
		fi
		log_ok_row "snapshot fetched (${SNAP_FAMILY})" "${fetched}"
	fi
	# Le journal est passé à `run_cmd` : ses avertissements (« socket ignorée »
	# pour chaque socket d'un /etc ou d'un ~/.config) partent dans le journal et
	# non à l'écran, où ils ressemblaient à des erreurs alors que l'archive est
	# complète. Sans journal, la sortie reste visible.
	# Le chrono du bilan : ui_run_with_spinner rend à SECONDS la durée qu'il a
	# mesurée, donc l'écart reste juste.
	local tar_start=${SECONDS}
	ui_run_with_spinner "archiving snapshot (${SNAP_FAMILY})" \
		run_cmd "${BSNG_LOG_FILE:-}" "tar ${id}" tar -C "${tar_root}" --acls --xattrs --xattrs-include='*' -I 'zstd -T0 -10' -cf "${file}" "${id}" || rc=$?
	_archive_stage_cleanup
	if ((rc != 0)); then
		die "${EX_CLOUD}" "archive creation failed."
	fi

	if ((${OPT_DRY_RUN:-0} == 0)); then
		local size
		size=$(stat -c '%s' -- "${file}")
		# Empreinte : muette elle aussi, et longue sur une archive de plusieurs
		# gigaoctets (sha256sum est mono-thread). Compteur d'attente SEUL, sans
		# colonne d'octets : cette étape ne transfère rien, et « 0 B written »
		# pendant plusieurs minutes se lirait comme un gel.
		ui_ticker_start "hashing archive (${SNAP_FAMILY})"
		sha256sum -- "${file}" >"${file}.sha256"
		ui_ticker_stop
		log_ok_row "archive created (${SNAP_FAMILY})" \
			"$(fmt_bytes "${size}") · $(fmt_duration "$((SECONDS - tar_start))")"
		ui_kv "file" "${file}"
		ui_kv "checksum" "${file}.sha256"
	fi
	return "${EX_OK}"
}

cmd_archive() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank

	ctx_load
	dest_verify_identity
	need_cmd tar
	need_cmd sha256sum
	need_cmd zstd

	local out
	out=$(archive_output_dir)
	if [[ ! -d ${out} ]]; then
		die "${EX_PREFLIGHT}" "output directory missing: ${out}"
	fi
	# l'archive ne doit pas entrer dans l'arborescence qu'elle archive
	local out_real snap_real
	out_real=$(realpath -m -- "${out}")
	snap_real=$(realpath -m -- "${SNAP_ROOT}")
	if [[ ${out_real} == "${snap_real}" || ${out_real} == "${snap_real}/"* ]]; then
		die "${EX_USAGE}" "the output directory cannot be inside ${SNAP_ROOT}."
	fi

	# Journal du run. Sans lui, `run_cmd` sans journal laisse passer la sortie
	# d'erreur de tar, qui prévient pour chaque socket rencontré (« socket
	# ignorée ») : sur un /etc ou un ~/.config vivants, cela faisait une dizaine
	# de lignes au milieu d'une archive réussie.
	# Il vit À CÔTÉ des archives : dans /tmp/backupsystem, un tmpfs vidé au
	# redémarrage, la seule trace d'un run de 27 Gio disparaissait — au moment
	# précis où on la cherche (un envoi rclone refusé trois jours plus tard).
	# Une simulation, elle, n'écrit rien dans le dossier de sortie.
	local run_log
	if ((${OPT_DRY_RUN:-0} == 0)); then
		run_log="${out}/${HOST_SAFE}-archive-$(now_local | tr ': ' '--').log"
	else
		run_log="$(bsng_run_dir)/archive-$(now_local | tr ': ' '--').log"
	fi
	log_open "${run_log}" noshare

	# Un transit de snapshot peut peser des gigaoctets : Ctrl-C ou die doivent
	# l'emporter, sinon le dossier de sortie garde une copie abandonnée.
	trap '_archive_stage_cleanup' EXIT

	local ref=${OPT_SNAPSHOT:-latest}
	local -a fams=()
	local fam
	# `OPT_PART` vaut « all » par défaut : seul OPT_PART_SET dit que
	# l'utilisateur a choisi un arbre.
	if ((${OPT_PART_SET:-0} != 0)) && [[ ${OPT_PART:-all} != all ]]; then
		# --part nomme UN arbre, et le refus de `snap_resolve` garde son sens si
		# la référence n'y est pas.
		snap_resolve "${ref}"
		fams=("${SNAP_FAMILY}")
	else
		# Sans --part : les DEUX arbres, comme `verify` et « delete backups ».
		# Refuser la lecture parce que l'identifiant existe des deux côtés
		# obligeait à lancer la commande deux fois pour un même travail.
		for fam in system data; do
			SNAP_FAMILY=${fam}
			snap_ref_has "${ref}" && fams+=("${fam}")
		done
	fi
	if ((${#fams[@]} == 0)); then
		# Aucun arbre ne porte la référence : laisser parler la résolution
		# habituelle, qui sait dire « not found » et l'arbre où elle a cherché.
		snap_resolve "${ref}"
	fi

	for fam in "${fams[@]}"; do
		# OPT_PART est posé par arbre : `snap_resolve` refuse d'arbitrer entre
		# deux arbres, et c'est cette information qu'on lui donne ici.
		OPT_PART=${fam}
		OPT_PART_SET=1
		snap_resolve "${ref}"
		_archive_one "${out}" || return $?
	done

	ui_kv "log" "${run_log}"
	# Même cadre que backup, restore, list, verify, doctor et prune.
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return "${EX_OK}"
}

cmd_push() {
	ctx_load
	dest_verify_identity

	local remote=${OPT_REMOTE:-${CFG[RCLONE_REMOTE]:-}}
	if [[ -z ${remote} ]]; then
		die "${EX_CONFIG}" "no rclone remote: use --remote or RCLONE_REMOTE in the configuration."
	fi
	# une dépendance manquante pour l'envoi relève de la famille archive/cloud
	# (code 7), pas de la configuration : l'aide le documente ainsi.
	if ! command -v rclone >/dev/null 2>&1; then
		die "${EX_CLOUD}" "missing command: rclone (upload to an rclone remote)"
	fi

	local file=${OPT_ARCHIVE:-}
	if [[ -z ${file} ]]; then
		# archive du snapshot demandé (ou la plus récente du dossier de sortie)
		local out
		out=$(archive_output_dir)
		local id
		snap_resolve "${OPT_SNAPSHOT}"
		id=${SNAP_ID}
		file=${out}/${HOST_SAFE}-${SNAP_FAMILY}-${id}.tar.zst
	fi
	if [[ ! -f ${file} ]]; then
		die "${EX_PREFLIGHT}" "archive missing: ${file} (run 'backupsystem archive')."
	fi

	local remotes
	remotes=$(rclone listremotes 2>/dev/null) || die "${EX_CLOUD}" "rclone returned no remote."
	local name=${remote%%:*}
	if ! printf '%s\n' "${remotes}" | grep -Fxq -- "${name}:"; then
		die "${EX_CLOUD}" "unknown rclone remote: ${name}: (configured: $(printf '%s' "${remotes}" | tr '\n' ' '))"
	fi

	log_info "uploading $(basename -- "${file}") to ${remote}"
	local rc=0
	run_cmd "" "rclone copy" rclone copy --update -v --stats-one-line --stats=10s -- "${file}" "${remote}" || rc=$?
	if ((rc != 0)); then
		die "${EX_CLOUD}" "rclone transfer failed (code ${rc})."
	fi
	if [[ -f ${file}.sha256 ]]; then
		run_cmd "" "rclone copy (checksum)" rclone copy --update -- "${file}.sha256" "${remote}" || true
	fi
	log_ok "transfer complete: ${remote}/$(basename -- "${file}")"
	return "${EX_OK}"
}
