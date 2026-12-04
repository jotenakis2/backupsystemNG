# shellcheck enable=all
# shellcheck shell=bash
#
# Snapshots : nommage, résolution, liste, manifeste, plan de rétention.
#
# Deux ARBRES, un par famille :
#   snapshots/system/<id>/{system,meta,logs}/   + manifest.env
#   snapshots/data/<id>/{data/<chemin>,meta,logs}/ + manifest.env
# Le lien 'latest' est propre à chaque arbre : snapshots/system/latest,
# snapshots/data/latest.
#
# SNAP_FAMILY (system|data) dit dans quel arbre les primitives ci-dessous
# travaillent. Elle est posée EXPLICITEMENT par la commande qui l'utilise (et
# restaurée par toute fonction qui change d'arbre) : sans cela, un même
# identifiant présent des deux côtés ferait lire le manifeste de l'autre arbre.

# Racine de l'arbre courant (vue locale).
snap_tree_root() {
	printf '%s/%s\n' "${SNAP_ROOT}" "${SNAP_FAMILY}"
}

# Chemin RELATIF au dépôt de l'arbre courant — la forme qu'attendent les
# primitives repo_* (jamais un chemin local : en ssh, il n'existe pas).
snap_tree_rel() {
	printf 'snapshots/%s\n' "${SNAP_FAMILY}"
}

# Chemin relatif au dépôt d'un snapshot de l'arbre courant.
snap_rel() {
	printf 'snapshots/%s/%s\n' "${SNAP_FAMILY}" "$1"
}

snap_dir() {
	printf '%s/%s/%s\n' "${SNAP_ROOT}" "${SNAP_FAMILY}" "$1"
}

snap_exists() {
	repo_dir_exists "$(snap_rel "$1")"
}

# snap_family_for_part PART — fixe SNAP_FAMILY d'après la partie demandée :
# system décrit la machine, data décrit les arbres de données. Partie et arbre
# portent le même nom — c'est le point de la v3.
# Rend 1 quand la partie ne choisit pas d'arbre (vide ou « all »).
snap_family_for_part() {
	local part=${1:-}
	case ${part} in
	system) SNAP_FAMILY=system ;;
	data) SNAP_FAMILY=data ;;
	'' | all) return 1 ;;
	*) die "${EX_USAGE}" "unknown part: ${part} (expected: system, data, all)" ;;
	esac
	return 0
}

# snap_ref_has REF — la référence existe-t-elle dans l'arbre courant ?
# « latest » et la référence vide désignent le dernier snapshot de l'arbre.
snap_ref_has() {
	local ref=${1:-latest} id
	if [[ -z ${ref} || ${ref} == latest ]]; then
		snap_latest >/dev/null 2>&1
		return
	fi
	# une référence contenant un séparateur n'est pas un identifiant : on ne
	# cherche pas à la faire correspondre par préfixe.
	[[ ${ref} != */* && ${ref} != "." && ${ref} != ".." ]] || return 1
	snap_exists "${ref}" && return 0
	# Même piège que dans _snap_resolve_core : un remplacement trop large avait
	# posé ici un `${list}` qui n'existe pas dans cette fonction. La source est
	# snap_list (le listing du dépôt, transport compris).
	while IFS= read -r id; do
		[[ ${id} == "${ref}"* ]] && return 0
	done < <(snap_list)
	return 1
}

# snap_pick_family REF [PART] — choisit l'arbre d'une LECTURE, résultat dans
# SNAP_FAMILY. Rend 1 si la référence n'existe dans aucun arbre (l'appelant
# rend alors le message « not found » de l'arbre où il a cherché).
#
# Règle : --part choisit l'arbre (system ou data). Sans
# --part, une référence présente dans les DEUX arbres est refusée : deux
# snapshots différents portent le même identifiant, et deviner reviendrait à
# lire l'un en croyant lire l'autre.
snap_pick_family() {
	local ref=${1:-latest} part=${2:-} allow_both=${3:-0}
	# « --part all » n'est pas un arbre : la restauration le traduit en « les
	# deux ». On résout alors l'identifiant dans l'un ou l'autre (c'est le même)
	# et l'appelant parcourt les deux arbres.
	if [[ ${part} == "all" ]] && ((allow_both != 0)); then
		SNAP_FAMILY=system
		if ! snap_ref_has "${ref}"; then
			SNAP_FAMILY=data
			snap_ref_has "${ref}" || SNAP_FAMILY=system
		fi
		return 0
	fi
	if snap_family_for_part "${part}"; then
		return 0
	fi
	local -i in_system=0 in_data=0
	SNAP_FAMILY=system
	snap_ref_has "${ref}" && in_system=1
	SNAP_FAMILY=data
	snap_ref_has "${ref}" && in_data=1
	if ((in_system != 0 && in_data != 0)); then
		die "${EX_PREFLIGHT}" "snapshot ${ref} exists in both trees (system and data): add --part system to read the system tree, or --part data to read the data tree."
	fi
	if ((in_system != 0)); then
		SNAP_FAMILY=system
		return 0
	fi
	if ((in_data != 0)); then
		SNAP_FAMILY=data
		return 0
	fi
	SNAP_FAMILY=system
	return 1
}

# Nouvel identifiant. Le tag optionnel est assaini pour rester portable.
snap_new_id() {
	local tag=${1:-}
	local ts
	ts=$(snap_ts)
	if [[ -n ${tag} ]]; then
		tag=${tag//[^A-Za-z0-9._-]/_}
		printf '%s-%s\n' "${ts}" "${tag}"
	else
		printf '%s\n' "${ts}"
	fi
}

# Le code de retour REMONTE. En pipeline, le `die` de repo_list_snapshots ne
# tuait que le sous-shell de gauche : `sort` rendait 0, l'appelant croyait à une
# liste vide, et prune concluait « nothing to prune » avec un code de succès
# pendant qu'un minuteur notait la rétention appliquée. Mesuré : listing en 255,
# « 0 snapshot » et rc=0.
snap_list() {
	local out rc=0
	out=$(repo_list_snapshots) || rc=$?
	((rc == 0)) || return "${rc}"
	[[ -n ${out} ]] || return 0
	printf '%s\n' "${out}" | sort -u
}

# Supprime les dossiers de snapshots incomplets (sans manifeste).
# À appeler verrou tenu : aucun autre run ne peut être en cours.
#
# Passe par les primitives du dépôt : en transport ssh, un « find » sur
# ${SNAP_ROOT} interrogerait le montage — exactement la dépendance qu'on
# supprime. Coût : une requête de listing, puis une par dossier candidat (il y
# en a peu : les snapshots valides sont écartés au premier test).
snap_clean_incomplete() {
	local type name
	# La liste des snapshots COMPLETS vient d'une seule requête dont l'échec est
	# fatal (_repo_rsync_rc, code 4). L'ancienne version testait chaque manifeste
	# séparément : en ssh, ce test n'est qu'un rsync --list-only, et une coupure
	# réseau répondait « absent » — le snapshot complet était alors supprimé.
	# « Je n'ai pas pu demander » n'est pas « il n'y a rien ».
	local complete
	complete=$(repo_list_snapshots) || return 0
	local -A is_complete=()
	while IFS= read -r name; do
		[[ -n ${name} ]] && is_complete["${name}"]=1
	done <<<"${complete}"

	while IFS=$'	' read -r type name; do
		[[ ${type} == d ]] || continue
		[[ -n ${is_complete[${name}]:-} ]] && continue
		# La suppression d'un snapshot complet dure : sans indicateur, le
		# terminal paraît figé. Dire après, pas avant : le message décrit ce
		# qui a eu lieu.
		local rc=0
		ui_run_with_spinner "deleting incomplete snapshot ${SNAP_FAMILY}/${name}" \
			dest_rm_tree "$(snap_dir "${name}")" || rc=$?
		if ((rc != 0)); then
			# un snapshot sans manifeste est ignoré par list/prune : ne pas
			# empêcher la sauvegarde du jour à cause d'un reste de la veille
			log_warn_row "incomplete snapshot not removed" \
				"$(dest_path "$(snap_dir "${name}")") — it will be retried on the next run"
		else
			# Vue du serveur en ssh : c'est là que le snapshot vit, et le
			# montage local n'est qu'un accès (vocation à disparaître).
			log_warn_row "incomplete snapshot removed" "$(dest_path "$(snap_dir "${name}")")"
		fi
	done < <(repo_list "snapshots/${SNAP_FAMILY}")
	return 0
}


# snap_check_schema SNAP_DIR — refuse un snapshot écrit par une autre génération.
#
# Le manifeste porte SCHEMA depuis toujours, mais rien ne le lisait : un snapshot
# d'une autre forme était interprété au hasard. Le contrôle est fait là où l'on
# OUVRE un snapshot — restaurer, vérifier, archiver — et pas au listage ni à la
# suppression : on doit pouvoir inventorier et supprimer ce qu'on ne sait plus
# lire.
snap_check_schema() {
	local dir=$1 id schema
	id=$(basename -- "${dir}")
	# Le manifeste se lit par le DÉPÔT, pas par un chemin local : en transport ssh
	# sans montage, "${dir}/manifest.env" n'existe pas et le contrôle répondait
	# « schema missing » sur un snapshot parfaitement valide (cas 48).
	schema=$(repo_cat "$(repo_rel "${dir}/manifest.env")" 2>/dev/null |
		awk -F= '$1 == "SCHEMA" { print $2; exit }') || schema=""
	[[ -n ${schema} ]] || schema="missing"
	if [[ ${schema} != "${BSNG_SCHEMA}" ]]; then
		die "${EX_PREFLIGHT}" "snapshot ${id} was written by another generation (schema ${schema}, this tool reads ${BSNG_SCHEMA}): it cannot be restored or verified. Delete it with 'backupsystem delete backups --snapshot ${id} --yes', or use the older binary."
	fi
	return 0
}

# snap_order_newest_first — identifiants de l'arbre courant (SNAP_FAMILY), du
# plus récent au plus ancien, sur l'instant UTC du manifeste.
#
# Le tri lexicographique des identifiants dépend de l'offset local qu'ils
# portent : au retour à l'heure d'hiver, « 02-30-00+0200 » précède
# « 02-30-00+0100 » dans l'ordre du texte alors qu'il lui est ANTÉRIEUR. Une fois
# par an, la rétention supprimait donc le vrai dernier snapshot et « latest »
# désignait l'avant-dernier. Un manifeste sans STARTED_UTC (snapshot ancien)
# retombe sur son identifiant : moins juste, jamais faux d'un cran de plus.
snap_order_newest_first() {
	local id utc rc=0 list
	local -a pairs=()
	# Même raison : une substitution de processus masquerait l'échec du listing.
	list=$(snap_list) || rc=$?
	((rc == 0)) || return "${rc}"
	while IFS= read -r id; do
		[[ -n ${id} ]] || continue
		utc=$(snap_manifest_get "${id}" STARTED_UTC 2>/dev/null) || utc=""
		if [[ -n ${utc} ]]; then
			# Même gabarit pour tout le monde : « 2026-11-28T23:06:48 ».
			utc=${utc:0:19}
		else
			# Manifeste illisible : l'identifiant est la seule date disponible, et
			# il porte l'heure LOCALE (« 2026-11-28T23-06-48+0100 »). Le laisser
			# tel quel le classait à côté des autres, pas avec eux : un snapshot
			# illisible atterrissait en fin d'ordre, sortait de KEEP_LAST et
			# partait à l'élagage. On le remet au même gabarit ; il reste décalé
			# du fuseau (une heure au changement d'heure), ce qui ne peut déplacer
			# que les snapshots de la même heure — jamais l'écarter du classement.
			local _d=${id:0:10} _t=${id:11:8}
			[[ -n ${_d} && -n ${_t} ]] && utc="${_d}T${_t//-/:}" || utc=${id}
		fi
		pairs+=("${utc}"$'\t'"${id}")
	done <<<"${list}"
	((${#pairs[@]})) || return 0
	printf '%s\n' "${pairs[@]}" | sort -r -k1,1 | cut -f2-
}

# Dernier snapshot valide de l'arbre courant : le lien s'il mène quelque part,
# sinon le premier de l'ordre UTC (voir snap_order_newest_first : l'identifiant
# seul n'est pas chronologique au changement d'heure).
snap_latest() {
	# Cache posé par un appelant qui a déjà rapatrié les manifestes (`verify`) :
	# sans lui, la résolution relisait un manifeste par snapshot — sept lectures
	# ssh, cinq secondes, avant le moindre contrôle.
	if [[ -n ${_SNAP_LATEST_CACHE[${SNAP_FAMILY}]:-} ]]; then
		printf '%s\n' "${_SNAP_LATEST_CACHE[${SNAP_FAMILY}]}"
		return 0
	fi
	local v
	if v=$(repo_get_latest); then
		printf '%s\n' "${v}"
		return 0
	fi
	# Pas de lien exploitable (transport ssh, ou lien absent/cassé) : le dernier
	# snapshot valide est le premier de l'ordre UTC (voir snap_order_newest_first :
	# l'identifiant seul n'est pas chronologique au changement d'heure).
	local last
	last=$(snap_order_newest_first | head -n 1)
	[[ -n ${last} ]] || return 1
	printf '%s\n' "${last}"
}

# Résout 'latest', un id exact ou un préfixe unique, DANS L'ARBRE CHOISI PAR
# --part (voir snap_pick_family). Résultat dans SNAP_ID.
# Appeler directement (jamais en substitution de commande) : un échec doit
# terminer le processus, pas un sous-shell.
SNAP_ID=""
_snap_resolve_core() {
	local ref=${1:-latest} allow_both=${2:-0}
	local part=""
	# --part n'a de sens que s'il a été DONNÉ : la valeur par défaut (« all »)
	# ne choisit pas d'arbre, c'est la référence qui décide.
	if ((${OPT_PART_SET:-0} != 0)); then
		part=${OPT_PART:-}
	elif ((allow_both != 0)); then
		# Lecture des DEUX arbres (restore) : ne rien préciser vaut « all ».
		# Demander l'arbre pour une opération qui sait les prendre tous les deux
		# n'apportait rien, sinon un refus à la première tentative.
		part="all"
	fi

	if [[ ${ref} != "latest" && ${ref} != "" ]]; then
		# « --snapshot ../../.. » désignait n'importe quel dossier existant. La
		# forme complète n'est PAS exigée : un préfixe reste résolu plus bas, et
		# une référence vide vaut « latest ». On refuse seulement ce qui sort du
		# dépôt : un séparateur, « . » ou « .. ».
		if [[ ${ref} == "." || ${ref} == ".." || ${ref} == */* ]]; then
			die "${EX_USAGE}" "invalid snapshot reference: ${ref}"
		fi
	fi

	# Choisit SNAP_FAMILY : la partie demandée, sinon l'arbre où la référence
	# existe seule (refus 4 si elle existe des deux côtés).
	snap_pick_family "${ref}" "${part}" "${allow_both}" || true

	if [[ -z ${ref} || ${ref} == "latest" ]]; then
		local id
		id=$(snap_latest) || die "${EX_PREFLIGHT}" "no 'latest' snapshot in the ${SNAP_FAMILY} tree of ${DEST_REPO}."
		SNAP_ID=${id}
		return 0
	fi
	if snap_exists "${ref}"; then
		SNAP_ID=${ref}
		return 0
	fi
	local -a matches=()
	local id
	# Liste des identifiants de CET arbre : c'est snap_list (et non un `${list}`
	# local à une autre fonction — un remplacement trop large avait laissé ici
	# une variable jamais déclarée, et `set -u` tuait la résolution de préfixe).
	while IFS= read -r id; do
		[[ ${id} == "${ref}"* ]] && matches+=("${id}")
	done < <(snap_list)
	case ${#matches[@]} in
	0)
		# Dire où l'on a cherché, et si l'autre arbre le possède : sans cela, un
		# « not found » pour un snapshot qui existe (dans l'autre famille) est
		# un piège.
		local other="" fam=${SNAP_FAMILY}
		local -i here=0
		SNAP_FAMILY=system
		snap_ref_has "${ref}" && here=1
		SNAP_FAMILY=data
		snap_ref_has "${ref}" && here=2
		SNAP_FAMILY=${fam}
		case ${here} in
		1) [[ ${fam} == system ]] || other=" (it exists in the system tree: use --part system)" ;;
		2) [[ ${fam} == data ]] || other=" (it exists in the data tree: use --part data)" ;;
		*) ;;
		esac
		die "${EX_PREFLIGHT}" "snapshot not found: ${ref} (${fam} tree)${other}"
		;;
	1) SNAP_ID=${matches[0]} ;;
	*) die "${EX_USAGE}" "ambiguous prefix '${ref}' in the ${SNAP_FAMILY} tree: ${matches[*]}" ;;
	esac
	return 0
}

# Résolution normale : un snapshot d'une autre génération est refusé (il ne
# serait pas lu correctement).
snap_resolve() {
	_snap_resolve_core "${1:-latest}" "${2:-0}"
	snap_check_schema "$(snap_dir "${SNAP_ID}")"
}

# Résolution SANS contrôle de schéma : supprimer doit rester possible sur un
# snapshot qu'on ne sait plus lire (même raison que le listage).
snap_resolve_deletable() {
	_snap_resolve_core "${1:-latest}" "${2:-0}"
}

# Snapshot immédiatement précédent (pour --link-dest).
snap_previous() {
	local id=$1
	local -a all=()
	mapfile -t all < <(snap_list)
	local -a earlier=()
	local item
	for item in "${all[@]}"; do
		[[ ${item} < ${id} ]] && earlier+=("${item}")
	done
	((${#earlier[@]} > 0)) || return 1
	printf '%s\n' "${earlier[-1]}"
}

# Snapshot précédent utile pour --link-dest d'une famille donnée : le plus
# récent de L'ARBRE COURANT qui CONTIENT cette famille et dont le manifeste
# atteste un run abouti. L'appelant pose SNAP_FAMILY avant (chaque arbre porte
# sa propre partie) : une référence prise dans l'autre arbre n'existe pas sur le serveur
# et rsync recopierait tout. Sans cela, rsync reçoit un --link-dest inexistant,
# se contente d'une ligne « --link-dest arg does not exist » dans son journal et
# recopie tout — le deuxième run d'une même partie repaie l'intégralité du
# transfert.
snap_prev_with_part() {
	local id=$1 part=$2
	local -a all=() earlier=()
	mapfile -t all < <(snap_list)
	local item status parts
	for item in "${all[@]}"; do
		[[ ${item} < ${id} ]] || continue
		# La référence se choisit sur ce que le MANIFESTE déclare : un dossier de
		# partie peut exister sans que le snapshot soit allé au bout, et un
		# snapshot interrompu ne doit pas servir de --link-dest. Le manifeste est
		# en outre le seul document lisible des deux côtés sans monter le dépôt.
		parts=$(snap_manifest_get "${item}" PARTS 2>/dev/null) || parts=""
		[[ ,${parts}, == *",${part},"* ]] || continue
		status=$(snap_manifest_get "${item}" STATUS 2>/dev/null || true)
		case ${status} in
		success | success_warnings) earlier+=("${item}") ;;
		*) ;;
		esac
	done
	((${#earlier[@]} > 0)) || return 1
	printf '%s\n' "${earlier[-1]}"
}

# Partie présente dans l'arbre courant : chaque arbre n'en porte qu'une, celle
# qui porte son nom (system/ dans snapshots/system, data/ dans snapshots/data).
# meta/ n'est pas une partie : il accompagne toujours la famille, et n'est donc
# pas listé ici (cmd_list en affiche le volume à part).
snap_parts() {
	local id=$1
	repo_dir_exists "$(snap_rel "${id}")" || return 1
	repo_dir_exists "$(snap_rel "${id}")/${SNAP_FAMILY}" && printf '%s\n' "${SNAP_FAMILY}"
	return 0
}

# Manifeste d'un snapshot, une fois par processus et par (arbre, snapshot) : en
# ssh chaque lecture est un transfert, et une commande demande trois ou quatre
# clés du même fichier (statut, parties, avertissements). La clé porte la
# FAMILLE : deux arbres peuvent avoir le même identifiant et deux manifestes
# différents. Le cache ne garde que les lectures réussies — un manifeste écrit
# plus tard dans le même processus ne serait de toute façon pas relu.
declare -gA _SNAP_MANIFEST_TEXT=()
# Cache PAR FICHIER, en plus du cache texte : rempli par `_snap_manifest_load`,
# appelée sans substitution de commande. Une affectation faite dans un
# sous-shell (`text=$(_snap_manifest_text …)`) ne revient jamais au parent,
# donc un cache rempli depuis une substitution ne sert à rien — c'est le cas de
# toutes les lectures de manifeste, et le même fichier repartait en ssh quatre
# fois par snapshot.
declare -gA _SNAP_MANIFEST_FILE=()
# « latest » par arbre, quand un appelant a déjà rapatrié les manifestes.
declare -gA _SNAP_LATEST_CACHE=()
# Fichiers volatils CRÉÉS par le cache (à supprimer en fin de run). Les entrées
# du cache peuvent aussi pointer sur le dépôt lui-même (transport local) : les
# effacer avec le reste supprimait les manifestes du dépôt. Constaté au banc.
declare -ga _SNAP_MANIFEST_TMP=()

# Charge le manifeste dans un fichier volatil et le met en cache pour l'arbre
# courant. À appeler SANS substitution de commande (voir la note du cache).
_snap_manifest_load() { # $1=identifiant
	local id=$1
	local key="${SNAP_FAMILY}:${id}"
	local cached=${_SNAP_MANIFEST_FILE[${key}]:-}
	[[ -n ${cached} && -s ${cached} ]] && return 0
	local f
	f=$(mktemp) || return 1
	if ! repo_get "$(snap_rel "${id}")/manifest.env" "${f}" 2>/dev/null; then
		rm -f -- "${f}"
		return 1
	fi
	_SNAP_MANIFEST_FILE[${key}]=${f}
	_SNAP_MANIFEST_TMP+=("${f}")
	return 0
}

# Chemin local du manifeste déjà rapatrié (vide s'il ne l'est pas).
_snap_manifest_file() { # $1=identifiant
	local cached=${_SNAP_MANIFEST_FILE["${SNAP_FAMILY}:$1"]:-}
	[[ -n ${cached} && -s ${cached} ]] && printf '%s\n' "${cached}"
}

_snap_manifest_text() {
	local id=$1
	local key="${SNAP_FAMILY}:${id}"
	if [[ -n ${_SNAP_MANIFEST_TEXT[${key}]:-} ]]; then
		printf '%s\n' "${_SNAP_MANIFEST_TEXT[${key}]}"
		return 0
	fi
	if [[ -n ${_SNAP_MANIFEST_FILE[${key}]:-} && -s ${_SNAP_MANIFEST_FILE[${key}]} ]]; then
		cat -- "${_SNAP_MANIFEST_FILE[${key}]}"
		return 0
	fi
	local text
	text=$(repo_cat "$(snap_rel "${id}")/manifest.env") || return 1
	[[ -n ${text} ]] || return 1
	_SNAP_MANIFEST_TEXT[${key}]=${text}
	printf '%s\n' "${text}"
}

snap_manifest_get() {
	local id=$1 key=$2 text value
	text=$(_snap_manifest_text "${id}") || return 1
	value=$(printf '%s\n' "${text}" | sed -n "s/^${key}=//p" | head -n1)
	[[ -n ${value} ]] || return 1
	printf '%s\n' "${value}"
}

# Taille apparente (les blocs partagés ne sont comptés qu'une fois par appel).
snap_size_bytes() {
	local id=$1 bytes
	# mesuré côté serveur quand le transport est ssh : du sur un montage NFS
	# paie une requête par entrée, pour un nombre qui ne sert qu'à l'affichage.
	bytes=$(dest_size_bytes "$(snap_dir "${id}")") || return 1
	[[ ${bytes} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${bytes}"
}

# Écrit manifest.env + manifest.json dans le snapshot de l'arbre courant.
# Arguments nommés : id, status, parts, started, duration, rsync_log.
snap_write_manifest() {
	local id=$1 status=$2 parts=$3 started=$4 duration=$5 size_bytes=$6
	local files=${7:-0} checksums=${8:-no} warnings=${9:-} warning_codes=${10:-}
	local system_excludes=${11:-}
	local dir
	dir=$(snap_dir "${id}")
	# En transport ssh, tester « -d ${dir} » interrogerait le montage : c'est le
	# dépôt qui doit répondre. Les manifestes sont écrits en local (répertoire
	# volatil du run) puis déposés, comme les journaux.
	repo_dir_exists "$(snap_rel "${id}")" ||
		die "${EX_BACKUP}" "snapshot directory missing: $(dest_path "${dir}")"

	local stage
	stage=$(mktemp -d) || die "${EX_BACKUP}" "cannot create temporary directory"

	{
		cat <<EOF
SCHEMA=${BSNG_SCHEMA}
SNAPSHOT_ID=${id}
TOOL=${BSNG_APP}
VERSION=${BSNG_VERSION}
HOSTNAME=${HOST_RAW}
DESTINATION=${DEST_RAW}
STARTED_UTC=${started}
FINISHED_UTC=$(now_utc)
DURATION_S=${duration}
STATUS=${status}
PARTS=${parts}
SIZE_BYTES=${size_bytes}
FILES=${files}
CHECKSUMS=${checksums}
EOF
		if [[ -n ${warnings} ]]; then
			printf 'WARNINGS=%s\n' "${warnings}"
		fi
		if [[ -n ${warning_codes} ]]; then
			printf 'WARNING_CODES=%s\n' "${warning_codes}"
		fi
		if [[ -n ${system_excludes} ]]; then
			printf 'SYSTEM_EXCLUDES=%s\n' "${system_excludes}"
		fi
	} >"${stage}/manifest.env"

	local parts_json="" part
	local -a part_list=()
	read -r -a part_list <<<"${parts//,/ }"
	for part in "${part_list[@]}"; do
		if [[ -z ${parts_json} ]]; then
			parts_json="\"$(json_escape "${part}")\""
		else
			parts_json+=", \"$(json_escape "${part}")\""
		fi
	done
	local warning_fields=""
	if [[ -n ${warnings} ]]; then
		warning_fields+=",\n  \"warnings\": ${warnings}"
	fi
	if [[ -n ${warning_codes} ]]; then
		warning_fields+=",\n  \"warning_codes\": \"$(json_escape "${warning_codes}")\""
	fi
	cat >"${stage}/manifest.json" <<EOF
{
  "schema": ${BSNG_SCHEMA},
  "snapshot": "$(json_escape "${id}")",
  "tool": "$(json_escape "${BSNG_APP}")",
  "version": "$(json_escape "${BSNG_VERSION}")",
  "hostname": "$(json_escape "${HOST_RAW}")",
  "destination": "$(json_escape "${DEST_RAW}")",
  "started_utc": "$(json_escape "${started}")",
  "finished_utc": "$(now_utc)",
  "duration_s": ${duration},
  "status": "$(json_escape "${status}")",
  "parts": [${parts_json}],
  "size_bytes": ${size_bytes},
  "files": ${files},
  "checksums": "${checksums}"$(printf '%b' "${warning_fields}")
}
EOF

	# Les manifestes portent l'identité du run (statut, parties, codes) : avec
	# LOG_GROUP ils passent en 640 comme les journaux, sinon lire l'état d'un
	# snapshot exige sudo alors que son journal est lisible — incohérence inutile.
	# repo_put applique mode et groupe des deux côtés (copie locale ou rsync root).
	local mode=600
	[[ -n ${CFG[LOG_GROUP]:-} ]] && mode=640
	local rc=0 nom
	for nom in manifest.env manifest.json; do
		repo_put "${stage}/${nom}" "$(snap_rel "${id}")/${nom}" "${mode}" || rc=$?
	done
	rm -rf -- "${stage}"
	((rc == 0)) || die "${EX_BACKUP}" "manifest not written to $(dest_path "${dir}")"
	return 0
}

# Met à jour le lien latest de façon atomique.
# Droits du snapshot, posés DÈS SA CRÉATION. Un run interrompu laissait sinon
# un répertoire en 2700 root:root que personne ne pouvait inspecter — ni les
# journaux, ni la raison de l'arrêt. Journaux partagés, tout de suite : c'est la
# même règle qu'en fin de run, appliquée avant le risque.
#
# `meta/` n'est PAS traité ici : il n'existe pas encore à ce moment-là (il est
# écrit après le transfert), et sa règle est « fermé » — c'est snap_close_meta.
# Le CONTENU (`system/`, `data/`) n'est pas touché non plus : sa racine porte le
# mode de la source par construction (`rsync -a src/ dest/` réécrit le mode de
# `dest` avec celui de `src`) et c'est ce que la restauration doit rendre — un
# `/` restauré en 2700 au lieu de 555 ne serait pas utilisable. La porte d'un
# snapshot, c'est `${dir}` lui-même : 700 sans LOG_GROUP, 2750 avec.
snap_fix_modes() {
	local dir=$1 mode
	[[ -d ${dir} ]] || return 0
	if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
		mode=2750
	else
		mode=700
	fi
	chmod_exact "${mode}" "${dir}" || true
	if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
		log_share "${dir}"
	fi
	[[ -d ${dir}/logs ]] || return 0
	chmod_exact "${mode}" "${dir}/logs" || true
	[[ -n ${CFG[LOG_GROUP]:-} ]] && log_share "${dir}/logs"
	return 0
}

# Ferme le dossier meta/ d'un snapshot : 700 root:root, dans les deux
# transports. Les relevés qu'il porte (crontabs, environnements de shell, listes
# de paquets, root.conf) décrivent la machine attaquable ; les fichiers sont déjà
# en 600, et le dossier ne laisse au groupe ni la lecture ni même les NOMS. Pas
# de setgid ni de groupe des journaux : sous un dossier fermé, le setgid ne
# ferait qu'étiqueter des fichiers que root seul lira, et il rendait le
# propriétaire dépendant du transport (mesuré sur le NAS : meta/ root:root,
# meta/cron root:logbkp). Appelé APRÈS la livraison — le dossier n'existe pas
# quand snap_fix_modes passe — et par les helpers du dépôt, donc identique en
# local et en ssh.
snap_close_meta() {
	local id=$1
	repo_mkdir "$(snap_rel "${id}")/meta" 700 closed || true
	return 0
}

# Deux documents écrits DANS le snapshot, à côté de son manifeste, pour qu'un
# arbre de sauvegarde se lise et se remonte sans la machine qui l'a produit :
#
#   RESTORE.md      mode d'emploi, rendu depuis le gabarit LIVRÉ
#   RESTORE-fr.md   (share/templates/) — une seule source par langue, sinon il
#                   dérive du comportement réel de `restore` sans que personne
#                   ne s'en aperçoive. Remplaçable mot pour mot sans l'outil.
#                   La paire suit la règle des README : anglais par défaut,
#                   français à côté, chacun renvoyant à l'autre.
#   run-config.env  la configuration RÉSOLUE du run (défauts compris), en liste
#                   blanche : les clés qui expliquent le snapshot sont recopiées,
#                   les autres (DESTINATION, SSH_*, EMAIL, AGE_KEY…) partent en
#                   `<set>`. C'est un relevé, rien ne le relit.
#
# Écrit par les helpers du dépôt, donc identique en local et en ssh ; un échec
# n'est qu'un avertissement — un document manquant ne défait pas un snapshot.
snap_write_docs() {
	local id=$1 fam=$2 status=$3 size=$4 files=$5 checksums=$6 started=$7
	local stage tpl doc nom rc=0
	local -a rendered=()
	stage=$(mktemp -d) || return 1
	# --- run-config.env ------------------------------------------------------
	{
		printf '# Settings that produced this snapshot — a RECORD, nothing reads it back.\n'
		printf '# snapshot %s · family %s · %s %s\n' "${id}" "${fam}" "${BSNG_APP}" "${BSNG_VERSION}"
		printf '# A key written as <set> is deliberately not recorded: it names\n'
		printf '# infrastructure or a credential (destination, ssh target, mail, cloud).\n'
		local key
		while IFS= read -r key; do
			[[ -n ${key} ]] || continue
			if config_key_recorded "${key}"; then
				printf '%s=%s\n' "${key}" "${CFG[${key}]:-}"
			elif [[ -n ${CFG[${key}]:-} ]]; then
				printf '%s=<set>\n' "${key}"
			else
				printf '%s=\n' "${key}"
			fi
		done < <(config_known_keys)
	} >"${stage}/run-config.env" && rendered+=(run-config.env)
	# --- les deux modes d'emploi, rendus depuis les gabarits LIVRÉS ----------
	# Un gabarit manquant n'empêche pas l'autre : un snapshot avec le document
	# anglais seul vaut mieux qu'un snapshot sans document.
	for nom in RESTORE.md RESTORE-fr.md; do
		tpl=${BSNG_SHARE_DIR:-}/${nom}
		if [[ ! -r ${tpl} ]]; then
			log_warn_row "snapshot docs" "missing: ${tpl} (${nom} left out of the snapshot)"
			continue
		fi
		doc=$(cat -- "${tpl}") || continue
		doc=${doc//@@SNAPSHOT@@/${id}}
		doc=${doc//@@HOST@@/${HOST_RAW}}
		doc=${doc//@@PARTS@@/${fam}}
		doc=${doc//@@STATUS@@/${status}}
		doc=${doc//@@TOOL@@/${BSNG_APP}}
		doc=${doc//@@VERSION@@/${BSNG_VERSION}}
		doc=${doc//@@RECORDED@@/$(now_local)}
		doc=${doc//@@STARTED@@/${started}}
		doc=${doc//@@SIZE@@/$(fmt_bytes "${size}")}
		doc=${doc//@@FILES@@/$(plural "${files}" file)}
		doc=${doc//@@CHECKSUMS@@/${checksums}}
		doc=${doc//@@DATA_ROOT@@/${CFG[DATA_ROOT]:-?}}
		# Deux blocs de gabarit qui ne concernent qu'un mode : `user-only` est
		# rendu en --user, `system-only` disparaît. Retirés côté shell, pas par
		# substitution (le texte est dans le gabarit, une fois par langue — une
		# phrase écrite ici serait à traduire deux fois).
		local um=0
		if user_mode_on; then
			um=1
		fi
		doc=$(printf '%s\n' "${doc}" | awk -v um="${um}" '
			/<!-- user-only -->/    { u=1; next }
			/<!-- \/user-only -->/  { u=0; next }
			/<!-- system-only -->/   { s=1; next }
			/<!-- \/system-only -->/ { s=0; next }
			{ if ((um && s) || (!um && u)) next; print }
		')
		printf '%s\n' "${doc}" >"${stage}/${nom}" && rendered+=("${nom}")
	done
	# RESTORE*.md en 600 comme le manifeste (640 avec LOG_GROUP, par repo_put) ;
	# run-config.env de même — sa liste blanche fait qu'il ne porte aucun secret.
	for nom in "${rendered[@]}"; do
		repo_put "${stage}/${nom}" "$(snap_rel "${id}")/${nom}" 600 || rc=1
	done
	rm -rf -- "${stage}"
	((rc == 0)) || log_warn_row "snapshot docs" "snapshot documents not written for ${id} (${fam})"
	return 0
}


snap_set_latest() {
	repo_set_latest "$1" || true
}

# Santé d'un snapshot, en TROIS états — un booléen ne suffit pas.
#
#   ok      : le manifeste dit success / success_warnings
#   failed  : le manifeste dit autre chose (aborted, incomplete…) → élagable
#   unknown : le manifeste n'a pas pu ÊTRE LU (droits, NFS, fichier absent)
#
# Confondre « unknown » et « failed » fait supprimer un snapshot sain par une
# erreur de lecture passagère : prune tourne au minuteur, personne ne regarde, et
# le snapshot disparaît. Un inconnu se GARDE.
snap_health() {
	local id=$1 status
	if ! status=$(snap_manifest_get "${id}" STATUS 2>/dev/null); then
		printf 'unknown\n'
		return 0
	fi
	case ${status} in
	success | success_warnings) printf 'ok\n' ;;
	"") printf 'unknown\n' ;;
	*) printf 'failed\n' ;;
	esac
	return 0
}

snap_is_healthy() { [[ $(snap_health "$1") == ok ]]; }

# --- rétention -------------------------------------------------------------
# Calcule la liste des snapshots sains à conserver, du plus récent au plus ancien.
# Union de : les KEEP_LAST plus récents, un par jour (KEEP_DAILY), un par
# semaine ISO (KEEP_WEEKLY), un par mois (KEEP_MONTHLY). Seuls les snapshots
# sains (success, success_warnings) sont pris en compte.
snap_keep_set() {
	local -i keep_last=${1:-3} keep_daily=${2:-7} keep_weekly=${3:-4} keep_monthly=${4:-6}
	# 5e argument : fichier de la liste ordonnée. prune le calcule UNE fois et le
	# passe aux deux fonctions — deux listings successifs laissaient un snapshot
	# qui finissait entre les deux passer de « à garder » à « à supprimer ».
	local listfile=${5:-}
	local -a all=()
	if [[ -n ${listfile} ]]; then
		mapfile -t all <"${listfile}"
	else
		mapfile -t all < <(snap_order_newest_first)
	fi
	local -a healthy=()
	local id health
	# SNAP_UNKNOWN est lu par prune pour avertir : il liste les snapshots dont le
	# manifeste est illisible, gardés par prudence.
	SNAP_UNKNOWN=()
	for id in "${all[@]}"; do
		health=${health:-}
		health=$(snap_health "${id}")
		case ${health} in
		ok) healthy+=("${id}") ;;
		unknown)
			healthy+=("${id}")
			SNAP_UNKNOWN+=("${id}")
			;;
		*) ;; # failed : ni gardé pour la rétention, ni protégé — il part
		esac
	done
	local -a keep=()
	local day week month
	local -i i=0
	local -A seen_day=() seen_week=() seen_month=()

	for id in "${healthy[@]}"; do
		keep+=("${id}")
		i=$((i + 1))
		if ((i >= keep_last)); then
			break
		fi
	done

	local -i n_day=0 n_week=0 n_month=0
	for id in "${healthy[@]}"; do
		day=$(snap_day "${id}")
		week=$(iso_week "${day}")
		month=$(snap_month "${id}")

		if ((n_day < keep_daily)) && [[ -z ${seen_day[${day}]:-} ]]; then
			seen_day[${day}]=1
			keep+=("${id}")
			n_day=$((n_day + 1))
		fi
		if ((n_week < keep_weekly)) && [[ -z ${seen_week[${week}]:-} ]]; then
			seen_week[${week}]=1
			keep+=("${id}")
			n_week=$((n_week + 1))
		fi
		if ((n_month < keep_monthly)) && [[ -z ${seen_month[${month}]:-} ]]; then
			seen_month[${month}]=1
			keep+=("${id}")
			n_month=$((n_month + 1))
		fi
	done

	# Un manifeste ILLISIBLE ne se date pas : le snapshot peut alors se retrouver
	# en fin d'ordre, sortir de KEEP_LAST et être élagué — pendant que prune
	# annonce « kept, never pruned ». Le protéger par position ne suffit pas : on
	# l'ajoute nommément, quel que soit son rang.
	if ((${#SNAP_UNKNOWN[@]} > 0)); then
		keep+=("${SNAP_UNKNOWN[@]}")
	fi

	printf '%s\n' "${keep[@]}" | awk 'NF' | sort -u
}

# Snapshots à supprimer : tous ceux qui ne sont pas dans le plan de rétention.
snap_prune_plan() {
	local -i keep_last=${1:-3} keep_daily=${2:-7} keep_weekly=${3:-4} keep_monthly=${4:-6}
	local listfile=${5:-}
	local -a keep=() all=()
	mapfile -t keep < <(snap_keep_set "${keep_last}" "${keep_daily}" "${keep_weekly}" "${keep_monthly}" "${listfile}")
	if [[ -n ${listfile} ]]; then
		mapfile -t all <"${listfile}"
	else
		mapfile -t all < <(snap_order_newest_first)
	fi
	local id
	for id in "${all[@]}"; do
		in_array "${id}" "${keep[@]}" || printf '%s\n' "${id}"
	done
}
