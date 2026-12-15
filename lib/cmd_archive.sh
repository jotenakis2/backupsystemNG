# shellcheck enable=all
# shellcheck shell=bash
#
# archive : tar.zst d'un snapshot + empreinte SHA-256.
# push    : envoi de l'archive vers un remote rclone.

# Dossier de sortie des archives. L'archive est un fichier LOCAL : c'est lui que
# `push` envoie ensuite par rclone, depuis cette machine.
#
# En transport ssh, DEST_RAW est le chemin du SERVEUR : le prendre pour un
# dossier de sortie désignait un chemin qui n'existe pas ici (et le refus disait
# « output directory missing: /data/backup/ordi », un chemin distant annoncé
# comme local). Faute de ARCHIVE_DIR et de --output, la fonction ne rend donc
# RIEN en ssh, et l'appelant refuse avec le nom des deux clés à poser.
archive_output_dir() {
	local out=${OPT_OUTPUT:-${CFG[ARCHIVE_DIR]:-}}
	if [[ -z ${out} ]]; then
		dest_is_remote && return 0
		out=${DEST_RAW}
	fi
	printf '%s\n' "${out%/}"
}

# Refus commun à `archive` et `push` quand aucun dossier de sortie n'est nommé.
_archive_out_required() {
	die "${EX_CONFIG}" "no archive directory: set ARCHIVE_DIR in the configuration or pass --output DIR — the archive is a local file, and in the ssh transport DESTINATION names a path on the server."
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

# Piège EXIT du run : nettoyer le transit, puis annoncer. Le code de sortie est
# déjà décidé quand ceci s'exécute ; l'annonce ne le change pas.
_archive_exit() {
	local rc=$?
	_archive_stage_cleanup
	notify_run_end "${rc}" archive ""
	return 0
}

# _archive_one OUT -- archive l'arbre SNAP_FAMILY du snapshot SNAP_ID.
# L'appelant a résolu l'identifiant ; cette fonction ne fait que le travail.
# tar (zstd) | age, en UNE passe : tar écrit son flux compressé sur stdout et
# age le chiffre. L'alternative — tar, puis age sur le fichier — doublerait le
# disque le temps du chiffrement, et une archive data fait des dizaines de Gio.
# `pipefail` : sans lui, un tar qui échoue au milieu du tuyau serait masqué par
# le dernier étage. Les deux stderr vont au journal, pas à l'écran : les
# avertissements « socket ignorée » ressemblaient à des erreurs sur une archive
# complète.
_archive_tar_age() {
	local root=$1 id=$2 dest=$3 log=$4
	(
		set -o pipefail
		tar -C "${root}" --acls --xattrs --xattrs-include='*' \
			-I 'zstd -T0 -10' -cf - "${id}" 2>>"${log}" |
			age -R "${CFG[AGE_KEY]}" -o "${dest}" 2>>"${log}"
	)
}

_archive_one() {
	local out=$1
	local id=${SNAP_ID}

	# Le nom porte l'ARBRE : un même identifiant peut exister dans system et dans
	# data, et deux archives ne doivent pas s'écraser l'une l'autre.
	# Le nom dit ce qu'on sait de l'archive : `.tar.zst` se lit sans rien,
	# `.tar.zst.age` demande la cle privee. C'est aussi ce que `push` regarde
	# pour prévenir d'un envoi en clair, et ce qu'un humain voit dans le nuage.
	# --no-encrypt l'emporte sur AGE_KEY pour CETTE archive : archiver sur un
	# disque qu'on porte soi-même est un cas légitime, et le run le dit.
	local encrypt=0
	if [[ -n ${CFG[AGE_KEY]:-} ]] && ((${OPT_NO_ENCRYPT:-0} == 0)); then
		encrypt=1
	fi
	local ext=".tar.zst"
	if ((encrypt != 0)); then
		ext=".tar.zst.age"
	fi
	local file=${out}/${HOST_SAFE}-${SNAP_FAMILY}-${id}${ext}
	if [[ -e ${file} ]] && ((${OPT_FORCE:-0} == 0)); then
		# --skip-existing : l'unité planifiée « archive + push » ne doit pas
		# échouer parce que l'archive de ce snapshot existe déjà (run manuel la
		# veille, reprise après un échec) — elle la garde et l'envoie. Un `die`
		# ici ferait échouer l'unité et, la seconde ExecStart n'étant pas
		# atteinte, l'envoi n'aurait pas lieu du tout.
		if ((${OPT_SKIP_EXISTING:-0} == 0)); then
			die "${EX_PREFLIGHT}" "archive already present: ${file} (use --force)."
		fi
		log_info_row "archive already present" "${file} (kept)"
		if [[ ! -f ${file}.sha256 ]]; then
			log_warn_row "no checksum alongside it" "${file}.sha256 is missing"
		fi
		return "${EX_OK}"
	fi

	# Deux colonnes : le chemin est une valeur, pas la fin d'une phrase.
	log_info_row "creating archive (${SNAP_FAMILY})" "${file}"
	if ((${OPT_NO_ENCRYPT:-0} != 0)) && [[ -n ${CFG[AGE_KEY]:-} ]]; then
		log_warn_row "not encrypted (--no-encrypt)" "AGE_KEY is set, but this archive is left in clear"
	fi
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
		# Le transit se crée ici, explicitement : laissé à `repo_fetch_tree`, son
		# échec remontait comme « cannot fetch snapshot » sans nommer le dossier.
		if ! mkdir -p -- "${stage}" 2>/dev/null; then
			die "${EX_PREFLIGHT}" "cannot create the staging directory: ${stage} (the output directory must be writable)"
		fi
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
	# Les sockets d'un arbre ne peuvent pas entrer dans une archive : tar les
	# ignore et écrit une ligne par socket, qui part dans le journal. Un relevé
	# d'une ligne remplace cette boue à l'écran — le journal, lui, garde les
	# siennes : c'est la mémoire du run.
	local log_from=0
	if [[ -n ${BSNG_LOG_FILE:-} && -f ${BSNG_LOG_FILE} ]]; then
		log_from=$(stat -c %s -- "${BSNG_LOG_FILE}" 2>/dev/null) || log_from=0
	fi
	local tar_start=${SECONDS}
	if ((encrypt != 0)); then
		ui_run_with_spinner "archiving snapshot (${SNAP_FAMILY}, age)" \
			_archive_tar_age "${tar_root}" "${id}" "${file}" "${BSNG_LOG_FILE:-/dev/null}" || rc=$?
	else
		ui_run_with_spinner "archiving snapshot (${SNAP_FAMILY})" \
			run_cmd "${BSNG_LOG_FILE:-}" "tar ${id}" tar -C "${tar_root}" --acls --xattrs --xattrs-include='*' -I 'zstd -T0 -10' -cf "${file}" "${id}" || rc=$?
	fi
	_archive_stage_cleanup
	if ((rc != 0)); then
		die "${EX_CLOUD}" "archive creation failed."
	fi
	if [[ -n ${BSNG_LOG_FILE:-} && -f ${BSNG_LOG_FILE} ]]; then
		local nsock
		nsock=$(tail -c +"$((log_from + 1))" -- "${BSNG_LOG_FILE}" 2>/dev/null |
			grep -c 'socket ignored' || true)
		if [[ ${nsock} =~ ^[0-9]+$ ]] && ((nsock > 0)); then
			log_info_row "sockets skipped (${SNAP_FAMILY})" \
				"$(plural "${nsock}" "socket" "sockets") · tar cannot archive them, so they are not in the archive"
		fi
	fi

	if ((${OPT_DRY_RUN:-0} == 0)); then
		local size
		size=$(stat -c '%s' -- "${file}")
		# Empreinte : muette elle aussi, et longue sur une archive de plusieurs
		# gigaoctets (sha256sum est mono-thread). Compteur d'attente SEUL, sans
		# colonne d'octets : cette étape ne transfère rien, et « 0 B written »
		# pendant plusieurs minutes se lirait comme un gel.
		ui_ticker_start "hashing archive (${SNAP_FAMILY})"
		# Nom SEUL dans le fichier, pas le chemin absolu : `sha256sum -c` doit
		# marcher depuis le dossier qui porte l'archive — ici comme sur une
		# copie téléchargée ou poussée ailleurs. Avec /mnt/archives écrit en
		# dur, la vérification ne trouvait que ce disque-ci. Même règle que
		# `checksums.sha256` du dépôt, qui est relatif lui aussi.
		(cd -- "${out}" && sha256sum -- "$(basename -- "${file}")") >"${file}.sha256"
		ui_ticker_stop
		local elapsed=$((SECONDS - tar_start))
		log_ok_row "archive created (${SNAP_FAMILY})" \
			"$(fmt_bytes "${size}") · $(fmt_duration "${elapsed}")"
		ui_kv "file" "${file}"
		ui_kv "checksum" "${file}.sha256"
		# La ligne que journalctl garde d'un run minuté : sans elle, « a archivé »
		# et « n'a rien fait » se ressemblaient dans le journal de l'unité.
		log_conclusion "archive (${SNAP_FAMILY}): $(fmt_bytes "${size}") · $(fmt_duration "${elapsed}") · ${file}$(dest_conclusion_context)"
	fi
	return "${EX_OK}"
}

# Décompresse une archive dans un dossier : zstd | tar, et age -d devant quand
# l'archive est chiffrée (la clé privée est passée en clair, jamais mise en
# configuration). `pipefail` : une erreur de age ou zstd ne doit pas se cacher
# derrière tar.
_archive_extract() { # $1=archive $2=dossier cible $3=clé privée (vide si claire)
	local file=$1 target=$2 key=${3:-}
	if [[ -n ${key} ]]; then
		(
			set -o pipefail
			age -d -i "${key}" -- "${file}" |
				tar -C "${target}" --acls --xattrs --xattrs-include='*' -I zstd -xf -
		)
	else
		tar -C "${target}" --acls --xattrs --xattrs-include='*' -I zstd -xf "${file}"
	fi
}

# `archive --test FILE [--key FILE]` : décompresse l'archive dans
# ~/.cache/testbsng (vidé au préalable) pour prouver qu'elle se restaure. Une
# archive `.age` exige la clé privée age ; une archive en clair refuse une clé
# donnée. Ne lit ni n'écrit le dépôt, n'a pas besoin de la configuration.
_archive_test() {
	local file=${OPT_ARCHIVE_TEST}
	local key=${OPT_ARCHIVE_KEY:-}
	# Une option d'archive ordinaire ici ne serait pas lue : refus, pas silence.
	if ((${OPT_SNAPSHOT_SET:-0} != 0)) || ((${OPT_PART_SET:-0} != 0)) ||
		[[ -n ${OPT_OUTPUT:-} ]] || ((${OPT_NO_ENCRYPT:-0} != 0)) ||
		((${OPT_SKIP_EXISTING:-0} != 0)); then
		die "${EX_USAGE}" "--test reads only the file it is given: no --snapshot, --part, --output, --no-encrypt or --skip-existing."
	fi
	[[ -f ${file} ]] || die "${EX_PREFLIGHT}" "archive missing: ${file}"
	need_cmd tar "archive --test needs tar to decompress the archive: pacman -S tar, apt install tar"
	need_cmd zstd "archive --test needs zstd to decompress the tarball: pacman -S zstd, apt install zstd"
	if [[ ${file} == *.age ]]; then
		need_cmd age "this archive is encrypted: archive --test needs age — pacman -S age, apt install age"
		[[ -n ${key} ]] || die "${EX_USAGE}" "encrypted archive: pass the age private key with --key FILE (e.g. ~/.config/bsng/backup.key)."
		[[ -f ${key} && -r ${key} ]] || die "${EX_PREFLIGHT}" "key file missing or unreadable: ${key}"
	elif [[ -n ${key} ]]; then
		die "${EX_USAGE}" "--key is for an encrypted archive (.age): ${file} is in clear."
	fi

	local cache=${XDG_CACHE_HOME:-${HOME}/.cache}
	local target=${cache}/testbsng
	[[ -n ${cache} && ${target} != / ]] || die "${EX_PREFLIGHT}" "cannot resolve the test directory"
	# Un dossier vidé d'abord : un reste d'un essai précédent ferait croire à un
	# fichier rendu par cette archive.
	if ! rm -rf -- "${target}" 2>/dev/null || ! mkdir -p -- "${target}" 2>/dev/null; then
		die "${EX_PREFLIGHT}" "cannot prepare the test directory: ${target}"
	fi
	local start=${SECONDS} rc=0
	ui_run_with_spinner "decompressing $(basename -- "${file}")" \
		_archive_extract "${file}" "${target}" "${key}" || rc=$?
	if ((rc != 0)); then
		die "${EX_CLOUD}" "archive test failed: cannot decompress ${file} into ${target} (code ${rc})."
	fi
	local elapsed=$((SECONDS - start)) size
	size=$(stat -c '%s' -- "${file}" 2>/dev/null) || size=0
	log_ok_row "archive extracted" "$(basename -- "${file}") · $(fmt_bytes "${size}") · $(fmt_duration "${elapsed}")"
	ui_kv "output" "${target}"
	log_conclusion "archive test: $(basename -- "${file}") → ${target} · $(fmt_duration "${elapsed}")"
	return "${EX_OK}"
}

cmd_archive() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank
	# `--archive` et `--remote` nomment ce qu'on POUSSE : les accepter ici et les
	# ignorer ferait croire à un envoi qui n'a pas eu lieu. Même règle que
	# `--source` hors de « --part data » : refus, jamais silence.
	if [[ -n ${OPT_ARCHIVE:-} ]]; then
		die "${EX_USAGE}" "--archive names the file to PUSH: 'push --archive FILE'. 'archive' builds the snapshot's own archive."
	fi
	if [[ -n ${OPT_REMOTE:-} ]]; then
		die "${EX_USAGE}" "--remote is a push destination: 'push --remote REMOTE'. 'archive' writes into --output."
	fi

	# `--test FILE` décompresse une archive existante : pas de snapshot, pas de
	# dépôt à lire, pas de clé de configuration à charger.
	if [[ -n ${OPT_ARCHIVE_TEST:-} ]]; then
		_archive_test
		return $?
	fi

	ctx_load
	dest_verify_identity
	need_cmd tar "archive needs it to build the tarball: pacman -S tar, apt install tar"
	if [[ -n ${CFG[AGE_KEY]:-} ]]; then
		need_cmd age "AGE_KEY is set, so archive encrypts: pacman -S age, apt install age, dnf install age"
	fi
	need_cmd sha256sum
	need_cmd zstd "archive needs it to compress: pacman -S zstd, apt install zstd, dnf install zstd"

	local out
	out=$(archive_output_dir)
	[[ -n ${out} ]] || _archive_out_required
	if [[ ! -d ${out} ]]; then
		die "${EX_PREFLIGHT}" "output directory missing: ${out}"
	fi
	# Écriture testée AVANT le premier geste : mesuré sur /mnt/archives, qui
	# appartenait à root — le run a annoncé « creating archive », n'a pas pu
	# ouvrir son journal, puis a échoué sur « cannot fetch snapshot », un message
	# qui accusait le rapatriement alors que le répertoire refusait l'écriture.
	if [[ ! -w ${out} ]]; then
		die "${EX_PREFLIGHT}" "output directory not writable: ${out} — owner $(stat -c '%U:%G' -- "${out}" 2>/dev/null || printf '?'), running as $(id -un). Choose a directory this account can write (ARCHIVE_DIR or --output)."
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
	trap '_archive_exit' EXIT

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

# Fichier rclone de l'utilisateur qui a lancé `sudo`.
#
# Sous sudo, rclone lit /root/.config/rclone/rclone.conf : le remote de cet
# utilisateur devient invisible et l'erreur dit « (configured: ) » — un remote
# qui existe pourtant, configuré dans SON home. Le fichier n'est proposé que si
# le défaut ne connaît pas le remote demandé (voir cmd_push), et jamais quand
# RCLONE_CONFIG est déjà posé : une variable d'environnement explicite gagne.
_rclone_sudo_config() {
	((EUID == 0)) || return 1
	[[ -z ${RCLONE_CONFIG:-} ]] || return 1
	local user=${SUDO_USER:-}
	[[ -n ${user} && ${user} != root ]] || return 1
	local home
	home=$(getent passwd "${user}" 2>/dev/null | cut -d: -f6) || home=""
	[[ -n ${home} ]] || return 1
	local conf=${home}/.config/rclone/rclone.conf
	[[ -f ${conf} && -r ${conf} ]] || return 1
	printf '%s\n' "${conf}"
}

# _push_one FILE REMOTE LABEL — envoie une archive et son empreinte.
_push_one() {
	local file=$1 remote=$2 label=$3
	local dry=${OPT_DRY_RUN:-0}
	local started=${SECONDS} size rc=0
	size=$(stat -c '%s' -- "${file}")
	if ((dry == 0)); then
		log_info_row "uploading ${label}" "$(basename -- "${file}") → ${remote}"
		ui_ticker_start "uploading ${label}"
	fi
	# rclone -v écrit sur la sortie d'erreur : au journal quand il y en a un,
	# sinon ses lignes de statistiques percent la ligne d'attente.
	run_cmd "${BSNG_LOG_FILE:-}" "rclone copy" \
		rclone copy --update -v --stats-one-line --stats=10s -- "${file}" "${remote}" || rc=$?
	# L'empreinte suit l'archive : sans elle, un fichier altéré en transit ne se
	# voit qu'au moment de le restaurer.
	if ((rc == 0)) && [[ -f ${file}.sha256 ]]; then
		local crc=0
		run_cmd "${BSNG_LOG_FILE:-}" "rclone copy (checksum)" \
			rclone copy --update -- "${file}.sha256" "${remote}" || crc=$?
		# Un envoi d'empreinte raté ne défait pas l'archive, mais il ne doit pas
		# passer pour un succès : sans elle, la copie distante n'est plus
		# vérifiable, et `|| true` le taisait.
		if ((crc != 0)); then
			log_warn_row "checksum not uploaded" "${file}.sha256 (code ${crc})"
		fi
	fi
	ui_ticker_stop
	if ((rc != 0)); then
		die "${EX_CLOUD}" "rclone transfer failed (code ${rc})."
	fi
	# Une simulation a écrit son plan : rien n'est parti, donc annoncer
	# « uploaded » serait faux.
	if ((dry != 0)); then
		return 0
	fi
	local elapsed=$((SECONDS - started))
	log_ok_row "uploaded ${label}" "$(fmt_bytes "${size}") · $(fmt_duration "${elapsed}")"
	log_conclusion "push ${label}: $(fmt_bytes "${size}") · $(fmt_duration "${elapsed}") → ${remote}$(dest_conclusion_context)"
}

cmd_push() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank
	# Ce qui n'appartient qu'à `archive` est refusé ici, jamais ignoré : un
	# --no-encrypt accepté puis sans effet ferait croire à un tarball en clair.
	if ((${OPT_NO_ENCRYPT:-0} != 0)); then
		die "${EX_USAGE}" "--no-encrypt is an archive option: 'archive --no-encrypt'. push sends the file as it is."
	fi
	if ((${OPT_SKIP_EXISTING:-0} != 0)); then
		die "${EX_USAGE}" "--skip-existing is an archive option: it decides whether an EXISTING local archive is kept or rebuilt ('archive --skip-existing'). push sends whatever it finds."
	fi

	ctx_load
	dest_verify_identity

	local remote=${OPT_REMOTE:-${CFG[RCLONE_REMOTE]:-}}
	if [[ -z ${remote} ]]; then
		die "${EX_CONFIG}" "no rclone remote: use --remote or RCLONE_REMOTE in the configuration."
	fi
	local out
	out=$(archive_output_dir)

	# Journal du run : à côté des archives, comme celui de `archive` — dans
	# /tmp il disparaît au redémarrage, et un envoi refusé trois jours plus tard
	# se diagnostique avec lui. Une simulation n'écrit rien dans la sortie.
	local run_log
	if ((${OPT_DRY_RUN:-0} == 0)) && [[ -d ${out} ]]; then
		run_log="${out}/${HOST_SAFE}-push-$(now_local | tr ': ' '--').log"
	else
		run_log="$(bsng_run_dir)/push-$(now_local | tr ': ' '--').log"
	fi
	log_open "${run_log}" noshare

	# --- quelles archives ? ---------------------------------------------------
	local ref=${OPT_SNAPSHOT:-latest} fam candidate line
	local -a files=() labels=() missing=()
	if [[ -n ${OPT_ARCHIVE:-} ]]; then
		files=("${OPT_ARCHIVE}")
		labels=("archive")
	else
		local -a fams=()
		# Sans --archive, on cherche dans le dossier de sortie : il doit être
		# nommé (en ssh, DESTINATION est un chemin serveur, pas un dossier ici).
		[[ -n ${out} ]] || _archive_out_required
		# `OPT_PART` vaut « all » par défaut : seul OPT_PART_SET dit que
		# l'utilisateur a choisi un arbre.
		if ((${OPT_PART_SET:-0} != 0)) && [[ ${OPT_PART:-all} != all ]]; then
			snap_resolve "${ref}"
			fams=("${SNAP_FAMILY}")
		else
			# Sans --part : les DEUX arbres, comme `archive`, `verify` et
			# « delete backups ». Une archive par arbre, donc un envoi par arbre.
			for fam in system data; do
				SNAP_FAMILY=${fam}
				snap_ref_has "${ref}" && fams+=("${fam}")
			done
			if ((${#fams[@]} == 0)); then
				# Aucun arbre ne porte la référence : laisser parler la
				# résolution habituelle, qui dit où elle a cherché.
				snap_resolve "${ref}"
			fi
		fi
		for fam in "${fams[@]}"; do
			# OPT_PART est posé par arbre : `snap_resolve` refuse d'arbitrer
			# entre deux arbres, et c'est cette information qu'on lui donne.
			OPT_PART=${fam}
			OPT_PART_SET=1
			snap_resolve "${ref}"
			candidate=${out}/${HOST_SAFE}-${SNAP_FAMILY}-${SNAP_ID}.tar.zst
			# Le nom dit si l'archive est chiffrée : on accepte les deux, et
			# `.age` d'abord — s'il existe une version chiffrée du même
			# snapshot, c'est elle qu'on veut dans le nuage.
			if [[ -f ${candidate}.age ]]; then
				files+=("${candidate}.age")
				labels+=("archive (${SNAP_FAMILY}, encrypted)")
			elif [[ -f ${candidate} ]]; then
				files+=("${candidate}")
				labels+=("archive (${SNAP_FAMILY})")
			else
				missing+=("${SNAP_FAMILY}: ${candidate}")
			fi
		done
	fi
	if ((${#files[@]} == 0)); then
		if [[ -n ${OPT_ARCHIVE:-} ]]; then
			die "${EX_PREFLIGHT}" "archive missing: ${OPT_ARCHIVE} (run 'backupsystem archive')."
		fi
		die "${EX_PREFLIGHT}" "no archive in ${out} for snapshot ${ref} (run 'backupsystem archive' with the same --output)."
	fi
	# Contrôle d'existence AVANT le premier envoi : un `--archive` qui ne désigne
	# rien doit être refusé comme tel, pas par rclone au milieu du bloc.
	local f
	for f in "${files[@]}"; do
		if [[ ! -f ${f} ]]; then
			die "${EX_PREFLIGHT}" "archive missing: ${f} (run 'backupsystem archive')."
		fi
	done
	# Envoi en clair : l'archive part chez quelqu'un d'autre, et un `.tar.zst`
	# se lit sans rien. On prévient (défaut), on peut refuser, ou se taire.
	# Le `<chemin>.age` est la seule forme considérée comme chiffrée : c'est ce
	# que `archive` écrit quand AGE_KEY est renseigné.
	local policy=${CFG[UNENCRYPTED_PUSH]:-warn}
	for f in "${files[@]}"; do
		[[ ${f} == *.age ]] && continue
		case ${policy} in
		allow) ;;
		refuse)
			die "${EX_CLOUD}" "refusing to push an unencrypted archive to ${remote}: $(basename -- "${f}") — set AGE_KEY so 'archive' encrypts it, or UNENCRYPTED_PUSH=allow"
			;;
		*)
			log_warn_row "unencrypted archive" "$(basename -- "${f}") → ${remote}: the provider can read it (set AGE_KEY, or UNENCRYPTED_PUSH=allow)"
			;;
		esac
	done

	# rclone n'est requis qu'au moment d'ENVOYER : une politique qui refuse
	# l'archive en clair doit pouvoir le dire sur une machine sans rclone, sinon
	# le refus dépend d'un outil absent et le message parle de la mauvaise chose.
	# une dépendance manquante pour l'envoi relève de la famille archive/cloud
	# (code 7), pas de la configuration : l'aide le documente ainsi.
	if ! command -v rclone >/dev/null 2>&1; then
		die "${EX_CLOUD}" "missing command: rclone (push uploads to an rclone remote; the snapshot and archive commands are unaffected) — pacman -S rclone, apt install rclone, or https://rclone.org/install/"
	fi

	# Un arbre du snapshot qui n'a pas d'archive : le dire une fois, sans
	# refuser — l'envoi de l'autre arbre reste légitime.
	for line in "${missing[@]}"; do
		log_warn_row "no archive to push" "${line}"
	done

	# --- remote ---------------------------------------------------------------
	local remotes name
	name=${remote%%:*}
	remotes=$(rclone listremotes 2>/dev/null) || remotes=""
	if ! grep -Fxq -- "${name}:" <<<"${remotes}"; then
		# Sous sudo, rclone ne voit pas le fichier de l'utilisateur qui a lancé
		# la commande. On ne prend le sien que s'il connaît CE remote : un
		# fichier racine complet ne doit pas être remplacé par celui d'un
		# utilisateur qui ne l'a pas.
		local user_conf=""
		user_conf=$(_rclone_sudo_config) || user_conf=""
		if [[ -n ${user_conf} ]] &&
			grep -Fxq -- "${name}:" < <(rclone listremotes --config "${user_conf}" 2>/dev/null); then
			export RCLONE_CONFIG=${user_conf}
			remotes=$(rclone listremotes 2>/dev/null) || remotes=""
			log_info_row "rclone config" "${user_conf}"
		fi
	fi
	if ! grep -Fxq -- "${name}:" <<<"${remotes}"; then
		die "${EX_CLOUD}" "unknown rclone remote: ${name}: (configured: $(printf '%s' "${remotes}" | tr '\n' ' '))"
	fi

	local i
	for i in "${!files[@]}"; do
		_push_one "${files[${i}]}" "${remote}" "${labels[${i}]}" || return $?
	done

	ui_kv "log" "${run_log}"
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return "${EX_OK}"
}
