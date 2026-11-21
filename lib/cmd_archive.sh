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

cmd_archive() {
	ctx_load
	dest_verify_identity
	need_cmd tar
	need_cmd sha256sum

	local id snap out file
	snap_resolve "${OPT_SNAPSHOT}"
	id=${SNAP_ID}
	snap=$(snap_dir "${id}")
	out=$(archive_output_dir)

	if [[ ! -d ${out} ]]; then
		die "${EX_PREFLIGHT}" "dossier de sortie absent : ${out}"
	fi
	# l'archive ne doit pas entrer dans l'arborescence qu'elle archive
	local out_real snap_real
	out_real=$(realpath -m -- "${out}")
	snap_real=$(realpath -m -- "${SNAP_ROOT}")
	if [[ ${out_real} == "${snap_real}" || ${out_real} == "${snap_real}/"* ]]; then
		die "${EX_USAGE}" "le dossier de sortie ne peut pas être dans ${SNAP_ROOT}."
	fi

	file=${out}/${HOST_SAFE}-${id}.tar.zst
	if [[ -e ${file} ]] && ((${OPT_FORCE:-0} == 0)); then
		die "${EX_PREFLIGHT}" "archive déjà présente : ${file} (utiliser --force)."
	fi

	need_cmd zstd
	log_info "création de l'archive ${file}"
	local rc=0
	# --acls/--xattrs : sans eux, capacités de fichier (security.capability) et
	# attributs utilisateur disparaissent de l'archive — donc des copies cloud.
	# tar + zstd sur un snapshot complet : long, donc indiqué.
	# En ssh le snapshot est rapatrié d'abord : tar a besoin de l'arbre, et le
	# transport est le seul chemin d'accès. Le temporaire est libéré ensuite.
	local tar_root=${SNAP_ROOT} stage=""
	if dest_is_remote; then
		stage=$(mktemp -d) || die "${EX_PREFLIGHT}" "répertoire temporaire impossible"
		repo_fetch_tree "snapshots/${id}" "${stage}/${id}" || {
			rm -rf -- "${stage}"
			die "${EX_BACKUP}" "rapatriement du snapshot ${id} impossible"
		}
		tar_root=${stage}
	fi
	ui_run_with_spinner "archive ${id}" \
		run_cmd "" "tar ${id}" tar -C "${tar_root}" --acls --xattrs --xattrs-include='*' -I 'zstd -T0 -10' -cf "${file}" "${id}" || rc=$?
	[[ -n ${stage} ]] && rm -rf -- "${stage}"
	if ((rc != 0)); then
		die "${EX_CLOUD}" "échec de création de l'archive."
	fi

	if ((${OPT_DRY_RUN:-0} == 0)); then
		local size
		size=$(stat -c '%s' -- "${file}")
		sha256sum -- "${file}" >"${file}.sha256"
		log_ok "archive créée"
		ui_kv "fichier" "${file}"
		ui_kv "taille" "$(fmt_bytes "${size}")"
		ui_kv "empreinte" "${file}.sha256"
	fi
	return "${EX_OK}"
}

cmd_push() {
	ctx_load
	dest_verify_identity

	local remote=${OPT_REMOTE:-${CFG[RCLONE_REMOTE]:-}}
	if [[ -z ${remote} ]]; then
		die "${EX_CONFIG}" "aucun remote rclone : utiliser --remote ou RCLONE_REMOTE dans la configuration."
	fi
	# une dépendance manquante pour l'envoi relève de la famille archive/cloud
	# (code 7), pas de la configuration : l'aide le documente ainsi.
	if ! command -v rclone >/dev/null 2>&1; then
		die "${EX_CLOUD}" "commande manquante : rclone (envoi vers un remote rclone)"
	fi

	local file=${OPT_ARCHIVE:-}
	if [[ -z ${file} ]]; then
		# archive du snapshot demandé (ou la plus récente du dossier de sortie)
		local out
		out=$(archive_output_dir)
		local id
		snap_resolve "${OPT_SNAPSHOT}"
		id=${SNAP_ID}
		file=${out}/${HOST_SAFE}-${id}.tar.zst
	fi
	if [[ ! -f ${file} ]]; then
		die "${EX_PREFLIGHT}" "archive absente : ${file} (lancer 'backupsystem archive')."
	fi

	local remotes
	remotes=$(rclone listremotes 2>/dev/null) || die "${EX_CLOUD}" "rclone n'a retourné aucun remote."
	local name=${remote%%:*}
	if ! printf '%s\n' "${remotes}" | grep -Fxq -- "${name}:"; then
		die "${EX_CLOUD}" "remote rclone inconnu : ${name}: (configuré : $(printf '%s' "${remotes}" | tr '\n' ' '))"
	fi

	log_info "envoi de $(basename -- "${file}") vers ${remote}"
	local rc=0
	run_cmd "" "rclone copy" rclone copy --update -v --stats-one-line --stats=10s -- "${file}" "${remote}" || rc=$?
	if ((rc != 0)); then
		die "${EX_CLOUD}" "échec du transfert rclone (code ${rc})."
	fi
	if [[ -f ${file}.sha256 ]]; then
		run_cmd "" "rclone copy (empreinte)" rclone copy --update -- "${file}.sha256" "${remote}" || true
	fi
	log_ok "transfert terminé : ${remote}/$(basename -- "${file}")"
	return "${EX_OK}"
}
