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
_verify_covered_bytes() { # $1=identifiant
	local id=$1
	local sumf paths listing
	sumf=$(mktemp) || return 1
	paths=$(mktemp) || {
		rm -f -- "${sumf}"
		return 1
	}
	if ! repo_get "$(snap_rel "${id}")/checksums.sha256" "${sumf}" 2>/dev/null; then
		rm -f -- "${sumf}" "${paths}"
		return 1
	fi
	# « <empreinte>  <chemin> » : on ne garde que les chemins. Le listing borné ne
	# rend QUE ceux-là, donc la somme de leurs tailles EST la couverture — plus
	# de jointure avec la liste complète de l'arbre, qui coûtait plusieurs
	# secondes pour deux mille fichiers empreints sur six cent mille.
	sed -n 's/^[0-9a-f]\{8,\}  //p' "${sumf}" >"${paths}"
	listing=$(repo_list_files_sel "$(snap_rel "${id}")" "${paths}" 2>/dev/null) || listing=""
	rm -f -- "${sumf}" "${paths}"
	[[ -n ${listing} ]] || return 1
	printf '%s\n' "${listing}" |
		awk -F'\t' '$1 ~ /^[0-9]+$/ { s += $1 } END { printf "%d\n", s + 0 }'
}

# verify — les DEUX arbres par défaut.
#
# Vérifier ne modifie rien : exiger un choix alors que la réponse ne coûte qu'une
# lecture serait une gêne sans contrepartie. --part restreint à un arbre ; sans
# --part, on vérifie tout ce que ce snapshot contient, et un identifiant absent
# d'un arbre n'est pas une erreur — un run '--only data' n'a pas d'arbre system.
# Posé pendant `--snapshot all` : un snapshot sans empreintes y est signalé en
# une ligne et sauté, au lieu du refus net qui arrête le run.
BSNG_VERIFY_ALL=0

# Rapatriement + identité, exécutés sous la ligne d'avancement. Le cache
# d'identité et le préremplissage des manifestes, eux, se posent dans le shell
# appelant : une affectation faite ici mourrait avec le sous-shell.
_verify_prepare() { # $1=répertoire de la copie (vide : transport local)
	local meta=$1
	if [[ -n ${meta} ]]; then
		repo_prefetch_meta "${meta}" || true
		if [[ -s ${meta}/.backupsystem/identity.json ]]; then
			_DEST_IDENTITY_CACHE=${meta}/.backupsystem/identity.json
		fi
	fi
	dest_verify_identity
}

# Ne garde que les lignes « <taille><TAB><chemin> » d'un listing : un assistant
# qui ne connaît pas l'action demandée répond son mode d'emploi, et ces lignes
# partaient telles quelles dans `--files-from` — rsync cherchait alors un
# fichier nommé « manifest.env418 titre… ».
_verify_valid_listing() {
	awk -F'\t' 'NF == 2 && $1 ~ /^[0-9]+$/ { print }'
}

# Appel de l'assistant d'empreintes, ses deux flux dans un même fichier : le
# rapport en a besoin (CHECKED/COVERED/FAILED) et les erreurs expliquent un
# refus. Passé par la ligne d'avancement — le hachage côté serveur prend des
# secondes, et rien ne l'annonçait.
_verify_helper_capture() { # $1=fichier $2=chemin distant
	local f=$1 path=$2
	# --sample N borne le contrôle, et l'assistant a une action pour ça : sans
	# elle, le client demandait N empreintes et l'assistant en relisait la
	# totalité en annonçant « all recorded files ».
	if [[ -n ${OPT_SAMPLE_ARG:-} && ${OPT_SAMPLE_ARG} != "0" ]]; then
		dest_verify_helper sample-check "${path}" --sample "${OPT_SAMPLE_ARG}" >"${f}" 2>&1
		return
	fi
	dest_verify_helper check "${path}" >"${f}" 2>&1
}

# Pré-remplit le cache de manifestes depuis une copie (ou le dépôt local).
# Ce que `_snap_manifest_load` aurait cherché session par session est déjà là.
_verify_prefill_manifests() { # $1=copie rapatriée (vide : rien à préremplir)
	# Uniquement depuis la COPIE : en transport local, les chemins préremplis
	# seraient ceux du dépôt, et le nettoyage de fin de run les supprimerait.
	[[ -n ${1:-} ]] || return 0
	local root=$1/${HOST_SAFE}
	local fam mf id pairs
	for fam in "${SNAP_FAMILIES[@]}"; do
		pairs=""
		for mf in "${root}"/snapshots/"${fam}"/*/manifest.env; do
			[[ -f ${mf} ]] || continue
			[[ -L ${mf%/manifest.env} ]] && continue
			id=$(basename -- "$(dirname -- "${mf}")")
			_SNAP_MANIFEST_FILE["${fam}:${id}"]=${mf}
			pairs+="$(sed -n 's/^STARTED_UTC=//p' "${mf}" | head -n1)"$'\t'"${id}"$'\n'
		done
		# `latest` : le lien de la copie, sinon le plus récent par STARTED_UTC —
		# exactement ce que rendrait le repli de `snap_latest`, mais sans ssh.
		local latest="" target=""
		if [[ -L ${root}/snapshots/${fam}/latest ]]; then
			target=$(readlink -- "${root}/snapshots/${fam}/latest") || target=""
			[[ -n ${target} ]] && latest=$(basename -- "${target}")
		fi
		if [[ -z ${latest} && -n ${pairs} ]]; then
			latest=$(printf '%s' "${pairs}" | sort -r | head -1 | cut -f2)
		fi
		# `||` et non `&&` : quand une famille n'a aucun snapshot (dépôt mono-arbre,
		# cas normal après « backup --only system »), `[[ -n "" ]]` rend 1, et comme
		# c'était la dernière commande de la boucle, `set -e` tuait verify :
		# « unexpected failure (code 1) » au lieu de vérifier l'arbre présent.
		[[ -z ${latest} ]] || _SNAP_LATEST_CACHE["${fam}"]=${latest}
	done
	return 0
}

# Titre de fin : le pendant du titre de début, comme en sauvegarde et en
# restauration. Un run qui annonce « start » dit où il s'arrête, même s'il
# n'a rien eu à vérifier.
_verify_end_title() {
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return 0
}

cmd_verify() {
	# Même cadre que backup et restore : deux horodatages, et la durée du run se
	# lit sans calcul. Le titre passe avant toute attente, y compris le premier
	# rapatriement.
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank

	# Le contexte doit être posé AVANT la boucle : sans lui, SNAP_ROOT est vide
	# et chaque arbre paraît absent — la vérification répondrait « rien à faire »
	# sur un dépôt plein.
	ctx_load
	# Un seul rapatriement pour tout ce que la vérification va lire : l'identité
	# et un manifeste par snapshot. Sans lui, chaque lecture de clé ouvrait sa
	# propre session ssh (statut, parties, fichiers) et le même manifeste
	# repartait quatre fois pour un seul snapshot.
	local meta_root=""
	if dest_is_remote; then
		meta_root=$(mktemp -d) || die "${EX_FAIL}" "cannot create a temporary directory"
	fi
	# Rapatriement et vérification d'identité sous une MÊME ligne d'avancement :
	# les deux ouvrent une session ssh, et les laisser muettes faisait attendre
	# sans savoir quoi avant le premier en-tête d'arbre.
	local rc0=0
	UI_SPIN_BYTES=0
	ui_run_with_spinner "reading the repository" _verify_prepare "${meta_root}" || rc0=$?
	UI_SPIN_BYTES=1
	if ((rc0 != 0)); then
		if [[ -n ${meta_root} ]]; then rm -rf -- "${meta_root}"; fi
		_verify_end_title
		exit "${rc0}"
	fi
	# Le préremplissage lit les fichiers de la copie : il doit tourner dans CE
	# shell, pas dans le sous-shell de la ligne d'avancement.
	_verify_prefill_manifests "${meta_root}"
	VERIFY_META_ROOT=${meta_root}
	need_cmd sha256sum
	local -a fams=()
	case ${OPT_PART:-} in
	system | data) fams=("${OPT_PART}") ;;
	all | "") fams=(system data) ;;
	*) die "${EX_USAGE}" "unknown part: ${OPT_PART}" ;;
	esac
	local -i rc=0 seen=0
	local fam
	# `--snapshot all` : la question n'est plus « ce snapshot » mais « l'ensemble
	# du dépôt tient-il debout » — après une alerte, un doute sur le disque, ou
	# une restauration. Le parcours est restreint par --part comme le reste.
	if [[ ${OPT_SNAPSHOT:-} == "all" ]]; then
		_verify_all "${fams[@]}"
		return $?
	fi
	for fam in "${fams[@]}"; do
		SNAP_FAMILY=${fam}
		if ! snap_ref_has "${OPT_SNAPSHOT}"; then
			if ((${#fams[@]} == 1)); then
				die "${EX_PREFLIGHT}" "snapshot ${OPT_SNAPSHOT} has no ${fam} tree"
			fi
			continue
		fi
		seen=$((seen + 1))
		# Une ligne vide entre les arbres : chaque bloc se lit séparément, et le
		# passage de system à data ne se devine plus à un simple en-tête.
		if ((seen > 1)); then ui_blank; fi
		log_info "family: ${fam}"
		# Chrono : la résolution et la lecture de l'arbre ne disent rien pendant
		# qu'elles travaillent (plusieurs sessions vers le dépôt), et la console
		# restait muette après l'en-tête de famille.
		ui_ticker_start "reading (${fam} tree)"
		_verify_tree || rc=$?
		ui_ticker_stop
	done
	# Aucune famille ne porte cette référence : c'est un snapshot inconnu, pas
	# « rien à vérifier ».
	if ((seen == 0)); then
		die "${EX_PREFLIGHT}" "snapshot not found: ${OPT_SNAPSHOT:-latest} (neither system nor data tree)"
	fi
	if ((${#_SNAP_MANIFEST_TMP[@]})); then rm -f -- "${_SNAP_MANIFEST_TMP[@]}"; fi
	if [[ -n ${meta_root} ]]; then rm -rf -- "${meta_root}"; fi
	# Même promesse que pour `--snapshot all` : sous --quiet, une ligne.
	if ((rc == 0)); then
		log_conclusion "verify ${OPT_SNAPSHOT:-latest} (${OPT_PARTS:-all}): verified"
	else
		log_conclusion "verify ${OPT_SNAPSHOT:-latest} (${OPT_PARTS:-all}): FAILED (code ${rc})"
	fi
	_verify_end_title
	# Code de sortie par `exit`, pas par `return` : le piège ERR du point
	# d'entrée prenait un `return 4` (ou 10) pour un échec imprévu et ajoutait
	# « unexpected failure (code 4, line …): return "${rc}" » sous le verdict
	# déjà rendu. Les codes 4 et 10 sont documentés, donc ils sortent.
	if ((rc != 0)); then
		exit "${rc}"
	fi
	return "${EX_OK}"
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
	ui_ticker_start "verifying ${SNAP_ID}"
	_verify_snapshot "${SNAP_ID}"
	ui_ticker_stop
}

# Parcours complet : tous les snapshots des arbres demandés, du plus récent au
# plus ancien.
#
# Un snapshot sans empreintes est REFUSÉ par le contrôle d'intégrité (code 4).
# Dans un parcours complet, ce refus ne doit pas interrompre les suivants :
# sinon le premier snapshot antérieur à `--checksums` rendrait la commande
# inutilisable sur un dépôt qui a de l'histoire. Il est donc compté à part,
# nommé, et ne fait pas échouer le run — un vrai échec, lui, le fait (code 10).
_verify_all() { # $@=arbres
	local -a fams=("$@")
	local -i n_ok=0 n_ko=0 n_skip=0 n_err=0 seen=0 rc=0
	local -i t0=${SECONDS}
	local fam id
	local -a json_parts=()
	BSNG_VERIFY_ALL=1
	for fam in "${fams[@]}"; do
		SNAP_FAMILY=${fam}
		OPT_PART=${fam}
		OPT_PART_SET=1
		local -a ids=()
		mapfile -t ids < <(snap_order_newest_first)
		if ((${#ids[@]} > 0)); then
			if ((seen > 0)); then ui_blank; fi
			log_info "family: ${fam}"
		fi
		for id in "${ids[@]}"; do
			[[ -n ${id} ]] || continue
			seen=$((seen + 1))
			rc=0
			if ((${OPT_JSON:-0} != 0)); then
				# Un rapport par snapshot, rassemblé ensuite : les imprimer
				# directement ferait plusieurs documents JSON à la suite, donc
				# aucun document lisible par un outil.
				local part_file
				part_file=$(mktemp) || die "${EX_FAIL}" "cannot create a temporary file"
				ui_ticker_start "verifying ${id}"
				( _verify_snapshot "${id}" ) >"${part_file}" || rc=$?
				ui_ticker_stop
				if [[ -s ${part_file} ]]; then
					json_parts+=("$(cat -- "${part_file}")")
				else
					# Le contrôle s'est arrêté avant son rapport (refus préflight) :
					# on rend l'entrée quand même, avec son code.
					json_parts+=("$(printf '{"snapshot":"%s","family":"%s","ok":false,"exit_code":%d}' \
						"$(json_escape "${id}")" "$(json_escape "${fam}")" "${rc}")")
				fi
				rm -f -- "${part_file}"
			else
				ui_ticker_start "verifying ${id}"
				( _verify_snapshot "${id}" ) || rc=$?
				ui_ticker_stop
			fi
			case ${rc} in
			"${EX_OK}") n_ok=$((n_ok + 1)) ;;
			"${EX_VERIFY}") n_ko=$((n_ko + 1)) ;;
			"${EX_PREFLIGHT}") n_skip=$((n_skip + 1)) ;;
			*) n_err=$((n_err + 1)) ;;
			esac
		done
	done

	if ((seen == 0)); then
		ui_info "no snapshot in ${SNAP_ROOT} (system, data)"
		_verify_end_title
		return "${EX_OK}"
	fi

	local -i dur=$((SECONDS - t0))
	((dur >= 0)) || dur=0

	if ((${OPT_JSON:-0} != 0)); then
		printf '{"snapshots":['
		local first=1 blob
		for blob in "${json_parts[@]}"; do
			((first == 1)) || printf ','
			first=0
			printf '%s' "${blob}"
		done
		printf '],"count":%d,"verified":%d,"failed":%d,"skipped":%d,"errors":%d}\n' \
			"${seen}" "${n_ok}" "${n_ko}" "${n_skip}" "${n_err}"
	else
		# Le bilan se détache des blocs : c'est le résumé du run, pas la fin du
		# dernier snapshot.
		ui_blank
		local bits=""
		((n_ok > 0)) && bits+="${n_ok} verified"
		((n_ko > 0)) && bits+="${bits:+, }${n_ko} failed"
		((n_err > 0)) && bits+="${bits:+, }${n_err} error(s)"
		((n_skip > 0)) && bits+="${bits:+, }${n_skip} skipped"
		if ((n_skip > 0)); then
			log_warn_row "not checked" "$(plural "${n_skip}" snapshot) without checksums — 'backup --checksums', or 'verify --health' to read them"
		fi
		if ((n_ko > 0 || n_err > 0)); then
			log_err_row "verify all" "$(plural "${seen}" snapshot) · ${bits} · $(fmt_duration "${dur}")"
		else
			log_ok_row "verify all" "$(plural "${seen}" snapshot) · ${bits} · $(fmt_duration "${dur}")"
		fi
	fi

	# Code de sortie par `exit`, pas par `return` : le trap ERR du point d'entrée
	# prend un retour non nul pour une panne imprévue (« unexpected failure ») et
	# masque le code 10 attendu. `die` sort, lui aussi — c'est le chemin normal.
	if ((${#_SNAP_MANIFEST_TMP[@]})); then rm -f -- "${_SNAP_MANIFEST_TMP[@]}"; fi
	# Titre de fin POSÉ ICI : `_verify_all` sort par `return` (succès) ou `exit`
	# (échec), donc celui de `cmd_verify` ne serait jamais atteint — le parcours
	# `--snapshot all` finissait sur le bilan, sans cadre.
	_verify_end_title
	# Une ligne de conclusion, y compris sous --quiet : c'est la SEULE chose qu'un
	# minuteur garde, et `verify --quiet` n'imprimait rien du tout — « a tourné »
	# et « n'a rien fait » se lisaient pareil dans journalctl.
	log_conclusion "verify: $(plural "${seen:-0}" snapshot) · $(plural "${n_ok:-0}" verified) · ${n_ko:-0} failed · ${n_err:-0} error(s) · ${n_skip:-0} skipped · $(fmt_duration "$((SECONDS - ${run_started:-SECONDS}))")"
	((n_ko == 0 && n_err == 0)) && return "${EX_OK}"
	exit "${EX_VERIFY}"
}

# Vérification d'UN snapshot (identifiant donné), arbre dans SNAP_FAMILY.
# Séparée de la résolution pour que `--snapshot all` boucle sur des identifiants
# déjà connus sans repasser par une recherche qui, elle, refuserait « all ».
_verify_snapshot() { # $1=identifiant
	local id=$1
	local dir
	dir=$(snap_dir "${id}")

	local -a problems=()
	local -i failed=0 checked=0
	# Compteurs du contrôle de lisibilité : l'échantillon demandé n'est pas
	# toujours l'échantillon lu, et il faut pouvoir dire pourquoi.
	local -i asked=0 capped=0
	# --sample sur des empreintes COMPLÈTES : le total d'avant tirage et un
	# drapeau, pour ne pas annoncer « all recorded files » après n'en avoir lu
	# que 200.
	local -i sampled=0 sum_total=0
	# Volume couvert, rendu par l'assistant du serveur (0 = pas de valeur) :
	# il lit déjà les fichiers, le calculer là-bas évite deux sessions.
	local -i verified_bytes=0

	# --- 1. structure ------------------------------------------------------
	# Le manifeste est rapatrié UNE fois et lu sur disque. Chaque clé lue par
	# `snap_manifest_get` ouvrait sa propre session ssh : cinq par snapshot pour
	# le seul bloc de structure (statut, parties, fichiers, taille, codes
	# d'avertissement) — mesuré, huit sessions par snapshot en tout.
	local status parts files size_bytes
	local man_have=0
	local man_text
	# `_snap_manifest_text` et non un `repo_get` à part : le texte est déjà en
	# cache quand la résolution a lu le manifeste, et il y reste pour les
	# lectures suivantes (le mode d'empreintes du rapport). Sans cela, le même
	# fichier était rapatrié trois ou quatre fois par snapshot.
	_snap_manifest_load "${id}" || true
	man_text=$(_snap_manifest_text "${id}") || man_text=""
	if [[ -n ${man_text} ]]; then
		man_have=1
		local man
		man=$(mktemp) || die "${EX_FAIL}" "cannot create a temporary file"
		printf '%s\n' "${man_text}" >"${man}"
		status=$(sed -n 's/^STATUS=//p' "${man}" | head -n1) || status=""
		parts=$(sed -n 's/^PARTS=//p' "${man}" | head -n1) || parts=""
		files=$(sed -n 's/^FILES=//p' "${man}" | head -n1) || files=""
		size_bytes=$(sed -n 's/^SIZE_BYTES=//p' "${man}" | head -n1) || size_bytes=""
		rm -f -- "${man}"
	else
		status="absent"
		parts=""
		files="0"
		size_bytes=""
	fi
	[[ -n ${status} ]] || status="absent"
	[[ -n ${files} ]] || files="0"

	if ((man_have == 0)); then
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
		elif [[ -s ${sumfile} ]]; then
			# -s : un fichier d'empreintes vide ne permet rien de comparer.
			use_checksums=1
		fi
		if ((use_checksums == 0)); then
			if ((BSNG_VERIFY_ALL != 0)); then
				# Parcours complet : le refus est justifié, mais il ne doit pas
				# arrêter le dépôt entier au premier snapshot antérieur aux
				# empreintes. Une ligne, et on passe au suivant.
				log_warn_row "checksums" "snapshot ${id} (${SNAP_FAMILY}): no checksums, skipped"
				return "${EX_PREFLIGHT}"
			fi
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
		# La liste n'est tirée QUE pour le contrôle de lisibilité : le contrôle
		# d'intégrité passe par l'assistant et n'a aucun besoin d'énumérer
		# l'arbre (le faire auparavant échouait d'ailleurs sous l'identité ssh,
		# qui ne traverse pas un dossier de snapshot en 700 root).
		local listing=""
		local -i sample=${OPT_SAMPLE_ARG:-100}
		((sample > 0)) || sample=100
		local -i cap_file=8388608 cap_total=33554432 pulled=0 total=0
		asked=${sample}
		local picked
		picked=$(mktemp)
		if ((use_checksums != 0)); then
			# Le contrôle tourne SUR le serveur : lecture de son disque, rien sur le
			# réseau, et couverture complète — pas un échantillon rapatrié.
			if ! repo_file_exists "$(snap_rel "${id}")/checksums.sha256"; then
				die "${EX_PREFLIGHT}" "snapshot ${id} has no checksums: its integrity cannot be verified (backup --checksums)."
			fi
			local hout hrc=0 hfile
			hfile=$(mktemp) || die "${EX_FAIL}" "cannot create a temporary file"
			UI_SPIN_BYTES=0
			ui_run_with_spinner "checksums (${SNAP_FAMILY})" \
				_verify_helper_capture "${hfile}" "$(dest_path "${dir}")" || hrc=$?
			UI_SPIN_BYTES=1
			hout=$(cat -- "${hfile}" 2>/dev/null) || hout=""
			rm -f -- "${hfile}"
			checked=$(printf '%s\n' "${hout}" | sed -n 's/^CHECKED=//p' | head -1)
			# Échantillon demandé : l'assistant a fait le tirage sur SON disque et
			# dit le total d'avant tirage. Sans ces deux lignes, le rapport
			# annonçait « 1 (all recorded files) » — un mensonge de comptage.
			if [[ -n ${OPT_SAMPLE_ARG:-} && ${OPT_SAMPLE_ARG} != "0" ]]; then
				sampled=1
				sum_total=$(printf '%s\n' "${hout}" | sed -n 's/^TOTAL=//p' | head -1)
				[[ ${sum_total} =~ ^[0-9]+$ ]] || sum_total=${checked}
			fi
			[[ ${checked} =~ ^[0-9]+$ ]] || checked=0
			verified_bytes=$(printf '%s\n' "${hout}" | sed -n 's/^COVERED=//p' | head -1)
			[[ ${verified_bytes} =~ ^[0-9]+$ ]] || verified_bytes=0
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
			# sans empreintes : on rapatrie un échantillon et on le lit.
			# Le tirage se fait DANS l'assistant (root) : l'utilisateur ssh ne
			# peut pas parcourir les arbres, et un listing complet rapatrié
			# coûtait 600 000 lignes pour cent fichiers lus.
			#
			# Ce qui revient est VÉRIFIÉ avant d'être donné à rsync : un
			# assistant plus ancien ne connaît pas l'action `sample` et répond
			# son mode d'emploi, qui partait tel quel dans `--files-from` — on
			# voyait rsync chercher un fichier nommé « manifest.env418 titre… ».
			# Tirage côté serveur par l'assistant (root) : l'utilisateur ssh ne
			# peut pas parcourir un snapshot (dossier en 700 root), et lister les 600 000
			# entrées de l'arbre pour en garder cent transférait des mégaoctets.
			# L'assistant préfère `checksums.sha256` quand il existe : cent `stat`
			# au lieu d'un parcours de tout l'arbre.
			local listing=""
			listing=$(dest_verify_helper sample "$(dest_path "${dir}")" --sample 400 2>/dev/null) || listing=""
			listing=$(printf '%s\n' "${listing}" | _verify_valid_listing) || listing=""
			if [[ -z ${listing} ]]; then
				# Assistant plus ancien (pas d'action `sample`) : repli sur le
				# listing complet, lent mais correct.
				listing=$(repo_list_files "$(snap_rel "${id}")" 2>/dev/null) || listing=""
				listing=$(printf '%s\n' "${listing}" | _verify_valid_listing) || listing=""
			fi
			if [[ -z ${listing} ]]; then
				problems+=("cannot read the repository: $(dest_path "${dir}")")
			fi
			local size path
			while IFS=$'\t' read -r size path; do
				[[ ${size} == "-" ]] && continue
				((size > cap_file)) && continue
				if ((total + size > cap_total)); then
					# Le plafond de 32 Mio vaut pour la lecture, pas pour le
					# nombre : il coupe un échantillon de gros fichiers, et il
					# faut le dire au lieu de laisser croire à un --sample ignoré.
					capped=1
					break
				fi
				((pulled >= sample)) && break
				printf '%s\n' "${path}" >>"${picked}"
				total=$((total + size))
				pulled=$((pulled + 1))
			done < <(printf '%s\n' "${listing}")
			if ((pulled > 0)); then
				local stage errf err=""
				stage=$(mktemp -d)
				errf=$(mktemp)
				# Le rapatriement de l'échantillon est le seul moment lent du
				# mode --health : il passe sous la ligne d'avancement, sinon la
				# commande reste muette entre l'en-tête d'arbre et son bloc.
				local pull_rc=0
				UI_SPIN_BYTES=0
				ui_run_with_spinner "readability sample (${SNAP_FAMILY})" \
					rsync -a --files-from="${picked}" --rsync-path="$(dest_rsync_path)" \
					-e "$(dest_ssh_cmd)" -- "$(dest_target "$(repo_rel "$(snap_rel "${id}")")")/" "${stage}/" \
					2>"${errf}" || pull_rc=$?
				UI_SPIN_BYTES=1
				if ((pull_rc == 0)); then
					rm -f -- "${errf}"
					while IFS= read -r path; do
						# L'échantillon ne contient que des fichiers RÉGULIERS
						# (`find -type f` côté serveur comme en local) : un lien
						# n'a pas de contenu propre, et suivre sa cible le faisait
						# passer pour illisible.
						checked=$((checked + 1))
						if ! cat -- "${stage}/${path}" >/dev/null 2>&1; then
							failed=$((failed + 1))
							problems+=("unreadable: ${path}")
						fi
					done <"${picked}"
				else
					failed=$((failed + 1))
					err=$(grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1)
					problems+=("sample fetch failed (code ${pull_rc}): ${err:-no message}")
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
			sum_total=$(wc -l <"${sumfile}" | tr -d ' ')
			[[ ${sum_total} =~ ^[0-9]+$ ]] || sum_total=0
			tmp=$(mktemp)
			shuf -n "${OPT_SAMPLE_ARG}" -- "${sumfile}" >"${tmp}"
			list=${tmp}
		fi
		claimed=$(wc -l <"${list}" | tr -d ' ')
		# Un --sample plus grand que la liste lit tout : ce n'est plus un
		# échantillon, et le dire le serait aussi peu que l'inverse.
		if ((sum_total > 0 && claimed >= sum_total)); then
			sampled=0
		elif ((sum_total > 0)); then
			sampled=1
		fi

		local out=""
		local -i rc=0
		out=$(
			cd "${dir}" || exit 1
			# 2>&1 DANS la substitution : sha256sum écrit ses lignes d'échec sur
			# la sortie d'erreur, et un `) 2>&1` après la substitution les
			# envoyait à la console au lieu de les capturer — le nom du fichier
			# fautif était perdu et il ne restait que le code.
			LC_ALL=C sha256sum -c --quiet -- "${list}" 2>&1
		) || rc=$?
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
		asked=${#files_sample[@]}
		local file
		for file in "${files_sample[@]}"; do
			checked=$((checked + 1))
			if ! cat -- "${file}" >/dev/null 2>&1; then
				failed=$((failed + 1))
				problems+=("unreadable: ${file#"${dir}"/}")
			fi
		done
		# Rien à afficher ici : cette branche n'est atteinte que par `--health`
		# (sinon, sans empreintes, `verify` refuse plus haut). Annoncer
		# « empreintes ignorées » ne faisait que répéter le drapeau demandé — et
		# citait un `--no-checksums` qui n'existe pas.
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
	# Un échantillon prélevé sur des empreintes complètes n'est pas « full » :
	# le manifeste garde CHECKSUMS=full, mais le run n'a pas tout lu.
	if ((sampled != 0)) && [[ ${mode_name} == checksums-full ]]; then
		mode_name="checksums-sample"
	fi

	if ((${OPT_JSON:-0} != 0)); then
		# `family` : sans lui, deux arbres rendent deux objets de même `snapshot`
		# et un consommateur ne sait pas lequel il lit.
		printf '{"snapshot":"%s","family":"%s","status":"%s","mode":"%s","checksums":%s,"checked":%s,"failed":%s,"ok":%s,"problems":[' \
			"$(json_escape "${id}")" "$(json_escape "${SNAP_FAMILY}")" \
			"$(json_escape "${status}")" "$(json_escape "${mode_name}")" \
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
		# « manifest files » et non « manifest » : le nombre est un COMPTE de
		# fichiers inscrits au manifeste (FILES=), pas un identifiant — « manifest
		# 600708 » se lisait comme un id.
		# Séparateur de milliers, comme les octets et les compteurs du reste de
		# l'outil : « 600701 » se lit mal, « 600 701 » est un compte.
		ui_kv "files (as per manifest)" "$(_fmt_thousands "${files}")"
		case ${mode_name} in
		checksums-full) ui_kv "check" "SHA-256 checksums: $(_fmt_thousands "${checked}") (all recorded files)" ;;
		checksums-sample)
			# Le chiffre à droite est le total de checksums.sha256, pas le
			# nombre de fichiers du manifeste : les deux diffèrent (454 contre
			# 446), et c'est le premier qu'on a tiré au sort.
			ui_kv "check" "SHA-256 checksums: $(_fmt_thousands "${checked}") of $(_fmt_thousands "${sum_total}") (sample)"
			;;
		checksums-random)
			# Un échantillon n'est pas « presque complet » : on dit le volume
			# couvert et sa part du snapshot, plutôt que de laisser croire.
			local cov=0 tot=0 pct=""
			tot=${size_bytes:-0}
			[[ ${tot} =~ ^[0-9]+$ ]] || tot=0
			# L'assistant rend le volume couvert ; un assistant plus ancien ne le
			# fait pas, et on retombe alors sur le calcul local (deux sessions).
			cov=${verified_bytes}
			if ((cov <= 0)); then
				cov=$(_verify_covered_bytes "${id}") || cov=0
			fi
			[[ ${cov} =~ ^[0-9]+$ ]] || cov=0
			if ((tot > 0 && cov > 0)); then
				pct=$(awk -v c="${cov}" -v t="${tot}" 'BEGIN { printf "%.1f", (100 * c / t) }')
				# Une couverture réelle mais infime ne doit pas s'écrire « 0.0 % » :
				# ce zéro se lit comme « rien de vérifié » alors que des empreintes
				# ont bien été comparées.
				[[ ${pct} == "0.0" ]] && pct="<0.1"
				# « covering » plutôt qu'un tiret : le premier nombre est la part
				# que les empreintes couvrent, pas un débit ni un reste. Sans le
				# mot, un « 0 B of 36.3 GiB » se lisait comme un dépôt cassé.
				ui_kv "check" "SHA-256 checksums: $(_fmt_thousands "${checked}") — covering $(fmt_bytes "${cov}") of $(fmt_bytes "${tot}") (${pct} %)"
			elif ((tot > 0)); then
				# Couverture nulle : les fichiers empreints sont vides, ou la
				# liste ne joint pas. Le dire vaut mieux qu'un « 0 B » sec.
				ui_kv "check" "SHA-256 checksums: $(_fmt_thousands "${checked}") fingerprints (covered volume not measurable)"
			else
				ui_kv "check" "SHA-256 checksums from a sample ($(fmt_bytes "${cov}"))"
			fi
			;;
		*) # Le nombre lu n'est pas toujours le nombre demandé, et le taire fait
			# croire à un --sample ignoré : soit des liens symboliques ont été
			# écartés (ils ne s'ouvrent pas comme des fichiers), soit le plafond
			# de 32 Mio a coupé la sélection de gros fichiers.
			local health_detail=""
			((asked > 0 && checked != asked)) && health_detail=" of ${asked} asked"
			((capped != 0)) && health_detail+=" · 32 MiB budget reached"
			# Pas de « (--health) » en fin de ligne : le libellé dit déjà ce qui a
			# été contrôlé, et le rappel du drapeau alourdissait une ligne qui
			# porte les chiffres.
			ui_kv "health check" "structure + readability, files read: ${checked}${health_detail}"
			;;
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
