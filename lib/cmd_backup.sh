# shellcheck enable=all
# shellcheck shell=bash
#
# backup : crée un snapshot. Chaque famille est indépendante et reprend les
# fichiers inchangés du snapshot précédent via --link-dest (déduplication).

RSYNC_LOG=""
# Nombre d'entrées dont la propriété a été refusée par la destination au
# dernier transfert : 23 ne dit pas si l'échec vient des droits ou de fichiers
# illisibles, alors que la conséquence n'est pas la même.
BACKUP_ATTR_FAILURES=0
# Octets réellement écrits par rsync (somme des « Literal data » des parties) :
# avec --link-dest, c'est le coût du run, que la taille apparente du snapshot ne
# montre pas. Zéro est une information (run entièrement dédupliqué).
BACKUP_LITERAL=0
BACKUP_RSYNCED=0
# Volume de la partie métadonnées (mesuré après coup : elle n'écrit pas par rsync).
BACKUP_META_BYTES=0
# Journaux du run : écrits en local (répertoire de run volatil) pendant tout le
# transfert, puis livrés au dépôt à la fin — sur un NAS, chaque ligne de rsync
# écrite pendant le transfert est une opération réseau qui vole du débit.
BSNG_LOG_LOCAL=""
BSNG_EXCL_LOCAL=""
BSNG_PROGRESS_LOCAL=""
BSNG_LOGS_FLUSHED=0
# Compteur d'entrées traitées : rsync écrit une ligne par élément dans un fichier
# local, que le spinner relit (aucune requête au serveur, aucun calcul réseau).
PROGRESS_COUNT_FILE=""
PROGRESS_FILE=""
EXCL_READ=0
BACKUP_WARNING_CODES=""
declare -a BACKUP_WARNING_MSGS=()

# Exclusion automatique du recouvrement de la racine système ⊃ DATA_PATHS (voir
# _system_overlap_excludes) : tableau d'options rsync, et drapeau inscrit dans
# le manifeste pour que la restauration sache que la partie system est
# complémentaire.
# Une ligne du bloc de contexte : libellé sur colonne fixe, valeur ensuite. La
# largeur se compte en caractères (ui_pad/display_width) et non en octets, sinon
# « référence » décale la colonne d'un cran.
_run_ctx() {
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_BLUE}" "[INFO]" "$1" "$2"
	fi
	_log_file INFO "$(printf '%s %s' "$1" "$2")"
}

SYSTEM_OVERLAP=()
SYSTEM_EXCLUDES_FLAG=""

_backup_add_warning() {
	local code=$1 desc=$2 msg=$3
	BACKUP_WARNING_MSGS+=("${msg}")
	case ",${BACKUP_WARNING_CODES}," in
	*",${code},"*) ;;
	*)
		if [[ -z ${BACKUP_WARNING_CODES} ]]; then
			BACKUP_WARNING_CODES="${code}"
		else
			BACKUP_WARNING_CODES+=",${code}"
		fi
		;;
	esac
	# Journal seulement : la ligne affichée est déjà écrite par l'appelant
	# (bilan de partie ou avertissement dédié), avec la source/destination que
	# ce préfixe répétait — deux fois la même information, dont une très longue.
	_log_file WARN "${desc} : ${msg}"
}

# Sens d'un code d'avertissement, pour le récapitulatif : « code 24 » seul ne
# dit pas quoi chercher dans le journal.
_warning_code_text() {
	case $1 in
	23) printf "partial transfer: attributes refused or unreadable files" ;;
	24) printf "files vanished between the list and the transfer" ;;
	linkdest) printf '%s' "--link-dest reference not found: deduplication lost" ;;
	partial) printf "data family not requested" ;;
	coverage) printf "/home account not fully covered by the data family" ;;
	*) printf "see the run log" ;;
	esac
}

# Refus de propriété relevés dans un journal rsync, à partir d'un décalage en
# octets. rsync écrit une ligne par entrée refusée et sort en 23, sans dire
# laquelle des deux causes l'a produit : le journal, lui, le dit.
_rsync_attr_failures() {
	local log=$1 from=${2:-0} n=0
	if [[ -r ${log} ]]; then
		n=$(tail -c +"$((from + 1))" -- "${log}" 2>/dev/null |
			grep -acE 'rsync: .*(chown|chgrp|set_acl) .*failed' || true)
	fi
	printf '%s\n' "${n:-0}"
}

# rsync avec acceptation des codes 23 et 24 (avertissements non bloquants).
# $1 libellé court affiché pendant le transfert, $2 description journalisée.
# Ligne de bilan d'une partie. Muette en --quiet / --json, comme les autres
# lignes de contexte : la sortie machine doit rester intacte.
_part_result() {
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "$1" "$2" "$3" "$4"
	fi
	return 0
}

_rsync_part() {
	local label=$1 desc=$2
	shift 2
	local rc=0 from=0
	# Le journal est commun au run : seules les lignes de CETTE partie comptent.
	if [[ -n ${RSYNC_LOG} && -f ${RSYNC_LOG} ]]; then
		from=$(stat -c %s -- "${RSYNC_LOG}" 2>/dev/null) || from=0
	fi
	# 23 : attributs refusés ou fichiers illisibles, 24 : fichiers disparus entre
	# la construction de la liste et leur envoi — rsync les considère comme un
	# transfert partiel, pas comme un échec.
	# Sans terminal (run lancé avec « | tee »), le spinner n'est pas dessiné : sans
	# cette ligne, rien ne distingue une partie en cours d'un run figé pendant
	# des heures. Le bilan en fin de partie reste, lui, toujours écrit.
	if [[ ! -t 1 ]]; then
		log_info "${label} — running"
	fi
	local -i t0=${SECONDS}
	RUN_CMD_EXPECTED_RC="23,24" RUN_CMD_QUIET_EXPECTED=1 ui_run_with_spinner "${label}" run_cmd "${RSYNC_LOG}" "${desc}" "$@" || rc=$?
	local -i dt=$((SECONDS - t0))
	# Sans cette ligne, la disparition du spinner laisse la dernière ligne de
	# contexte (« écriture par … ») comme seul repère : on ne sait plus si la
	# partie est finie, ni en combien de temps.
	local -i done_entries=0 have_count=0
	if [[ -n ${PROGRESS_COUNT_FILE:-} && -r ${PROGRESS_COUNT_FILE} ]]; then
		have_count=1
		done_entries=$(rsync_written_files "${PROGRESS_COUNT_FILE}")
	fi
	# Octets réellement écrits pour CETTE partie : rsync les publie dans ses
	# statistiques (« Literal data »). Les fichiers inchangés sont liés par
	# --link-dest et ne comptent pas ; c'est donc le coût du run, là où la
	# taille apparente du snapshot décrit l'arbre entier.
	if [[ -r ${RSYNC_LOG} ]] && ((from >= 0)); then
		local -i lit=0
		lit=$(tail -c +"$((from + 1))" -- "${RSYNC_LOG}" 2>/dev/null |
			grep -a '^Literal data:' | grep -ao '[0-9][0-9,]*' | tr -d ',' |
			awk '{ s += $1 } END { print s + 0 }') || lit=0
		BACKUP_LITERAL=$((BACKUP_LITERAL + lit))
		BACKUP_RSYNCED=1
	fi
	# le compteur ne vaut que pour CE transfert : les indicateurs suivants
	# (relevé des exclusions, capacités, suppression) n'ont pas d'entrées à
	# afficher et ne doivent pas hériter de ce chiffre.
	# rsync signale dans son journal une référence --link-dest introuvable, puis
	# recopie TOUT sans autre bruit : sur un snapshot dédupliqué c'est des heures
	# et un snapshot de la taille du système. Ça ne doit jamais passer inaperçu.
	local -i nld=0
	if [[ -r ${RSYNC_LOG} ]] && ((from >= 0)); then
		nld=$(tail -c +"$((from + 1))" -- "${RSYNC_LOG}" 2>/dev/null |
			grep -ac 'link-dest arg does not exist' || true)
	fi
	if ((nld > 0)); then
		log_warn_row "--link-dest reference not found" \
			"files RECOPIED instead of linked (${desc})"
		_backup_add_warning "linkdest" "${desc}" "--link-dest reference not found: whole snapshot recopied, deduplication lost."
	fi

	local bilan=""
	if ((have_count != 0)); then
		if ((done_entries == 0)); then
			# Rien écrit : run entièrement dédupliqué. Le dire vaut mieux que
			# laisser croire à un transfert qui n'a rien compté.
			bilan="no file written · $(fmt_duration "${dt}")"
		else
			bilan="$(plural "${done_entries}" "file written" "files written") · $(fmt_duration "${dt}")"
		fi
	else
		bilan="$(fmt_duration "${dt}")"
	fi
	case ${rc} in
	0)
		_part_result "${C_GREEN}" "[INFO]" "${label}" "${bilan}"
		PROGRESS_COUNT_FILE=""
		return 0
		;;
	23)
		local -i nattr=0
		nattr=$(_rsync_attr_failures "${RSYNC_LOG}" "${from}")
		if ((nattr > 0)); then
			BACKUP_ATTR_FAILURES=${nattr}
			# Des droits faux ne se réparent pas à la restauration : le snapshot
			# n'est pas « cohérent au mieux », il est inutilisable.
			if is_true "${CFG[ATTR_FAILURES_FATAL]:-true}"; then
				log_error "${desc}: ${nattr} entries without their original owner or group (chown/chgrp refused by the destination)."
				log_error "a snapshot that does not give back permissions does not restore a system: run aborted, snapshot removed."
				return "${EX_BACKUP}"
			fi
			_part_result "${C_YELLOW}" "[WARN]" "${label}" "${bilan} — partial permissions (ATTR_FAILURES_FATAL disabled)"
			_backup_add_warning "23" "${desc}" "partial transfer (code 23: ${nattr} entries without original owner or group — ATTR_FAILURES_FATAL disabled)."
			return 0
		fi
		_part_result "${C_YELLOW}" "[WARN]" "${label}" "${bilan} — partial transfer (unreadable files or extended attributes refused)"
		_backup_add_warning "23" "${desc}" "partial transfer (code 23: unreadable files or extended attributes refused), snapshot consistent at best."
		return 0
		;;
	24)
			# rsync 24 = « some files vanished » : des fichiers ont DISPARU entre la
		# construction de la liste et leur envoi (WAL SQLite, cache, socket…). Ce
		# n'est pas « modifiés pendant la copie » — le dire de travers envoyait
		# chercher une modification qui n'a jamais eu lieu.
		# La ligne de bilan nomme les fichiers par leur basename (elle doit tenir
		# sur une ligne) ; le journal reçoit les chemins complets, qui seuls
		# permettent de les retrouver.
		local -a gone=()
		if [[ -r ${RSYNC_LOG} ]]; then
			mapfile -t gone < <(tail -c +"$((from + 1))" -- "${RSYNC_LOG}" 2>/dev/null |
				sed -n 's/.*file has vanished: "\([^"]*\)".*/\1/p')
		fi
		local glist="" short="" g
		if ((${#gone[@]} > 0)); then
			local -i shown=0
			for g in "${gone[@]}"; do
				((shown >= 5)) && break
				glist+="${g}, "
				short+="${g##*/}, "
				shown=$((shown + 1))
			done
			glist="${glist%, }"
			short="${short%, }"
			if ((${#gone[@]} > 5)); then
				glist+=" … and $(plural "$((${#gone[@]} - 5))" "other file" "other files")"
				short+=" …"
			fi
			glist=" : ${glist}"
			short=" : ${short}"
		fi
		_part_result "${C_YELLOW}" "[WARN]" "${label}" "${bilan} — files vanished during the copy${short}"
		_backup_add_warning "24" "${desc}" "partial transfer (code 24: files vanished between the list and the transfer)${glist}, snapshot consistent at best."
		return 0
		;;
	*)
		return "${rc}"
		;;
	esac
}

# Relevé de ce qui a été écarté. rsync, avec --debug=FILTER1, écrit une ligne
# par entrée HIDDEN — et une seule par répertoire : un dossier exclu n'étant pas
# parcouru, on ne paie pas une ligne par fichier. Mesuré sur un /home complet :
# 137 lignes, ~5 s de balayage (celui du transfert, pas un surcoût).
_backup_exclusions_report() {
	local root=$1 label=$2 dir=$3
	local raw=${RSYNC_LOG}
	[[ -n ${raw} && -f ${raw} ]] || return 0
	# Le journal rsync est commun aux parties : ne lire que les lignes écrites
	# depuis le dernier relevé, sinon la partie spécifique réimprimerait les
	# exclusions de la partie complète.
	local total_lines
	total_lines=$(wc -l <"${raw}" 2>/dev/null) || return 0
	if ((total_lines <= EXCL_READ)); then
		return 0
	fi
	local -a hidden=()
	local -A why_count=()
	local line path pat
	while IFS= read -r line; do
		path=${line#*hiding directory }
		if [[ ${path} == "${line}" ]]; then
			path=${line#*hiding file }
		fi
		[[ ${path} == "${line}" ]] && continue
		# Le motif responsable est conservé : sans lui, une exclusion douteuse ne
		# se corrige pas — on voit le chemin, pas la règle à amender.
		pat=""
		if [[ ${path} == *" because of pattern "* ]]; then
			pat=${path##* because of pattern }
			pat=${pat%"${pat##*[![:space:]]}"}
		fi
		path=${path%% because of pattern*}
		[[ -n ${path} ]] || continue
		if ! in_array "${path}" "${hidden[@]}"; then
			hidden+=("${path}")
			why_count["${pat}"]=$(( ${why_count["${pat}"]:-0} + 1 ))
		fi
	done < <(tail -n "+$((EXCL_READ + 1))" "${raw}" 2>/dev/null | grep -E '\[sender\] hiding (directory|file) ' || true)
	EXCL_READ=${total_lines}
	if ((${#hidden[@]} == 0)); then
		return 0
	fi
	# Le relevé s'écrit en local pendant le run (comme les journaux) ; il rejoint
	# le snapshot avec eux, à la fin. Repli : directement dans le snapshot.
	local out=${BSNG_EXCL_LOCAL:-${dir}/logs/exclusions.txt}
	if [[ ${out} == "${dir}/logs/exclusions.txt" ]]; then
		log_share "$(dirname -- "${out}")"
	fi
	if [[ ! -f ${out} ]]; then
		{
			printf '# Entries excluded by the rsync filters.\n'
			printf '# One line per hidden entry (= one directory not walked, not a file).\n'
		} >"${out}" 2>/dev/null || return 0
	fi
	local sizes=""
	local -i measured=0
	# La mesure des tailles coûte un parcours complet des arbres écartés — un
	# /home de 170 Go, sur le disque source, en concurrence avec rsync. Elle est
	# donc optionnelle : par défaut on donne les noms, pas les volumes.
	# Et même activée, elle ne mesure JAMAIS les snapshots du système : .snapshots
	# de snapper, timeshift, @snapshots sont des sous-volumes btrfs en lecture
	# seule, dont la taille (blocs partagés) ne veut rien dire et dont le parcours
	# dure des heures.
	# Deux raisons de ne PAS mesurer, indépendantes du nom :
	#  - un sous-volume btrfs (inode 256) : /home, /.snapshots, tout instantané
	#    snapper, quel que soit son nom. Tailles trompeuses (blocs partagés) et
	#    parcours interminable.
	#  - un nom qui trahit un instantané (filet de sécurité si le FS n'est pas
	#    btrfs, ou si le sous-volume n'est pas détectable).
	local -a measurable=() skipped=()
	local -i skip_subvol=0
	[[ $(stat -f -c %T -- "${root}" 2>/dev/null) == btrfs ]] && skip_subvol=1
	local item why
	for item in "${hidden[@]}"; do
		why=""
		case ${item} in
		*.snapshots* | @snapshots* | *timeshift* | *snapper*) why="snapshots" ;;
		esac
		if [[ -z ${why} ]] && ((skip_subvol)); then
			# inode 256 = racine d'un sous-volume btrfs, donc peut-être un snapshot
			[[ $(stat -c %i -- "${root}/${item}" 2>/dev/null) == 256 ]] && why="btrfs subvolume"
		fi
		if [[ -n ${why} ]]; then
			skipped+=("$(printf '%s\t%s' "${item}" "${why}")")
		else
			measurable+=("${item}")
		fi
	done

	local sizes=""
	if is_true "${CFG[EXCLUDE_SIZES]:-false}" && ((${#measurable[@]} > 0)); then
		local -i dut=${CFG[EXCLUDE_DU_TIMEOUT]:-120}
		local -i drc=0
		# -x : ne pas traverser un autre système de fichiers monté sous l'arbre
		sizes=$(cd "${root}" 2>/dev/null && timeout "${dut}" du -skx -- "${measurable[@]}" 2>/dev/null | sort -rn) || drc=$?
		if ((drc == 0)); then
			measured=1
		else
			sizes=""
			# Distinguer les deux causes : un délai dépassé et un du qui échoue
			# (entrée disparue, droits) ne se corrigent pas de la même façon, et
			# annoncer « interrompu après 120 s » pour un échec instantané est un
			# mensonge de journal.
			if ((drc == 124)); then
				log_warn "size survey interrupted after ${dut}s: entries listed without size"
			else
				log_warn "size survey failed (code ${drc}): entries listed without size"
			fi
		fi
	fi

	{
		printf '\n## %s — %s (%s)\n' "${label}" "${root}" "$(plural "${#hidden[@]}" entry entries)"
		# Récapitulatif par motif : c'est la règle qu'on corrige, pas le chemin.
		if ((${#why_count[@]} > 0)); then
			printf '# matching patterns\n'
			local k
			for k in "${!why_count[@]}"; do
				# rsync ne nomme pas les règles lues dans un fichier : il répond
				# « <rule from a file read earlier> ». Autant le dire en clair.
				local m=${k:-?}
				[[ ${m} == "<rule from a file read earlier>" ]] && m="(rule from the exclusions file)"
				printf '%s\t%s\n' "${why_count["${k}"]}" "${m}"
			done | sort -rn | while IFS=$'\t' read -r n m; do
				printf '# %6s  %s\n' "${n}" "${m}"
			done
		fi
		if ((measured)) && [[ -n ${sizes} ]]; then
			printf '%s\n' "${sizes}" | awk -F'\t' '{ if ($1 >= 1024) printf "%10.1f MiB  %s\n", $1/1024, $2; else printf "%10d KiB  %s\n", $1, $2 }'
		else
			# Pas de mesure (désactivée, interrompue, ou rien à mesurer) : on
			# liste tout, sans colonne de taille — « non mesurés » n'aurait de
			# sens que si quelque chose avait été mesuré.
			printf '%s\n' "${hidden[@]}" 2>/dev/null || true
		fi
		if ((measured)) && ((${#skipped[@]} > 0)); then
			printf '%s\n' "--- not measured (snapshots or subvolumes):"
			printf '%s\n' "${skipped[@]}" | awk -F'\t' '{ printf "%10s  %s\n", "("$2")", $1 }'
		fi
	} >>"${out}" 2>/dev/null || true

	local total_kib
	total_kib=$(printf '%s\n' "${sizes}" | awk -F'\t' '{s += $1} END {print s + 0}')
	local -a detail=()
	if ((measured)) && ((${#skipped[@]} > 0)); then
		detail+=("$(plural "${#skipped[@]}" "entry not measured" "entries not measured")")
	fi
	# Une ligne de la grille : ce qui a été écarté en colonne 1, le compte en
	# colonne 2. Le chemin du détail n'a pas sa place dans la ligne (il allonge
	# la valeur pour une information constante) : il reste dans le journal,
	# visible en --verbose.
	if ((measured)); then
		_run_ctx "exclusions (${label})" \
			"$(plural "${#hidden[@]}" "entry excluded" "entries excluded"), $(fmt_bytes "$((total_kib * 1024))")${detail[*]:+, ${detail[*]}}"
	else
		# Rien n'a été mesuré (EXCLUDE_SIZES=false, ou relevé interrompu) : ni
		# « 0 B » ni « entrées non mesurées », qui laisseraient croire à une
		# mesure. Le compte suffit ; les noms sont dans le fichier.
		_run_ctx "exclusions (${label})" \
			"$(plural "${#hidden[@]}" "entry excluded" "entries excluded")"
	fi
	log_debug "exclusions detail: ${dir}/logs/exclusions.txt"
	return 0
}

# Options rsync effectives : -A est retiré quand la destination ne sait pas
# stocker d'ACL (NFS, CIFS), sinon rsync paie un aller-retour par fichier pour
# un refus et sort en code 23. La décision se prend une fois, et se dit.
_rsync_flags() {
	local flags=$1
	[[ -n ${flags} ]] || flags="-HXS"
	if ! dest_ignores_acls && dest_supports_xattrs; then
		printf '%s\n' "${flags}"
		return 0
	fi

	# La valeur peut être une grappe (« -aHAXS ») ou plusieurs mots
	# (« -aH -A -X ») : on traite jeton par jeton, et un jeton qui ne portait que
	# A disparaît au lieu de laisser un « - » orphelin que rsync refuserait.
	local drop_a=0 drop_x=0
	dest_ignores_acls && drop_a=1
	dest_supports_xattrs || drop_x=1

	local -a out=()
	local tok
	for tok in ${flags}; do
		[[ ${tok} == -* ]] || { out+=("${tok}"); continue; }
		(( drop_a )) && tok=${tok/A/}
		(( drop_x )) && tok=${tok/X/}
		tok=${tok#-}
		[[ -n ${tok} ]] && out+=("-${tok}")
	done
	printf '%s\n' "${out[*]}"
}

# Le dit une fois : une décision silencieuse sur les attributs copiés serait un
# piège à la restauration.
# Annonce ce qui a réellement été retiré des options : si la configuration ne
# demande ni A ni X (par exemple -aH), il n'y a rien à signaler — un message
# « -A retiré » sur une valeur qui ne portait pas A est un mensonge de journal.
_rsync_flags_requested() {
	local letter=$1 key tok
	for key in RSYNC_ARGS_SYSTEM RSYNC_ARGS_DATA; do
		for tok in ${CFG[${key}]:-}; do
			[[ ${tok} == -*${letter}* ]] && return 0
		done
	done
	return 1
}

_rsync_flags_note() {
	local fs
	fs=$(dest_fs_type) || fs="?"
	if dest_ignores_acls && _rsync_flags_requested A; then
		_run_ctx "destination ${fs}" "-A dropped (POSIX ACLs not storable, cost without benefit)"
	fi
	if ! dest_supports_xattrs && _rsync_flags_requested X; then
		case ${fs} in
		nfs | nfs4)
			_run_ctx "destination ${fs} (version=$(dest_nfs_version 2>/dev/null || echo '?'))" \
				"-X dropped (named attributes only from NFS 4.2)"
			;;
		*)
			_run_ctx "destination ${fs}" "-X dropped (xattrs not storable)"
			;;
		esac
	fi
	return 0
}

# Comptes dont on relève les outils : root, puis chaque compte avec un shell de
# connexion. Séparée pour que les tests puissent la doubler.
_package_users() {
	printf 'root\n'
	local u
	while IFS= read -r u; do
		[[ -n ${u} && ${u} != root ]] || continue
		printf '%s\n' "${u}"
	done < <(system_users)
}

_user_home() {
	local u=$1 h
	h=$(getent passwd "${u}" 2>/dev/null | cut -d: -f6) || h=""
	[[ -n ${h} && -d ${h} ]] || return 1
	printf '%s\n' "${h}"
}

# Exécute une commande SOUS un compte, depuis son home, avec son HOME et son
# XDG_CONFIG_HOME. C'est ce qui rend le relevé déterministe : sans cela, mise
# lit le `.config/mise/config.toml` trouvé en remontant depuis le répertoire
# courant — donc la configuration de celui qui a lancé la sauvegarde, pas celle
# du compte inventorié.
_pkg_as_user() {
	local user=$1 home=$2
	shift 2
	local -a path_parts=(
		"${home}/.local/bin" "${home}/.cargo/bin"
		"${home}/.local/share/mise/shims" "${PATH}"
	)
	local path
	path=$(IFS=:; printf '%s' "${path_parts[*]}")
	# Sonde, pas une action : un outil absent, un compte sans droits ou un
	# runuser impossible ne doit pas faire échouer le pipeline de l'appelant
	# (pipefail transformerait l'échec du producteur en erreur du tri).
	if [[ ${user} == root ]] && ((EUID == 0)); then
		(cd -- "${home}" 2>/dev/null && env HOME="${home}" XDG_CONFIG_HOME="${home}/.config" PATH="${path}" "$@") || true
		return 0
	fi
	if [[ ${user} == "${USER:-}" ]]; then
		(cd -- "${home}" 2>/dev/null && env HOME="${home}" XDG_CONFIG_HOME="${home}/.config" PATH="${path}" "$@") || true
		return 0
	fi
	have_cmd runuser || return 0
	(cd -- "${home}" 2>/dev/null && runuser -u "${user}" -- \
		env HOME="${home}" XDG_CONFIG_HOME="${home}/.config" PATH="${path}" "$@") || true
	return 0
}

# Relevé des paquets installés hors pacman, avec la commande exacte pour les
# reconstituer. Les configurations de ces gestionnaires demandent « latest » :
# elles ne gardent donc la trace d'aucune version. Ces fichiers sont la seule
# trace de l'état réel, et ils portent la ligne de commande prête à copier.
#
# Un fichier PAR COMPTE ET PAR GESTIONNAIRE (`mise-mbanjieu.list`,
# `npm-root.list`…) : chaque relevé est exécuté sous ce compte, depuis son home.
# Un fichier par compte, plus un README qui dit dans quel ordre s'y prendre.
_pkg_inventory_user() {
	local dir=$1 user=$2 home=$3
	local -a rows=()

	# --- mise (couvre aussi les backends cargo:, go:, npm:, pipx:) -------------
	local -a pairs=()
	mapfile -t pairs < <(_pkg_as_user "${user}" "${home}" mise ls --current 2>/dev/null |
		awk 'NF >= 2 && $2 !~ /^[[:space:]]*$/ {print $1 "@" $2}' | sort)
	if ((${#pairs[@]} > 0)); then
		{
			printf '# mise (%s) — %s\n' "${user}" "$(now_local)"
			printf '# Reconstruction, network required; cargo: and go: tools are recompiled:\n'
			printf '#   mise install %s\n' "${pairs[*]}"
			printf '\n'
			printf '%s\n' "${pairs[@]}"
		} >"${dir}/mise-${user}.list" 2>/dev/null || rm -f -- "${dir}/mise-${user}.list"
		rows+=("mise tools (${user})" "$(plural "${#pairs[@]}" tool)")
	fi

	# --- npm global du compte --------------------------------------------------
	local -a npkgs=()
	mapfile -t npkgs < <(_pkg_as_user "${user}" "${home}" npm ls -g --depth=0 2>/dev/null |
		sed -n 's/^[^a-zA-Z]*\([^ ]*\)@\([0-9][^ ]*\)$/\1@\2/p' | sort -u)
	if ((${#npkgs[@]} > 0)); then
		{
			printf '# npm global (%s) — %s\n' "${user}" "$(now_local)"
			printf '# Reconstruction:\n'
			printf '#   npm install -g %s\n' "${npkgs[*]}"
			printf '\n'
			printf '%s\n' "${npkgs[@]}"
		} >"${dir}/npm-${user}.list" 2>/dev/null || rm -f -- "${dir}/npm-${user}.list"
		rows+=("npm packages (${user})" "$(plural "${#npkgs[@]}" package)")
	fi

	# --- cargo hors mise -------------------------------------------------------
	# « cargo install --list » ne cite que les paquets installés par cargo, donc
	# ni les outils fournis par mise, ni les binaires déposés à la main.
	local -a ckgs=()
	if [[ -d ${home}/.cargo/bin ]]; then
		mapfile -t ckgs < <(_pkg_as_user "${user}" "${home}" cargo install --list 2>/dev/null |
			awk '/^[a-zA-Z0-9_-]+ v[0-9]/ {printf "%s@%s\n", $1, $2}' | sort -u)
	fi
	if ((${#ckgs[@]} > 0)); then
		{
			printf '# cargo outside mise (%s) — %s\n' "${user}" "$(now_local)"
			printf '# Reconstruction, local compilation included:\n'
			printf '#   cargo install --locked %s\n' "${ckgs[*]}"
			printf '\n'
			printf '%s\n' "${ckgs[@]}"
		} >"${dir}/cargo-${user}.list" 2>/dev/null || rm -f -- "${dir}/cargo-${user}.list"
		rows+=("cargo tools (${user})" "$(plural "${#ckgs[@]}" package)")
	fi

	# --- rustup (chaînes) ------------------------------------------------------
	local -a chains=()
	mapfile -t chains < <(_pkg_as_user "${user}" "${home}" rustup toolchain list 2>/dev/null |
		awk '{print $1}' | sort -u)
	if ((${#chains[@]} > 0)); then
		{
			printf '# rustup (%s) — %s\n' "${user}" "$(now_local)"
			printf '# Reconstruction:\n'
			printf '#   rustup toolchain install %s\n' "${chains[*]}"
			printf '\n'
			printf '%s\n' "${chains[@]}"
		} >"${dir}/rustup-${user}.list" 2>/dev/null || rm -f -- "${dir}/rustup-${user}.list"
	fi

	# --- pip / pipx, seulement s'ils portent quelque chose ---------------------
	local -a px=()
	mapfile -t px < <(_pkg_as_user "${user}" "${home}" pipx list --short 2>/dev/null |
		awk '{print $1}' | sort -u)
	if ((${#px[@]} > 0)); then
		printf '# pipx (%s) — %s\n#   pipx install %s\n\n%s\n' \
			"${user}" "$(now_local)" "${px[*]}" "$(printf '%s\n' "${px[@]}")" \
			>"${dir}/pipx-${user}.list" 2>/dev/null || rm -f -- "${dir}/pipx-${user}.list"
	fi
	local -a pp=()
	mapfile -t pp < <(_pkg_as_user "${user}" "${home}" pip list --user --format=freeze 2>/dev/null | sort -u)
	if ((${#pp[@]} > 0)); then
		{
			printf '# pip user (%s) — %s\n' "${user}" "$(now_local)"
			printf '# Reconstruction:\n'
			printf '#   pip install --user %s\n' "${pp[*]}"
			printf '\n'
			printf '%s\n' "${pp[@]}"
		} >"${dir}/pip-${user}.list" 2>/dev/null || rm -f -- "${dir}/pip-${user}.list"
	fi

	# --- flatpak : seulement les applications UTILISATEUR du compte ------------
	# Les applications système sont les mêmes pour tous : elles sont relevées une
	# fois (flatpak-system.list), pas une fois par compte.
	local -a fps=()
	mapfile -t fps < <(_pkg_as_user "${user}" "${home}" flatpak list --user --columns=application,version,origin,size 2>/dev/null)
	if ((${#fps[@]} > 0)); then
		{
			printf '# flatpak user (%s) — %s\n' "${user}" "$(now_local)"
			printf '# Reconstruction: flatpak install --user <application>\n'
			printf '\n'
			printf '%s\n' "${fps[@]}"
		} >"${dir}/flatpak-${user}.list" 2>/dev/null || rm -f -- "${dir}/flatpak-${user}.list"
		rows+=("flatpak (${user})" "$(plural "${#fps[@]}" "user application" "user applications")")
	fi

	# Les lignes sont affichées après coup : un relevé par compte peut être vide
	# (compte sans outil) et ne doit alors rien dire.
	local -i i
	for ((i = 0; i < ${#rows[@]}; i += 2)); do
		_run_ctx "${rows[i]}" "${rows[i + 1]}"
	done
	return 0
}

# Environnement de connexion de chaque compte : PATH effectif et fpath zsh.
# Capturés en lançant un zsh interactif SOUS le compte (ses fichiers rc sont
# lus) ; un délai borne le cas où un rc bloque. Si la capture échoue, le
# fichier le dit et donne le PATH calculé par l'outil.
_backup_shell_env() {
	local meta=$1
	local dir="${meta}/shell"
	mkdir -p -- "${dir}" 2>/dev/null || return 0
	local user home out line path_line zdotdir seen
	local -a fpath=()
	while IFS= read -r user; do
		[[ -n ${user} ]] || continue
		home=$(_user_home "${user}") || continue
		# Marqueurs explicites : un PATH ou un fpath peut contenir n'importe
		# quoi (et ZDOTDIR peut être vide).
		out=$(_pkg_as_user "${user}" "${home}" timeout 10 zsh -lic \
			'print -r -- "BSNG_PATH=$PATH"
			 print -r -- "BSNG_ZDOTDIR=${ZDOTDIR:-}"
			 print -r -- BSNG_FPATH
			 print -rl -- $fpath' 2>/dev/null) || out=""
		path_line=""
		zdotdir=""
		fpath=()
		seen=0
		while IFS= read -r line; do
			case ${seen} in
			0)
				[[ ${line} == BSNG_PATH=* ]] && { path_line=${line#BSNG_PATH=}; seen=1; }
				;;
			1)
				[[ ${line} == BSNG_ZDOTDIR=* ]] && { zdotdir=${line#BSNG_ZDOTDIR=}; seen=2; }
				;;
			2)
				[[ ${line} == BSNG_FPATH ]] && seen=3
				;;
			3)
				[[ -n ${line} ]] && fpath+=("${line}")
				;;
			esac
		done <<<"${out}"
		local captured=0
		if [[ -n ${path_line} && ${#fpath[@]} -gt 0 ]]; then
			captured=1
		fi
		{
			printf '# login environment (%s) — %s\n' "${user}" "$(now_local)"
			if ((captured)); then
				printf '# captured by: zsh -lic, rc files of the account loaded (10 s timeout)\n'
			else
				printf '# incomplete capture: zsh -lic failed or exceeded 10 s\n'
				path_line=${path_line:-${home}/.local/bin:${home}/.cargo/bin:${home}/.local/share/mise/shims:${PATH}}
			fi
			# Là où vivent les fichiers rc, quand le compte les déplace : sans
			# ZDOTDIR, un ~/.zshrc absent ferait croire qu'il n'y a pas de config.
			if [[ -n ${zdotdir} ]]; then
				printf '# ZDOTDIR (read at zsh startup): %s\n' "${zdotdir}"
			fi
			printf '# to reload in zsh: source <this file>\n'
			printf "PATH='%s'\n" "${path_line//\'/\'\\\'\'}"
			printf 'fpath=(\n'
			local f
			for f in "${fpath[@]}"; do
				printf "  '%s'\n" "${f//\'/\'\\\'\'}"
			done
			printf ')\n'
		} >"${dir}/${user}.env" 2>/dev/null || rm -f -- "${dir}/${user}.env"
		if [[ -f ${dir}/${user}.env ]]; then
			local desc="PATH"
			if ((${#fpath[@]} > 0)); then
				desc+=", $(plural "${#fpath[@]}" "completion directory" "completion directories")"
			fi
			_run_ctx "environment (${user})" "${desc}"
		fi
	done < <(_package_users)
	return 0
}

_backup_packages_tools() {
	local meta=$1
	local dir="${meta}/packages"
	mkdir -p -- "${dir}" 2>/dev/null || return 0

	local user home
	while IFS= read -r user; do
		[[ -n ${user} ]] || continue
		home=$(_user_home "${user}") || continue
		_pkg_inventory_user "${dir}" "${user}" "${home}"
	done < <(_package_users)

	# --- flatpak système : une seule fois, pas une par compte -----------------
	# « flatpak list » sans --user mélange système et utilisateur : lancé pour
	# chaque compte, il recopiait N fois les mêmes applications système.
	if have_cmd flatpak; then
		local -a fps=()
		mapfile -t fps < <(flatpak list --system --columns=application,version,origin,size 2>/dev/null || true)
		if ((${#fps[@]} > 0)); then
			{
				printf '# flatpak system — %s\n' "$(now_local)"
				printf '# Reconstruction: flatpak install --system <application>\n'
				printf '\n'
				printf '%s\n' "${fps[@]}"
			} >"${dir}/flatpak-system.list" 2>/dev/null || rm -f -- "${dir}/flatpak-system.list"
			_run_ctx "flatpak (system)" "$(plural "${#fps[@]}" application)"
		fi
	fi

	# --- index ----------------------------------------------------------------
	{
		printf 'Packages and tools surveyed at snapshot time — %s\n\n' "$(now_local)"
		printf 'Pacman (system):\n'
		printf '  pacman-explicit.list  explicitly installed packages\n'
		printf '  pacman-all.list       everything installed\n'
		# l’apostrophe typographique est volontaire : c’est un message, pas du code
		# shellcheck disable=SC1112
		printf '  → archinstall / post-installNG replays them; this is not restore’s job.\n\n'
		printf 'Per account: one <tool>-<account>.list file (root, then every account\n'
		printf 'with a login shell). The survey ran UNDER that account, from\n'
		# apostrophe typographique volontaire : message, pas du code
		# shellcheck disable=SC1112
		printf 'its home: that is the account’s environment, not the run launcher’s.\n'
		printf 'Exception: flatpak-system.list holds the system applications (shared\n'
		printf 'by all); flatpak-<account>.list holds only the user applications\n'
		printf 'of that account.\n\n'
		local f base
		for f in "${dir}"/*.list; do
			[[ -f ${f} ]] || continue
			base=$(basename -- "${f}")
			case ${base} in
			pacman-* | dpkg-* | rpm-*) continue ;;
			esac
			printf '%s: first command line = reconstruction.\n' "${base}"
			sed -n '2,3p' "${f}" | sed 's/^#  \?/    /'
			printf '\n'
		done
		printf 'Reproducibility, from safest to least safe:\n'
		printf '  pipx / pip / npm  explicit version, prebuilt package → identical\n'
		printf '  pacman            identical while the repositories keep the version\n'
		printf '  rustup            identical (official toolchain binary)\n'
		printf '  cargo / go:       recompiled: a removed crate or a broken build fails\n'
	} >"${dir}/README" 2>/dev/null || true
	return 0
}

# L'arbre système exclut, SANS EXCEPTION, /home EN ENTIER et chaque entrée de
# DATA_PATHS résolue (union des deux). /home appartient à la famille data ; une
# racine de données hors /home (DATA_ROOT=/srv, DATA_PATHS=".") ne doit pas non
# plus être copiée deux fois.
#
# Les motifs sont ANCRÉS à la racine du transfert (préfixe « / ») : c'est ce qui
# distingue « /home » de tout répertoire nommé home ailleurs, et
# « /srv/profiles » de /opt/srv/profiles. Le motif porte sur le répertoire
# lui-même (pas « /home/* ») : /home n'a rien à faire dans l'arbre système, pas
# même vide.
_system_overlap_excludes() {
	local base rel src
	base=$(system_source)
	base=${base%/}
	local -a pats=(/home)
	while IFS= read -r src; do
		[[ -n ${src} ]] || continue
		if [[ -n ${base} && ${src} == "${base}/"* ]]; then
			rel=${src#"${base}/"}
		elif [[ -z ${base} && ${src} == /?* ]]; then
			rel=${src#/}
		else
			# Hors de la racine système : rien à exclure. Et si l'entrée EST la
			# racine système, l'exclure viderait la sauvegarde.
			continue
		fi
		[[ -n ${rel} ]] && pats+=("/${rel%/}")
	done < <(config_sources)
	local p
	for p in "${pats[@]}"; do
		printf '%s\n' "${p}"
	done | awk '!seen[$0]++ { print "--exclude=" $0 }'
}

# Comptes de /home, vus depuis la racine système : en production /home, dans le
# harnais une racine factice — c'est le /home du système sauvegardé, pas celui
# de la machine qui exécute les tests.
_system_home_dir() {
	# Un « / » final dans la source système donnerait « //home » : les motifs
	# d'exclusion et les avertissements de couverture comparent des chemins
	# normalisés, donc un double slash ne correspond à rien — et un compte
	# parfaitement couvert était annoncé « in no backup ».
	local src
	src=$(system_source)
	printf '%s/home\n' "${src%/}"
}

# Avertissements de couverture. Le système exclut /home ET les entrées de
# DATA_PATHS : ce qui reste sous /home et qu'aucune entrée ne couvre n'est donc
# sauvegardé par personne, et rien ne le dit aujourd'hui. Une ligne par compte,
# une fois par run, jamais fatal. WARN_UNCOVERED_HOME=false tait tout.
#
# $1 : 1 si la famille data fait partie du run, 0 pour `--only system`.
_coverage_warnings() {
	local -i data_requested=${1:-1}
	is_true "${CFG[WARN_UNCOVERED_HOME]:-true}" || return 0
	local home
	home=$(_system_home_dir)
	[[ -d ${home} ]] || return 0
	local -a srcs=()
	mapfile -t srcs < <(config_sources)
	local e listing reason
	if ((data_requested == 0)); then
		# `--only system` (ou BACKUP_DATA=false) : /home et CHAQUE entrée passent
		# à la trappe. Un bloc qui les nomme dit mieux qu'une ligne par compte ce
		# que ce run ne sauvegarde pas.
		if [[ -n ${OPT_ONLY_RAW:-} ]]; then
			reason=" (--only system)"
		else
			reason=" (BACKUP_DATA=false)"
		fi
		listing=${home}
		for e in "${srcs[@]}"; do
			[[ ${e} == "${home}" ]] && continue
			[[ ,${listing}, == *",${e},"* ]] && continue
			listing+=", ${e}"
		done
		log_warn "no data family in this run: ${listing} will not be backed up at all${reason}."
		_backup_add_warning "partial" "families requested: ${OPT_PARTS}" \
			"no data family in this run: ${listing} will not be backed up at all."
		return 0
	fi
	local acct covered
	while IFS= read -r acct; do
		[[ -n ${acct} ]] || continue
		data_covers "${acct}" && continue
		# Partiellement couvert : une entrée est SOUS ce compte. Nommer ce qui
		# est couvert, pas seulement que « ce n'est pas complet ».
		covered=""
		for e in "${srcs[@]}"; do
			[[ ${e} == "${acct}/"* ]] && covered+="${covered:+, }${e}"
		done
		if [[ -n ${covered} ]]; then
			log_warn "account ${acct##*/}: only ${covered} is covered by the data family; the rest of ${acct} is in no backup."
		else
			log_warn "account ${acct##*/}: ${acct} is in no backup (no DATA_PATHS entry covers it)."
		fi
		_backup_add_warning "coverage" "coverage of ${acct}" \
			"account ${acct##*/} is not fully covered by the data family."
	done < <(find "${home}" -mindepth 1 -maxdepth 1 -type d ! -name 'lost+found' -print 2>/dev/null | sort)
	return 0
}

# Active le compteur d'entrées pour la partie en cours : rsync écrit une ligne
# par élément traité dans ${PROGRESS_COUNT_FILE}, que le spinner relit. Un
# transfert dédupliqué ne circule presque pas en octets ; sans ce compteur,
# l'affichage resterait à zéro alors que des milliers d'entrées sont créées.
# Préfixe d'exécution de rsync : priorité CPU (toujours) et priorité d'E/S
# (facultative). ionice est une commande à part entière, pas une exclusivité de
# systemd — mais son effet dépend du scheduler du disque : avec mq-deadline ou
# BFQ il est honoré, avec « none » il ne fait rien.
_run_prefix() {
	local -a out=(nice -n "${CFG[NICENESS]:-10}")
	local -a ion=()
	if [[ -n ${CFG[IONICE_ARGS]:-} ]] && have_cmd ionice; then
		read -r -a ion <<<"${CFG[IONICE_ARGS]}"
		out+=(ionice "${ion[@]}")
	fi
	printf '%s\n' "${out[*]}"
}

_progress_count_enable() {
	local tag=$1
	if ((${OPT_DRY_RUN:-0} != 0)); then
		PROGRESS_COUNT_FILE=""
		return 0
	fi
	local dir
	dir=$(bsng_run_dir 2>/dev/null) || dir=""
	if [[ -z ${dir} ]]; then
		PROGRESS_COUNT_FILE=""
		return 0
	fi
	# nom unique par run : deux exécutions (ou un test parallèle) ne doivent pas
	# compter les entrées l'une de l'autre.
	# Le libellé porte le chemin complet de la source : sur un bac à sable ou un
	# home profond il dépasse NAME_MAX (255 octets) et la création échouait en
	# silence pour les parties data — « files written » disparaissait du bilan.
	# On garde donc un préfixe lisible et une empreinte du libellé entier.
	local safe
	safe=$(printf '%s' "${tag}" | tr -c 'A-Za-z0-9._-' '_')
	if ((${#safe} > 80)); then
		safe="${safe:0:63}-$(printf '%s' "${tag}" | cksum | cut -d' ' -f1)"
	fi
	PROGRESS_COUNT_FILE=${dir}/${safe}.count
	: >"${PROGRESS_COUNT_FILE}" 2>/dev/null || PROGRESS_COUNT_FILE=""
	return 0
}

backup_system() {
	local id=$1 prev=$2
	local dir
	dir=$(snap_dir "${id}")
	local src
	src=$(system_source)
	local src_arg
	src_arg=$(src_trailing_slash "${src}")
	_log_file INFO "system part destination: ${dir}/system"
# la référence est déjà dans le bloc de contexte : la répéter ici
	# doublait la ligne pour la même information

	# -a est posé ici, pas dans la configuration : sans lui --delete refuse de
	# démarrer (« does not work without --recursive ») et la sauvegarde meurt en
	# une seconde. Le laisser à l'utilisateur, c'était garantir le piège.
	local -a args=(-a --delete --numeric-ids --stats)
	local -a extra=()
	read -r -a extra <<<"$(_rsync_flags "${CFG[RSYNC_ARGS_SYSTEM]}")"
	args+=("${extra[@]}")
	args+=("--exclude-from=${CFG[EXCLUDE_SYSTEM]}")
	if ((${#SYSTEM_OVERLAP[@]} > 0)); then
		args+=("${SYSTEM_OVERLAP[@]}")
	fi
	if is_true "${CFG[LOG_EXCLUSIONS]:-true}"; then
		# une ligne par entrée cachée, donc par répertoire élagué — pas par fichier
		args+=(--debug=FILTER1)
	fi
	if ((${OPT_PROGRESS:-0} != 0)); then
		args+=(--info=progress2)
	fi
	# La destination ne doit jamais être incluse dans son propre snapshot. En
	# transport ssh, c'est le rsync DU SERVEUR qui applique les filtres : il faut
	# lui donner le chemin tel qu'il le voit, pas celui du montage.
	args+=("--exclude=${DEST_RAW}")
	if dest_is_remote; then
		local dest_srv
		dest_srv=$(dest_path "${DEST_RAW}")
		[[ ${dest_srv} == "${DEST_RAW}" ]] || args+=("--exclude=${dest_srv}")
	fi
	if dest_is_remote; then
		args+=("--rsync-path=$(dest_rsync_path)" -e "$(dest_ssh_cmd)" --stderr=errors)
	fi
	if [[ -n ${prev} ]]; then
		# --link-dest est résolu par le rsync du SERVEUR : il lui faut le chemin
		# qu'il connaît (SSH_PATH), pas celui du montage. Avec le chemin local, le
		# serveur ne trouvait pas la référence et RECOPIAIT tout — sans un mot.
		args+=("--link-dest=$(dest_path "$(snap_dir "${prev}")/system")")
	fi
	if ((${OPT_DRY_RUN:-0} == 0)); then
		if dest_is_remote; then
			# la destination du transfert se crée SUR le serveur (une seule fois :
			# rsync crée ensuite system/ à l'intérieur)
			repo_mkdir "$(snap_rel "${id}")" 700 ||
				die "${EX_BACKUP}" "cannot create snapshot on the server: $(dest_path "${dir}")"
		else
			mkdir -p -- "${dir}/system"
			snap_fix_modes "${dir}"
		fi
	fi
	_progress_count_enable "${id}-system"
	if [[ -n ${PROGRESS_COUNT_FILE} ]]; then
		args+=("--log-file=${PROGRESS_COUNT_FILE}" "--log-file-format=%i")
	fi
	local prc=0 tgt
	tgt=$(dest_target "${dir}/system")
	local -a run=()
	read -r -a run <<<"$(_run_prefix)"
	_rsync_part "system backup of ${src}" "rsync ${src} → ${dir}/system" "${run[@]}" rsync "${args[@]}" "${src_arg}" "${tgt}/" || prc=$?
	if ((prc != 0)); then
		return "${prc}"
	fi
	if ((${OPT_DRY_RUN:-0} == 0)); then
		ui_run_with_spinner "exclusion survey (system part)" \
			_backup_exclusions_report "${src}" "system part" "${dir}"
		# Le relevé tourne dans un sous-shell (le suivi le lance en tâche de
		# fond) : sa mise à jour d'EXCL_READ y est perdue. Sans ce point
		# d'ancrage dans le père, le relevé suivant relisait tout le journal :
		# la partie data recomptait les exclusions de la partie system,
		# et du recevait des chemins absents de sa racine (relevé des tailles
		# en échec).
		EXCL_READ=$(wc -l <"${RSYNC_LOG}" 2>/dev/null) || EXCL_READ=0
	fi
}

# Répertoires de compilation marqués par leur propre outil (CACHEDIR.TAG, écrit
# par cargo dans target/). Les exclure est sûr : ils ne contiennent que du
# dérivé. Une liste statique ne peut pas le dire — un motif "target/" exclurait
# aussi un dossier nommé target qui contiendrait de vraies données. D'où ce
# balayage borné, qui ne retient que les répertoires réellement marqués et rend
# leur chemin relatif à la source : l'appelant en fait des options rsync ancrées
# à la racine du transfert, et peut les nommer à l'utilisateur.
_marked_build_excludes() {
	local src=$1 depth=${2:-6}
	local d rel
	while IFS= read -r -d '' d; do
		[[ -f ${d}/CACHEDIR.TAG ]] || continue
		rel=${d#"${src}"}
		printf '%s\n' "${rel#/}"
	done < <(find "${src}" -maxdepth "${depth}" -type d -name target -print0 2>/dev/null)
}

backup_data() {
	local id=$1 prev=$2
	local dir
	dir=$(snap_dir "${id}")
	local -a srcs=()
	mapfile -t srcs < <(config_sources)

	local src rel dest
	local -i src_seen=0
	for src in "${srcs[@]}"; do
		if ((src_seen > 0)); then
			ui_blank
		fi
		src_seen=$((src_seen + 1))
		if [[ ${src} == "/" ]]; then
			die "${EX_USAGE}" "source / belongs to the 'system' family, not to 'data'."
		fi
		if ! rel=$(source_rel "${src}"); then
			die "${EX_USAGE}" "data path outside DATA_ROOT ($(data_root_path)): ${src}"
		fi
		dest=${dir}/${rel}
		_log_file INFO "data part destination: ${dest}"

		local -a args=(-a --delete --numeric-ids --stats)
		local -a extra=()
		read -r -a extra <<<"$(_rsync_flags "${CFG[RSYNC_ARGS_DATA]}")"
		args+=("${extra[@]}")
		if ((${OPT_PROGRESS:-0} != 0)); then
			args+=(--info=progress2)
		fi
		if [[ -f ${CFG[EXCLUDE_DATA]} ]]; then
			args+=("--exclude-from=${CFG[EXCLUDE_DATA]}")
		else
			log_warn_row "exclusion list missing" "${CFG[EXCLUDE_DATA]}"
		fi
		if is_true "${CFG[LOG_EXCLUSIONS]:-true}"; then
			args+=(--debug=FILTER1)
		fi
		local -a marked=()
		if is_true "${CFG[EXCLUDE_BUILD_DIRS]:-true}"; then
			mapfile -t marked < <(_marked_build_excludes "${src}")
		fi
		if ((${#marked[@]} > 0)); then
			local m listed=""
			for m in "${marked[@]}"; do
				args+=("--exclude=/${m}/")
				listed+="${listed:+, }${m}"
			done
			# nommer ce qui est écarté : un compte seul ne dit pas à l'utilisateur
			# ce qui vient de sortir de la sauvegarde
			_run_ctx "build artifacts excluded (CACHEDIR.TAG)" \
				"$(plural "${#marked[@]}" directory directories) — ${listed}"
		fi
		if [[ -n ${prev} ]]; then
			args+=("--link-dest=$(dest_path "$(snap_dir "${prev}")/${rel}")")
		fi
		if dest_is_remote; then
			args+=("--rsync-path=$(dest_rsync_path)" -e "$(dest_ssh_cmd)" --stderr=errors)
		fi
		if ((${OPT_DRY_RUN:-0} == 0)); then
			if dest_is_remote; then
				# « closed » : l'arbre d'une partie est une donnée, le groupe des
				# journaux n'a rien à y faire (en local, snap_fix_modes le met en 2700).
				repo_mkdir "$(snap_rel "${id}")/${rel}" 700 closed ||
					die "${EX_BACKUP}" "cannot create part on the server: $(dest_path "${dest}")"
			else
				mkdir -p -- "${dest}"
				snap_fix_modes "${dir}"
			fi
		fi
		_progress_count_enable "${id}-data-${src}"
		if [[ -n ${PROGRESS_COUNT_FILE} ]]; then
			args+=("--log-file=${PROGRESS_COUNT_FILE}" "--log-file-format=%i")
		fi
		local prc=0 tgt
		tgt=$(dest_target "${dest}")
		local -a run=()
		read -r -a run <<<"$(_run_prefix)"
		_rsync_part "data backup of ${src}" "rsync ${src} → ${dest}" "${run[@]}" rsync "${args[@]}" "$(src_trailing_slash "${src}")" "${tgt}/" || prc=$?
		if ((prc != 0)); then
			return "${prc}"
		fi
		if ((${OPT_DRY_RUN:-0} == 0)); then
			ui_run_with_spinner "exclusion survey (data part)" \
				_backup_exclusions_report "${src}" "data part" "${dir}"
			# Même raison que pour la partie system : le compteur de lignes
			# lues doit être ancré dans le père, pas dans le sous-shell du suivi.
			EXCL_READ=$(wc -l <"${RSYNC_LOG}" 2>/dev/null) || EXCL_READ=0
		fi
	done
}

# Répertoires où l'on cherche des capacités (setcap). L'attribut ne peut vivre
# que sur un exécutable : on borne donc le parcours aux emplacements de
# binaires plutôt qu'à l'arbre entier — mesuré sur un poste de bureau,
# `getcap -r /` ne termine pas en 120 s quand la liste bornée prend 0,1 s.
# Sont ajoutés : les binaires du poste (~/.local/bin, ~/bin) et les répertoires
# visibles des comptes sauvegardés, mais pas ~/.local/share/containers (couches
# d'images podman, chemins à hachage éphémère) ni ~/.cache (jetable).
_capability_dirs() {
	local base
	base=$(system_source)
	base=${base%/}
	local -a dirs=(
		/usr/bin /usr/sbin /usr/lib /usr/libexec
		/usr/local/bin /usr/local/sbin /bin /sbin /opt
	)
	local -a homes=()
	local h d s
	# La racine système n'est un compte que si elle en porte les marques ; sinon (racine
	# d'un système) ses enfants visibles seraient /usr, /var, /media… c'est-à-dire
	# une bonne partie du disque, destination de sauvegarde comprise
	if [[ -n ${base} && ( -d ${base}/.config || -d ${base}/.local ) ]]; then
		homes+=("${base}")
	fi
	for h in "${base}/home"/* "${base}/root"; do
		[[ -d ${h} ]] && homes+=("${h}")
	done
	# Les entrées de DATA_PATHS, RÉSOLUES : la racine (ses enfants sont des
	# comptes) ou directement le compte : un répertoire portant .config ou
	# .local est un compte.
	local -a dsrcs=()
	mapfile -t dsrcs < <(config_sources)
	for s in "${dsrcs[@]}"; do
		if [[ ! -d ${s} ]]; then
			continue
		elif [[ -d ${s}/.config || -d ${s}/.local ]]; then
			homes+=("${s}")
		else
			while IFS= read -r h; do
				[[ -n ${h} ]] && homes+=("${h}")
			done < <(find "${s}" -maxdepth 1 -mindepth 1 -not -name '.*' -type d 2>/dev/null)
		fi
	done
	for h in "${homes[@]}"; do
		dirs+=("${h}/.local/bin" "${h}/bin")
		while IFS= read -r d; do
			[[ -n ${d} ]] && dirs+=("${d}")
		done < <(find "${h}" -maxdepth 1 -mindepth 1 -not -name '.*' -type d 2>/dev/null)
	done
	for d in ${CFG[CAP_ROOTS]:-}; do
		dirs+=("${d}")
	done
	for d in "${dirs[@]}"; do
		case ${d} in
		*/containers/storage | */containers/storage/* | */.cache | */.cache/*) continue ;;
		esac
		[[ -d ${d} ]] && printf '%s\n' "${d}"
	done | awk '!seen[$0]++'
}

_meta_write() {
	# `out` est aussi un tableau dans _run_prefix : nom distinct, pour que le
	# linter (et un lecteur) ne confondent pas les deux.
	local outfile=$1
	shift
	"$@" >"${outfile}" 2>/dev/null
}

# systemctl --user d'un compte. En root on passe par runuser (le bus est celui
# de l'utilisateur, pas le nôtre) ; hors root, seulement pour son propre compte.
_meta_user_systemctl() {
	local u=$1 d=$2
	shift 2
	if ((EUID == 0)); then
		runuser -u "${u}" -- env XDG_RUNTIME_DIR="${d}" systemctl --user "$@"
	elif [[ ${u} == "${USER:-}" ]]; then
		env XDG_RUNTIME_DIR="${d}" systemctl --user "$@"
	else
		return 1
	fi
}

# Relevé des minuteries d'un bus systemd, toujours en deux fichiers :
#   <base>.list   ce qui existe et ce qui est activé (list-timers + list-unit-files)
#   <base>.units  le contenu des unités activées (systemctl cat)
# $1 = chemin de base, $2... = la commande systemctl à utiliser (« systemctl »
# pour le système, « _meta_user_systemctl <compte> <runtime-dir> » pour un compte).
# Affiche le nombre d'unités activées.
_meta_timers_dump() {
	local base=$1
	shift
	local -a run=("$@")
	local tu
	{
		printf '### list-timers --all\n'
		"${run[@]}" list-timers --all --no-pager 2>/dev/null
		printf '\n### list-unit-files --type=timer\n'
		"${run[@]}" list-unit-files --type=timer --no-pager 2>/dev/null
	} >"${base}.list" 2>/dev/null || true
	{
		while read -r tu; do
			[[ -n ${tu} ]] || continue
			printf '\n### %s\n' "${tu}"
			"${run[@]}" cat --no-pager "${tu}" 2>/dev/null
		done < <("${run[@]}" list-unit-files --type=timer --state=enabled --no-legend --no-pager 2>/dev/null |
			awk '{ print $1 }')
	} >"${base}.units" 2>/dev/null || true
	"${run[@]}" list-unit-files --type=timer --state=enabled --no-legend --no-pager 2>/dev/null | wc -l
}

backup_meta() {
	local id=$1
	local dir meta
	dir=$(snap_dir "${id}")
	meta=${dir}/meta
	local meta_stage=0
	if dest_is_remote; then
		# Les métadonnées sont COLLECTÉES ici (commandes locales) : elles
		# s'écrivent dans le répertoire volatil du run, puis rejoignent le dépôt
		# par le transport. Écrire directement dans ${dir} demanderait un montage.
		meta=${run_dir}/meta
		meta_stage=1
		mkdir -p -- "${meta}"
	fi
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "collecting system metadata into ${meta}"
		return 0
	fi
	mkdir -p -- "${meta}"

	# Emplacement exact de la partie : « hôte:chemin » en ssh (la référence
	# utilisable telle quelle), le chemin local sinon. Le montage seul ne dit
	# pas où le dossier vit quand les deux vues diffèrent.
	_run_ctx "system metadata backup" "$(dest_target "${meta}")"

	# Fichiers système utiles. La racine système est verrouillée sur « / » : pour
	# sauvegarder un système à l'arrêt, on entre dedans par chroot et on lance
	# l'outil là — les relevés ci-dessous décrivent alors le bon système.
	if [[ -f /etc/os-release ]]; then
		# /etc/os-release est un lien vers ../usr/lib/os-release : copié tel quel,
		# il arrive cassé (le lien est relatif à meta/, où usr/ n'existe pas).
		# On veut le CONTENU, pas le lien.
		cp -L -- /etc/os-release "${meta}/os-release.txt" 2>/dev/null || true
	fi
	if [[ -f /etc/fstab ]]; then
		cp -L -- /etc/fstab "${meta}/fstab.txt" 2>/dev/null || true
	fi
	if [[ -f /etc/crypttab ]]; then
		cp -L -- /etc/crypttab "${meta}/crypttab.txt" 2>/dev/null || true
	fi

	if have_cmd lsblk; then
		_meta_write "${meta}/disks.txt" lsblk -f || log_warn "lsblk unavailable, disk list skipped"
		# La PILE de stockage, pas seulement les partitions : TYPE dit si le point
		# de montage repose sur une partition simple, un volume LVM, un conteneur
		# LUKS ou une grappe RAID. C'est ce qui permet à la restauration de dire
		# « il faudra recréer les volumes » au lieu de le laisser découvrir.
		_meta_write "${meta}/storage.txt" lsblk -bno NAME,TYPE,FSTYPE,SIZE,MOUNTPOINT ||
			log_warn "storage stack not surveyed: the restore will not know whether the system ran on LVM or LUKS"
	fi
	# La RÉALITÉ des montages, pas l'intention de l'fstab : c'est elle qui porte
	# les options qui décident du sous-volume btrfs (subvol=) et de la compression.
	# Un fstab et un findmnt divergent sans que personne ne s'en aperçoive.
	if have_cmd findmnt; then
		findmnt -rno TARGET,SOURCE,FSTYPE,OPTIONS 2>/dev/null >"${meta}/mounts.txt" || true
	fi
	if have_cmd btrfs; then
		mkdir -p -- "${meta}/btrfs"
		: >"${meta}/btrfs/subvolumes.txt"
		: >"${meta}/btrfs/mountpoints.txt"
		# La topologie par point de montage : les identifiants de sous-volume
		# n'ont de sens que relativement au système de fichiers btrfs qui les porte.
		local _mp
		while IFS= read -r _mp; do
			[[ -n ${_mp} ]] || continue
			printf '%s\n' "${_mp}" >>"${meta}/btrfs/mountpoints.txt"
			printf '### %s\n' "${_mp}" >>"${meta}/btrfs/subvolumes.txt"
			btrfs subvolume list -u -g -o -t -- "${_mp}" >>"${meta}/btrfs/subvolumes.txt" 2>/dev/null || true
		done < <(findmnt -rno TARGET,FSTYPE 2>/dev/null | awk '$2 == "btrfs" { print $1 }')
		btrfs filesystem show >"${meta}/btrfs/filesystems.txt" 2>/dev/null || true
		btrfs subvolume get-default / >"${meta}/btrfs/default.txt" 2>/dev/null || true
	fi
	if have_cmd ps; then
		ps -eo pid,ppid,user,rss,pcpu,pmem,args --sort=-rss 2>/dev/null | cut -c1-200 >"${meta}/processes.list" || true
	fi
	ls -alh -- / >"${meta}/root-files.list" 2>/dev/null || true

	# crontabs
	mkdir -p -- "${meta}/cron"
	if have_cmd crontab; then
		crontab -l >"${meta}/cron/crontab-root.txt" 2>/dev/null || rm -f -- "${meta}/cron/crontab-root.txt"
	fi
	[[ -f /etc/crontab ]] && cp -L -- /etc/crontab "${meta}/cron/crontab-system.txt" 2>/dev/null || true
	if [[ -d /etc/cron.d ]]; then
		cp -rL -- /etc/cron.d "${meta}/cron/cron.d" 2>/dev/null || true
	fi
	local user
	while IFS= read -r user; do
		[[ -n ${user} ]] || continue
		crontab -l -u "${user}" >"${meta}/cron/crontab-${user}.txt" 2>/dev/null || rm -f -- "${meta}/cron/crontab-${user}.txt"
	done < <(system_users)

	# paquets
	mkdir -p -- "${meta}/packages"
	local distro=""
	if [[ -f /etc/os-release ]]; then
		# shellcheck source=/dev/null
		distro=$(. /etc/os-release && printf '%s' "${ID:-}")
	fi
	case ${distro} in
	arch | archarm | arch32 | endeavouros | manjaro | garuda | biglinux | artix)
		if have_cmd pacman; then
			pacman -Qe >"${meta}/packages/pacman-explicit.list" 2>/dev/null || true
			pacman -Q >"${meta}/packages/pacman-all.list" 2>/dev/null || true
			pacman -Qm >"${meta}/packages/pacman-foreign.list" 2>/dev/null || true
		fi
		;;
	debian | ubuntu | linuxmint | mx | zorin | pop)
		if have_cmd dpkg; then
			dpkg-query -W -f='${Package}\t${Version}\n' >"${meta}/packages/dpkg.list" 2>/dev/null || true
		fi
		;;
	fedora | rhel | centos | rocky | almalinux)
		if have_cmd rpm; then
			rpm -qa | sort >"${meta}/packages/rpm.list" 2>/dev/null || true
		fi
		;;
	opensuse* | sles)
		if have_cmd rpm; then
			rpm -qa | sort >"${meta}/packages/rpm.list" 2>/dev/null || true
		fi
		;;
	*)
		log_warn "unrecognized distribution (${distro:-?}): package list skipped"
		;;
	esac
	# flatpak est relevé par compte dans _pkg_inventory_user (installation
	# utilisateur propre à chaque compte).

# capacités de fichier (setcap) : NFS ne sait pas les stocker, l'archive les
	# garde, et cette liste est rejouée par `restore` (restore_capabilities),
	# qui préfixe les chemins par le dossier de restauration.
	# Récursion bornée aux emplacements de binaires : 'getcap -r /' parcourrait
	# tout le système (des millions de fichiers) à chaque sauvegarde.
	if have_cmd getcap; then
		local -a capdirs=()
		mapfile -t capdirs < <(_capability_dirs)
		if ((${#capdirs[@]} > 0)); then
			# getcap -r parcourt chaque répertoire en entier : indicateur obligatoire.
			ui_run_with_spinner "file capability survey" \
				sh -c 'getcap -r "$@" 2>/dev/null | sort -u >"$1"' _ "${meta}/capabilities.txt" "${capdirs[@]}" || true
		fi
		if [[ -s ${meta}/capabilities.txt ]]; then
			_run_ctx "file capabilities" "$(plural "$(wc -l <"${meta}/capabilities.txt")" binary binaries)"
		else
			rm -f -- "${meta}/capabilities.txt"
		fi
	fi

	# SELinux : on ne relève PAS l'étiquette de chaque fichier — des centaines de
	# milliers de lignes sur une Fedora, et c'est la politique qui les recalcule
	# (restorecon). On relève seulement ce qu'elle ne sait pas reconstruire : les
	# règles locales (fcontext personnalisés, booléens, ports), qui tiennent en
	# quelques lignes.
	if selinux_enabled; then
		mkdir -p -- "${meta}/selinux"
		{
			printf 'enforce=%s\n' "$(getenforce 2>/dev/null || cat "${SELINUX_FS:-/sys/fs/selinux}/enforce" 2>/dev/null || printf '?')"
			printf 'policyvers=%s\n' "$(cat "${SELINUX_FS:-/sys/fs/selinux}/policyvers" 2>/dev/null || printf '?')"
			printf 'generated_utc=%s\n' "$(now_utc)"
		} >"${meta}/selinux/status.txt"
		if have_cmd semanage; then
			semanage export >"${meta}/selinux/semanage.txt" 2>/dev/null || rm -f -- "${meta}/selinux/semanage.txt"
		fi
		if [[ -s ${meta}/selinux/semanage.txt ]]; then
			_run_ctx "SELinux rules" "$(plural "$(wc -l <"${meta}/selinux/semanage.txt")" "local rule recorded" "local rules recorded") in meta/selinux/semanage.txt (labels recomputed by restorecon)"
		else
			_run_ctx "SELinux" "labels not stored, restorecon recomputes them on restore"
		fi
	fi

	# outils installés via mise : la configuration demande « latest », donc ce
	# relevé est la seule trace des versions réellement en place
	_backup_packages_tools "${meta}"
	_backup_shell_env "${meta}"

	# services et minuteries systemd
	if have_cmd systemctl; then
		local sd="${meta}/systemd"
		mkdir -p -- "${sd}"
		systemctl list-unit-files --type=service --no-pager >"${sd}/services-system.txt" 2>/dev/null || true
		systemctl list-units --type=service --state=running --no-pager >"${sd}/running-system.txt" 2>/dev/null || true
		# Minuteries : la liste dit ce qui doit tourner, le contenu des unités dit
		# comment. Même découpage pour le système et pour chaque compte, sinon il
		# faut se rappeler laquelle des deux formes on regarde.
		local -i ntim=0
		ntim=$(_meta_timers_dump "${sd}/timers-system" systemctl) || ntim=0
		if ((ntim > 0)); then
			_run_ctx "systemd timers (system)" "$(plural "${ntim}" "unit enabled" "units enabled")"
		fi
		# Les minuteries --user vivent sur le bus de chaque compte : depuis root
		# on passe par XDG_RUNTIME_DIR, sinon on ne voit que celles de root.
		local d uid u
		for d in /run/user/*; do
			[[ -d ${d} ]] || continue
			uid=${d##*/}
			u=$(getent passwd "${uid}" 2>/dev/null | cut -d: -f1) || u=""
			[[ -n ${u} && ${u} != root ]] || continue
			local -i nut=0
			nut=$(_meta_timers_dump "${sd}/timers-user-${u}" _meta_user_systemctl "${u}" "${d}") || nut=0
			if ((nut > 0)); then
				_run_ctx "systemd timers (${u})" "$(plural "${nut}" "unit enabled" "units enabled")"
			fi
		done
	fi
	# Un lien cassé dans meta/ ne se restaure pas et ne dit rien de la machine :
	# c'est un artefact mort, pas une métadonnée. On le signale plutôt que de le
	# livrer en silence (os-release.txt l'a été pendant plusieurs runs).
	local broken
	broken=$(find "${meta}" -xtype l -printf '%P ' 2>/dev/null | head -c 200) || broken=""
	if [[ -n ${broken} ]]; then
		log_warn "broken links in meta/ (copied as is): ${broken}"
	fi

	# empreinte du run
	{
		printf 'generated_utc=%s\n' "$(now_utc)"
		printf 'hostname=%s\n' "${HOST_RAW}"
		printf 'tool=%s\n' "${BSNG_APP}"
		printf 'version=%s\n' "${BSNG_VERSION}"
	} >"${meta}/run-info.txt"

	# Volume du dossier meta/. Les métadonnées ne passent pas par rsync : sans
	# cette mesure, « données écrites » ne décrirait que system/data et
	# laisserait croire que le run n'a presque rien écrit.
	BACKUP_META_BYTES=$(dest_size_bytes "${meta}" 2>/dev/null) || BACKUP_META_BYTES=0
	[[ ${BACKUP_META_BYTES} =~ ^[0-9]+$ ]] || BACKUP_META_BYTES=0

	if ((meta_stage != 0)); then
		repo_put_tree "${meta}" "$(snap_rel "${id}")/meta" || {
			log_error "cannot store the meta part: $(dest_path "${dir}/meta")"
			return 1
		}
	fi
	return 0
}

# Métadonnées de l'arbre data : un RÉSUMÉ, pas la collection système (paquets,
# btrfs, SELinux décrivent la machine, pas les arbres de données). Un fichier
# meta/summary.env est OBLIGATOIRE : un zéro est une information, une absence
# est un défaut.
backup_meta_data() {
	local id=$1
	local -a srcs=()
	mapfile -t srcs < <(config_sources)
	local -i trees=${#srcs[@]} i=1
	local collected=ok src trel
	for src in "${srcs[@]}"; do
		# Un arbre hors de DATA_ROOT n'a pas de chemin dans le snapshot : la
		# collection est partielle, et le résumé le dit (COLLECTED=partial).
		if ! trel=$(source_rel "${src}"); then
			collected=partial
			continue
		fi
		if ! repo_dir_exists "$(snap_rel "${id}")/${trel}"; then
			collected=partial
		fi
	done
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "collecting data metadata into $(dest_path "$(snap_dir "${id}")/meta")"
		return 0
	fi
	local stage
	stage=$(mktemp -d) || die "${EX_BACKUP}" "cannot create temporary directory"
	{
		printf 'COLLECTED=%s\n' "${collected}"
		printf 'TREES=%s\n' "${trees}"
		printf 'GENERATED_UTC=%s\n' "$(now_utc)"
		printf 'TOOL=%s\n' "${BSNG_APP}"
		printf 'VERSION=%s\n' "${BSNG_VERSION}"
		for src in "${srcs[@]}"; do
			printf 'TREE_%s=%s\n' "${i}" "${src}"
			i=$((i + 1))
		done
	} >"${stage}/summary.env"
	# La racine du snapshot est écrite à côté du résumé : à la restauration, la
	# destination se déduit d'elle. Sans ce fichier, un snapshot data ne dit pas
	# d'où viennent ses arbres — deviner /home serait faux dès le premier
	# DATA_ROOT=/srv.
	{
		printf 'DATA_ROOT=%s\n' "$(data_root_recorded)"
		printf 'DATA_PATHS=%s\n' "${CFG[DATA_PATHS]:-}"
	} >"${stage}/root.conf"
	repo_put_tree "${stage}" "$(snap_rel "${id}")/meta" || {
		rm -rf -- "${stage}"
		log_error "cannot store the data metadata: $(dest_path "$(snap_dir "${id}")/meta")"
		return 1
	}
	rm -rf -- "${stage}"
	_run_ctx "data metadata" "$(plural "${trees}" tree trees) recorded (TREES=${trees}, COLLECTED=${collected})"
	return 0
}

# Calcule les empreintes d'un snapshot.
#   <dir> <mode:full|random> <budget en octets>
# en mode random : tirage au hasard jusqu'à épuisement du BUDGET, avec un
# plafond par fichier — le coût ne dépend ni de la taille du snapshot ni de ce
# que le hasard tire. Boucle bash plutôt qu'awk : pas de question de portabilité
# sur printf "%s\0" selon l'implémentation (mawk en Debian, gawk ailleurs).
_checksums_compute() {
	local dir=$1 mode=$2
	local -i budget=${3:-0} cap=33554432 total=0 size=0
	cd -- "${dir}" || return 1
	if [[ ${mode} == random ]]; then
		local path
		{
			while IFS=$'\t' read -r -d '' size path; do
				((size > cap)) && continue
				((total + size > budget)) && break
				printf '%s\0' "${path}"
				total=$((total + size))
			done < <(find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*.tmp' \
				-printf '%s\t%p\0' | shuf -z)
		} | sort -z | xargs -0 -r sha256sum
		return
	fi
	find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*.tmp' -print0 |
		sort -z | xargs -0 -r sha256sum
}

# Calcule checksums.sha256 à la racine du snapshot (chemins relatifs, triés).
# Coût : lecture complète du snapshot. À la demande (CHECKSUMS ou --checksums).
backup_checksums() {
	local id=$1 mode=${2:-full} dir tmp
	# Budget d'octets pour l'échantillon : le coût ne dépend ni de la taille du
	# snapshot ni de ce que le hasard tire. 0 = tout lire, donc « full ».
	local -i budget=0
	if mode_is_random=${2:-full}; [[ ${mode} == random ]]; then
		budget=$(parse_bytes "${CFG[CHECKSUM_SAMPLE]:-512M}") || budget=0
		((budget == 0)) && mode=full
	fi
	unset -v mode_is_random
	if dest_is_remote; then
		# En ssh, le calcul tourne SUR le serveur (bsng-verify) : la lecture se fait
		# sur son disque, aucune donnée ne remonte. Sans l'assistant, on refuse en
		# le nommant — un snapshot sans empreintes doit se savoir.
		dir=$(snap_dir "${id}")
		local -a extra=()
		[[ ${mode} == random ]] && extra=(--budget "${budget}")
		local hout hrc=0
		hout=$(dest_verify_helper record "$(dest_path "${dir}")" "${extra[@]}" 2>&1) || hrc=$?
		if ((hrc != 0)) || [[ ${hout} != *CHECKED=* ]]; then
			die "${EX_BACKUP}" "checksums impossible over ssh: ${DEST_VERIFY_HELPER} returned ${hrc} (${hout:-no message}). Install the helper on the server: sudo bash prepare-nas.sh --apply (or disable CHECKSUMS)."
		fi
		local hcount
		hcount=$(printf '%s\n' "${hout}" | sed -n 's/^CHECKED=//p' | head -1)
		if [[ ${mode} == random ]]; then
			_run_ctx "SHA-256 checksums" "$(plural "${hcount}" file) (sample, computed on the server)"
		else
			_run_ctx "SHA-256 checksums" "$(plural "${hcount}" file) (computed on the server)"
		fi
		return 0
	fi
	dir=$(snap_dir "${id}")
	tmp="${dir}/.checksums.$$.tmp"
	case ${mode} in
	random) log_info "computing SHA-256 checksums on a sample capped at $(fmt_bytes "${budget}") (CHECKSUMS=random)" ;;
	*) log_info "computing SHA-256 checksums of the snapshot (full read)" ;;
	esac
	if ! ui_run_with_spinner "SHA-256 checksums of the snapshot" \
		_checksums_compute "${dir}" "${mode}" "${budget}" >"${tmp}"; then
	rm -f -- "${tmp}"
		log_warn "checksum computation failed"
		return 1
	fi
	mv -f -- "${tmp}" "${dir}/checksums.sha256"
	local count
	count=$(wc -l <"${dir}/checksums.sha256" | tr -d ' ')
	if [[ ${mode} == random ]]; then
		_run_ctx "SHA-256 checksums" "$(plural "${count}" file) (sample)"
	else
		_run_ctx "SHA-256 checksums" "$(plural "${count}" file)"
	fi
	return 0
}

# Retire les snapshots incomplets du run, dans TOUS les arbres où il a écrit :
# un run qui échoue côté data ne doit pas laisser derrière lui un snapshot
# système sans données, ni l'inverse.
backup_cleanup_failed() {
	local id=$1 fam dir
	for fam in "${SNAP_FAMILIES[@]}"; do
		# Pose explicite : la suppression se fait dans CET arbre.
		SNAP_FAMILY=${fam}
		dir=$(snap_dir "${id}")
		[[ ${dir} == "${SNAP_ROOT}/"* ]] || continue
		repo_dir_exists "$(snap_rel "${id}")" || continue
		local rc=0
		ui_run_with_spinner "removing the incomplete snapshot ${fam}/${id}" \
			dest_rm_tree "${dir}" || rc=$?
		if ((rc != 0)); then
			log_error "removal failed: ${dir} (code ${rc}) — remove it by hand"
			continue
		fi
		log_warn_row "incomplete snapshot removed" "$(dest_path "${dir}")"
	done
	return 0
}

# Crée le dossier du snapshot DANS L'ARBRE COURANT (SNAP_FAMILY déjà posé) et
# son logs/. En ssh c'est le dépôt qui crée (rsync --mkpath), jamais un mkdir
# sur un montage ; en local, mkdir + les droits habituels, posés tout de suite.
_make_snap_dirs() {
	local id=$1 dir
	dir=$(snap_dir "${id}")
	if dest_is_remote; then
		repo_mkdir "$(snap_rel "${id}")/logs" 700 ||
			die "${EX_BACKUP}" "cannot create snapshot on the server: $(dest_path "${dir}")"
	else
		mkdir -p -- "${dir}/logs"
		snap_fix_modes "${dir}"
	fi
	return 0
}

# Écrit UNE famille DANS L'ARBRE COURANT (SNAP_FAMILY déjà posé par
# l'appelant). $1 = id, $2 = référence --link-dest, $3 = famille.
#
# Les métadonnées ne sont pas une partie : elles sont TOUJOURS collectées, et
# rattachées à la famille qu'elles décrivent — la machine (paquets, btrfs,
# SELinux, services) pour system, un simple résumé pour data. Un snapshot sans
# métadonnées serait un défaut, pas une variante.
_backup_run_parts() {
	local id=$1 prev=$2 fam=$3
	case ${fam} in
	system) backup_system "${id}" "${prev}" || return $? ;;
	data) backup_data "${id}" "${prev}" || return $? ;;
	*) die "${EX_USAGE}" "unknown family: ${fam} (expected: system, data)" ;;
	esac
	# Une ligne vide : chaque bloc (transfert + relevé des exclusions, puis
	# métadonnées) se lit séparément. Sans elle, la ligne d'exclusions colle au
	# premier message des métadonnées.
	ui_blank
	if [[ ${fam} == "data" ]]; then
		backup_meta_data "${id}" || return $?
	else
		backup_meta "${id}" || return $?
	fi
	return 0
}

cmd_backup() {
	# Root n'est pas une formalité : sans lui /etc/shadow est illisible, les
	# capacités (security.capability) et les xattrs ne sont pas relevés, et
	# « btrfs subvolume list » répond « Operation not permitted ». La sauvegarde
	# serait alors incomplète SANS le dire — exactement ce que ce dépôt refuse.
	# Chaque famille en dépend, et ses métadonnées avec elle.
	if ((EUID != 0)) && [[ ${BSNG_TESTING:-0} != 1 ]]; then
		die "${EX_CONFIG}" "backup must run as root: without it /etc/shadow, capabilities, xattrs and the btrfs topology are not collected (sudo or pkexec)."
	fi
	need_cmd rsync
	need_cmd findmnt
	need_cmd flock

	# Commande qui écrit : elle peut convertir un ancien
	# DEST_TRANSPORT=local, une fois, dans le fichier de configuration.
	export BSNG_CONFIG_MIGRATE=1
	ctx_load
	# Une sauvegarde ratée ne se signalait que par un code de sortie : personne
	# ne le lit quand le run est lancé par un minuteur. Le piège est armé dès
	# que la configuration est connue (donc EMAIL), pour couvrir aussi les
	# échecs d'identité et de transport — montage absent, disque différent, ssh
	# injoignable — et pas seulement le préflight et le transfert. BSNG_RUN_OK
	# n'est posé qu'à la toute fin ; BSNG_RUN_ID n'existe pas encore, l'alerte
	# dit « inconnu » et n'imprime pas de journal.
	BSNG_MAIL_ARMED=1
	trap '_backup_exit' EXIT
	trap '_backup_on_signal INT' INT
	trap '_backup_on_signal TERM' TERM
	dest_verify_identity

	# Sans --only explicite, ce sont les interrupteurs de la configuration
	# qui décident des familles à produire — et elles sont DEUX, avec leurs
	# métadonnées, qui ne se demandent pas.
	if [[ -z ${OPT_ONLY_RAW} ]]; then
		local -a conf_fams=()
		if is_true "${CFG[BACKUP_SYSTEM]}"; then
			conf_fams+=(system)
		fi
		if is_true "${CFG[BACKUP_DATA]}"; then
			conf_fams+=(data)
		fi
		OPT_PARTS=$(printf '%s\n' "${conf_fams[*]}")
	fi

	# Les entrées de DATA_PATHS sont des faits du DISQUE : on les contrôle
	# maintenant, avant d'écrire quoi que ce soit, et seulement si la famille data
	# est de ce run. Un volume débranché fait donc échouer LA sauvegarde, pas
	# l'inventaire des sauvegardes déjà faites.
	if [[ -n ${OPT_PARTS} ]] && grep -qx 'data' <<<"${OPT_PARTS}"; then
		local -a src_errs=()
		mapfile -t src_errs < <(data_paths_check_sources)
		if ((${#src_errs[@]} > 0)); then
			local e
			for e in "${src_errs[@]}"; do
				log_error "${e}"
			done
			die "${EX_CONFIG}" "no data written: $(plural "${#src_errs[@]}" "entry" "entries") unusable (DATA_ROOT, DATA_PATHS)"
		fi
	fi

	local -i dry=${OPT_DRY_RUN:-0}
	local started started_local
	started=$(now_utc)
	started_local=$(now_local)

	local id base
	base=$(snap_new_id "${OPT_TAG}")
	id=${base}
	# deux exécutions dans la même seconde (test, automatisation) ne doivent
	# pas se marcher dessus : suffixe incrémental tant que le dossier existe.
	local -i collision=0
	# L'identifiant doit être libre dans LES DEUX arbres : c'est lui qui nomme
	# les deux snapshots du run. Existence par le dépôt (pas un test local :
	# en ssh, le montage n'existe pas).
	while repo_dir_exists "snapshots/system/${id}" || repo_dir_exists "snapshots/data/${id}"; do
		collision=$((collision + 1))
		id="${base}-${collision}"
	done
	# Repli local des exclusions : chemin du snapshot système (les journaux,
	# eux, vivent dans LOG_DIR et sont recopiés dans chaque arbre).
	SNAP_FAMILY=system
	local dir
	dir=$(snap_dir "${id}")
	# Journaux et fichiers volatils : en local pendant le run, livrés à la fin.
	# Repli sur le dépôt si le répertoire de run n'est pas inscriptible.
	local run_dir=""
	if ((dry == 0)); then
		run_dir=$(bsng_run_dir) || run_dir=""
	fi
	if [[ -n ${run_dir} ]]; then
		BSNG_LOG_LOCAL=${run_dir}/${id}.log
		BSNG_EXCL_LOCAL=${run_dir}/${id}.exclusions.txt
		RSYNC_LOG=${run_dir}/${id}.rsync.log
	else
		BSNG_LOG_LOCAL=${LOG_DIR}/${id}.log
		BSNG_EXCL_LOCAL=${dir}/logs/exclusions.txt
		RSYNC_LOG=${LOG_DIR}/${id}.rsync.log
	fi
	# identifiant figé : l'alerte d'échec (piège EXIT) le cite
	BSNG_RUN_ID=${id}

	# Progression live : fichier volatile LOCAL, jamais sur le dépôt.
	PROGRESS_FILE=""
	if [[ -n ${run_dir} ]]; then
		PROGRESS_FILE=${run_dir}/${id}.progress
		: >"${PROGRESS_FILE}" 2>/dev/null || PROGRESS_FILE=""
	fi
	# Le suivi est coupé pendant la livraison des journaux ; le chemin doit donc
	# survivre à part, sinon `progress.txt` ne serait jamais copié.
	BSNG_PROGRESS_LOCAL=${PROGRESS_FILE}

	if ((dry == 0)); then
		if dest_is_remote; then
			# En ssh, le dépôt appartient au serveur : ses dossiers se créent par le
			# transport (rsync --mkpath, root côté serveur), pas par un mkdir sur un
			# montage qui n'existe plus. Droits et groupe sont posés par le dépôt.
			# Les deux arbres par famille sont « closed » : le groupe des journaux
			# n'a rien à faire dans les données.
			local d
			for d in "${DEST_META}" "${DEST_REPO}" "${LOG_DIR}" "${SNAP_ROOT}"; do
				repo_mkdir "${d}" 700 ||
					die "${EX_BACKUP}" "cannot create repository directory: $(dest_path "${d}")"
			done
			for d in "${SNAP_ROOT}/system" "${SNAP_ROOT}/data"; do
				repo_mkdir "${d}" 700 closed ||
					die "${EX_BACKUP}" "cannot create repository directory: $(dest_path "${d}")"
			done
		else
			mkdir -p -- "${LOG_DIR}" "${SNAP_ROOT}" "${SNAP_ROOT}/system" "${SNAP_ROOT}/data"
			chmod 700 -- "${DEST_META}" "${LOG_DIR}" "${DEST_REPO}" "${SNAP_ROOT}" \
				"${SNAP_ROOT}/system" "${SNAP_ROOT}/data" 2>/dev/null || true
			# le groupe doit pouvoir TRAVERSER jusqu'aux journaux : .backupsystem en
			# 700 root bloquait l'accès même quand logs/ était en 2750
			log_share "${DEST_META}" "${DEST_REPO}" "${SNAP_ROOT}" "${LOG_DIR}" "${LOG_DIR}"/*.log
		fi
		: >>"${RSYNC_LOG}" 2>/dev/null || true
		log_open "${BSNG_LOG_LOCAL}" noshare
	fi
	# heure locale pour l'humain ; le manifeste garde la valeur UTC
	log_title "${BSNG_APP} ${BSNG_VERSION} — start ${started_local}"
	# Une ligne vide sépare le titre du bloc de contexte : sans elle,
	# « destination » colle au titre comme s'il en était la suite.
	ui_blank
	_run_ctx destination "${DEST_RAW}"
	_run_ctx host "${HOST_SAFE}"
	_run_ctx snapshot "${id}"
	# Le contrôle du transport a lieu ici : le titre est déjà écrit, et sa ligne
	# rejoint le bloc libellé/valeur au lieu d'un « [INFO] … : … » bancal.
	dest_check_transport
	if [[ -n ${DEST_TRANSPORT_DESC} ]]; then
		_run_ctx transport "${DEST_TRANSPORT_DESC}"
	fi

	dest_preflight

	if ((dry == 0)); then
		dest_lock
		# Les restes d'un run interrompu se nettoient ARBRE PAR ARBRE.
		local fam_clean
		for fam_clean in "${SNAP_FAMILIES[@]}"; do
			SNAP_FAMILY=${fam_clean}
			snap_clean_incomplete
		done
		SNAP_FAMILY=system
	fi

	if repo_dir_exists "snapshots/system/${id}" || repo_dir_exists "snapshots/data/${id}"; then
		die "${EX_BACKUP}" "snapshot ${id} already exists."
	fi

	local rc=0
	local -a parts=()
	read -r -a parts <<<"${OPT_PARTS}"
	local part

	# Remis à zéro AVANT tout avertissement : les codes posés plus bas (famille
	# data non demandée, --link-dest, rsync 23/24) doivent survivre.
	BACKUP_WARNING_CODES=""
	BACKUP_LITERAL=0
	BACKUP_RSYNCED=0
	BACKUP_META_BYTES=0
	BACKUP_WARNING_MSGS=()

	# Chaque demande est une FAMILLE, et chaque famille porte son arbre : le nom
	# de la partie, le nom de l'arbre et le nom du dossier sont le même mot.
	local -a fams=()
	for part in "${parts[@]}"; do
		case ${part} in
		system | data) fams+=("${part}") ;;
		*) die "${EX_USAGE}" "unknown family: ${part} (expected: system, data)" ;;
		esac
	done
	if ((${#fams[@]} == 0)); then
		die "${EX_USAGE}" "no family selected: without --only, BACKUP_SYSTEM and BACKUP_DATA are both false."
	fi

	# Une famille éteinte par la configuration ne se demande pas : `--only data`
	# avec BACKUP_DATA=false produirait un snapshot data VIDE, qui ressemble à
	# une sauvegarde. C'est une erreur d'usage, pas un run sans données.
	if [[ -n ${OPT_ONLY_RAW:-} ]]; then
		local fam_check
		for fam_check in "${fams[@]}"; do
			case ${fam_check} in
			system)
				is_true "${CFG[BACKUP_SYSTEM]:-true}" ||
					die "${EX_USAGE}" "BACKUP_SYSTEM=false: the system family is disabled in the configuration (set BACKUP_SYSTEM=true, or drop --only system)."
				;;
			data)
				is_true "${CFG[BACKUP_DATA]:-true}" ||
					die "${EX_USAGE}" "BACKUP_DATA=false: the data family is disabled in the configuration (set BACKUP_DATA=true, or drop --only data)."
				;;
			esac
		done
	fi

	# Règle simple et sans exception : la partie system ne copie JAMAIS /home ni
	# les arbres de DATA_PATHS. Ils appartiennent à la partie data, un point
	# c'est tout — une exclusion qui dépend des familles demandées rend le
	# contenu d'un snapshot imprévisible.
	SYSTEM_OVERLAP=()
	mapfile -t SYSTEM_OVERLAP < <(_system_overlap_excludes)
	local -i data_requested=0
	for part in "${fams[@]}"; do
		[[ ${part} == data ]] && data_requested=1
	done
	# Chaque famille a sa liste : la partie system reçoit les exclusions
	# calculées (/home + entrées de DATA_PATHS) plus le fichier EXCLUDE_SYSTEM ;
	# la partie data a son propre fichier. Les annoncer séparément évite de
	# laisser croire qu'une seule liste s'applique aux deux.
	local excluded_list=""
	if ((${#SYSTEM_OVERLAP[@]} > 0)); then
		SYSTEM_EXCLUDES_FLAG="data"
		excluded_list="${SYSTEM_OVERLAP[*]}"
		excluded_list="${excluded_list//--exclude=/} + "
	fi
	_run_ctx "exclusion lists (system)" "${excluded_list}${CFG[EXCLUDE_SYSTEM]}"
	_run_ctx "exclusion lists (data)" "${CFG[EXCLUDE_DATA]}"
	if [[ -n ${PROGRESS_FILE} ]]; then
		_run_ctx progress "tail -f ${PROGRESS_FILE}"
	fi
	# Couverture de /home : jamais fatal, une ligne par compte, une fois.
	_coverage_warnings "${data_requested}"

	# Une famille appartient à UN arbre. Un run sans --only produit donc DEUX
	# snapshots de même identifiant, avec deux manifestes — le même instant, une
	# famille par snapshot.

	# Les dossiers des snapshots se créent AVANT les transferts : en ssh c'est
	# le dépôt qui les crée (jamais un mkdir sur un montage absent).
	if ((dry == 0)); then
		local fam
		for fam in "${fams[@]}"; do
			SNAP_FAMILY=${fam}
			_make_snap_dirs "${id}"
		done
	fi

	# Une référence par FAMILLE, PRISE DANS L'ARBRE DE LA FAMILLE : poser l'arbre
	# avant chaque calcul, sinon le manifeste lu serait celui de l'autre famille
	# et --link-dest pointerait sur un dossier inexistant.
	local prev_ref="" candidate fam
	local -A prev_of=()
	for fam in "${fams[@]}"; do
		# Pose explicite : la référence appartient à CET arbre.
		SNAP_FAMILY=${fam}
		prev_ref=""
		if candidate=$(snap_prev_with_part "${id}" "${fam}"); then
			prev_ref=${candidate}
		fi
		prev_of["${fam}"]=${prev_ref}
		_run_ctx "${fam} reference" "${prev_ref:-none}"
	done

	# une seule fois par run, quelles que soient les familles demandées
	_rsync_flags_note

	# Une ligne vide ferme le bloc de contexte : sans elle, la première famille
	# colle à « progression » (ou à la dernière liste d'exclusions).
	ui_blank
	local -i tree_seen=0
	for fam in "${fams[@]}"; do
		# Pose explicite : cette famille s'écrit dans CET arbre.
		SNAP_FAMILY=${fam}
		((tree_seen > 0)) && ui_blank
		tree_seen=1
		_backup_run_parts "${id}" "${prev_of[${fam}]:-}" "${fam}" || rc=$?
		((rc == 0)) || break
	done

	if ((dry != 0)); then
		log_ok "dry run finished: no file written (snapshot ${id})"
		return "${EX_OK}"
	fi

	# Empreintes : false | random | full. --checksums force « full » pour CE run.
	# « random » enregistre un échantillon : moins cher sur un gros snapshot, mais
	# il ne couvre qu'une partie des fichiers — le manifeste dit lequel des deux.
	# Chaque arbre a son checksums.sha256 : les empreintes se calculent par arbre.
	local checksums="no"
	local ck_mode=${CFG[CHECKSUMS]:-false}
	if ((${OPT_CHECKSUMS:-0} != 0)); then
		ck_mode=full
	fi
	if ((rc == 0)) && [[ ${ck_mode} != "false" ]]; then
		checksums=${ck_mode}
		local fam
		for fam in "${fams[@]}"; do
			# Pose explicite : les empreintes sont celles de CET arbre.
			SNAP_FAMILY=${fam}
			# « || { rc=$?; … } » : dans « if ! cmd », $? vaudrait 0 et l'échec
			# des empreintes passerait pour un succès.
			backup_checksums "${id}" "${ck_mode}" || {
				rc=$?
				checksums="failed"
				break
			}
		done
	fi

	local -i duration=$((SECONDS))

	local -i files=0 meta_file_count=0
	if ((rc == 0)); then
		# Par NFS, ce parcours prend des minutes : il doit être visible, et rester
		# muet sur la sortie standard pour ne pas casser la ligne du spinner.
		# Le parcours par le montage est le seul lent : hors terminal, l'annoncer,
		# sinon le run paraît figé (spinner non dessiné quand la sortie est un tube).
		if ! dest_is_remote && [[ ! -t 1 ]]; then
			log_info "counting snapshot files — running (walking the mount)"
		fi
		local cf cf2
		local -i tree_files=0 tree_meta=0
		local fam
		for fam in "${fams[@]}"; do
			# Pose explicite : on compte les fichiers de CET arbre.
			SNAP_FAMILY=${fam}
			cf=$(mktemp "${BSNG_RUN_DIR:-/tmp}/count.XXXXXX" 2>/dev/null) || cf=$(mktemp)
			ui_run_with_spinner "counting snapshot files (${fam})" \
				dest_count_files "$(snap_dir "${id}")" "${cf}" || true
			tree_files=$(cat "${cf}" 2>/dev/null) || tree_files=0
			rm -f -- "${cf}"
			[[ ${tree_files} =~ ^[0-9]+$ ]] || tree_files=0
			files=$((files + tree_files))
			# Part des métadonnées dans ce total : arbre meta/ seul (les journaux
			# ne sont livrés qu'après, ils n'y sont pas encore). L'arbre est
			# petit, pas besoin d'indicateur d'activité.
			if repo_dir_exists "$(snap_rel "${id}")/meta"; then
				cf2=$(mktemp "${BSNG_RUN_DIR:-/tmp}/count.XXXXXX" 2>/dev/null) || cf2=$(mktemp)
				dest_count_files "$(snap_dir "${id}")/meta" "${cf2}" || true
				tree_meta=$(cat "${cf2}" 2>/dev/null) || tree_meta=0
				rm -f -- "${cf2}"
				[[ ${tree_meta} =~ ^[0-9]+$ ]] || tree_meta=0
				meta_file_count=$((meta_file_count + tree_meta))
			fi
		done
	fi

	if ((rc != 0)); then
		# Un manifeste d'échec par arbre déjà créé : c'est la trace de ce qui a
		# été tenté, et les journaux partent avant la suppression. La partie
		# annoncée est la famille, point : les métadonnées l'accompagnent.
		local fam size
		for fam in "${fams[@]}"; do
			# Pose explicite : le manifeste d'échec appartient à CET arbre.
			SNAP_FAMILY=${fam}
			repo_dir_exists "$(snap_rel "${id}")" || continue
			size=0
			size=$(snap_size_bytes "${id}") || size=0
			snap_write_manifest "${id}" "failed" "${fam}" "${started}" "${duration}" "${size}" "${files}" "${checksums}" "" "" || true
		done
		_flush_logs
		backup_cleanup_failed "${id}"
		die "${EX_BACKUP}" "backup interrupted: ${LOG_DIR}/${id}.log"
	fi

	# Le dépôt ne peut pas stocker security.capability : rsync écrit une ligne
	# par fichier refusé, ce qui noie le journal. Une seule synthèse suffit, le
	# détail étant relevé dans meta/capabilities.txt et reposé à la restauration.
	if [[ -f ${RSYNC_LOG} ]]; then
		local -i ncap=0
		ncap=$(grep -c 'security\.capability' "${RSYNC_LOG}" 2>/dev/null || true)
		if ((ncap > 0)); then
			_run_ctx "capabilities refused by the repository" "$(plural "${ncap}" file), restored on restore"
		fi
	fi

	local status="success"
	local warnings_flag="" warning_codes=""
	if [[ -n ${BACKUP_WARNING_CODES} ]]; then
		status="success_warnings"
		warnings_flag="1"
		warning_codes=${BACKUP_WARNING_CODES}
	fi

	# Un manifeste et un lien `latest` PAR ARBRE : les deux snapshots du run se
	# terminent ensemble mais se lisent, s'élaguent et se restaurent séparément.
	local fam parts_str size total_size=0
	for fam in "${fams[@]}"; do
		# Pose explicite : manifeste, taille et latest de CET arbre. Le
		# manifeste annonce UNE partie, celle qui porte le nom de l'arbre.
		SNAP_FAMILY=${fam}
		parts_str=${fam}
		# Le dépôt peut disparaître en cours de route : un NAS Wi-Fi démonté
		# laisse rsync sortir en 23, ce qui passerait pour un succès avec
		# avertissements alors que le snapshot est creux. On vérifie avant de
		# signer le manifeste.
		dest_assert_written "$(snap_dir "${id}")"
		size=$(snap_size_bytes "${id}") || size=0
		total_size=$((total_size + size))
		# SYSTEM_EXCLUDES ne décrit que la partie system : il n'a de sens que
		# dans l'arbre system.
		local excludes_flag=""
		if [[ ${fam} == system ]]; then
			excludes_flag=${SYSTEM_EXCLUDES_FLAG:-}
		fi
		snap_write_manifest "${id}" "${status}" "${parts_str}" "${started}" "${duration}" "${size}" "${files}" "${checksums}" "${warnings_flag}" "${warning_codes}" "${excludes_flag}"
		snap_set_latest "${id}"
	done
	size=${total_size}

	ui_blank
	log_ok "snapshot ${id} created"
	# Deux arbres = deux snapshots : le dire une fois, sans répéter les compteurs.
	local trees_desc=""
	for fam in "${fams[@]}"; do
		trees_desc+="${trees_desc:+, }${fam}"
	done
	ui_kv "trees" "${trees_desc}"
	ui_kv "duration" "${duration}s"
	if ((meta_file_count > 0)); then
		# Le total inclut meta/ : on affiche la part de données et la part de
		# métadonnées, qui s'additionnent pour donner le total du manifeste.
		ui_kv "files" "$(_fmt_thousands "$((files - meta_file_count))") (+ $(_fmt_thousands "${meta_file_count}") metadata)"
	else
		ui_kv "files" "$(_fmt_thousands "${files}")"
	fi
	ui_kv "apparent size" "$(fmt_bytes "${size}")"
	if ((BACKUP_RSYNCED != 0)); then
		# Le chiffre qui compte sur un dépôt dédupliqué : ce que ce run a
		# réellement écrit. Zéro = tout était déjà là (hardlinks).
		ui_kv "data written" "$(fmt_bytes "${BACKUP_LITERAL}")"
	fi
	if ((BACKUP_META_BYTES > 0)); then
		# Hors rsync : paquets, crontabs, services, capacités… et leur volume
		# n'apparaît nulle part ailleurs.
		ui_kv "metadata" "$(fmt_bytes "${BACKUP_META_BYTES}")"
	fi
	if [[ ${status} == "success_warnings" ]]; then
		# Nombre ET codes : « avertissements 24 » se lisait comme vingt-quatre
		# avertissements alors qu'il n'y avait qu'un code, le 24.
		local -a wcodes=()
		IFS=, read -r -a wcodes <<<"${warning_codes}"
		ui_kv "status" "success_warnings"
		ui_kv "warnings" "$(printf '%s — code%s %s' \
			"$(plural "${#wcodes[@]}" warning warnings)" \
			"$( (( ${#wcodes[@]} > 1 )) && printf 's')" "${warning_codes//,/ }")"
		# Ce que le code veut dire, et où lire sa cause : « code 24 » seul
		# n'apprend rien. Ces lignes-là étaient affichées sans être journalisées,
		# alors que c'est le journal qu'on ouvre après coup.
		local wc wtext
		for wc in "${wcodes[@]}"; do
			wtext=$(_warning_code_text "${wc}")
			ui_kv "code ${wc}" "${wtext}"
			_log_file INFO "warning code ${wc}: ${wtext}"
		done
		if [[ -f ${RSYNC_LOG} ]]; then
			ui_kv "rsync log" "${LOG_DIR}/${id}.rsync.log"
			_log_file INFO "rsync log: ${LOG_DIR}/${id}.rsync.log"
		fi
	fi
	if [[ ${checksums} == "yes" ]]; then
		ui_kv "checksums" "SHA-256 recorded"
	fi
	ui_kv "log" "${LOG_DIR}/${id}.log"
	# Rappel du titre avec l'heure de FIN : la sortie est encadrée par deux
	# horodatages, et la durée se lit sans calcul.
	local finished_local
	finished_local=$(now_local)
	# Le courriel part avant le titre de fin : sinon l'avertissement d'échec
	# s'affichait APRÈS la ligne « fin », comme un post-scriptum.
	if [[ -n ${CFG[EMAIL]:-} ]]; then
		# un courriel non parti ne défait pas une sauvegarde réussie
		send_email "${id}" || true
	fi

	# Journaux livrés au dépôt avant le titre de fin (et donc avant que le
	# shell ne rende la main) : le chemin annoncé dans le récapitulatif existe.
	_flush_logs

	BSNG_RUN_OK=1

	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end ${finished_local}"

	return "${EX_OK}"
}

# Livraison proprement dite (appelée sous le suivi d'activité : quelques Mo sur
# un réseau lent, comme un petit transfert).
_flush_logs_do() {
	local id=${BSNG_RUN_ID}
	local rc=0 fam dir
	local saved_family=${SNAP_FAMILY}
	_deliver_file "${BSNG_LOG_LOCAL}" "${LOG_DIR}/${id}.log" || rc=1
	if [[ -n ${RSYNC_LOG:-} ]]; then
		_deliver_file "${RSYNC_LOG}" "${LOG_DIR}/${id}.rsync.log" || rc=1
	fi
	# Copies dans chaque arbre écrit par le run, s'il existe encore (un run
	# échoué l'a supprimé). L'existence se demande AU DÉPÔT : en ssh, le chemin
	# local n'existe pas, et l'ancien test « -d » sautait la copie en silence.
	for fam in "${SNAP_FAMILIES[@]}"; do
		# Pose explicite : les journaux de CET arbre.
		SNAP_FAMILY=${fam}
		repo_dir_exists "$(snap_rel "${id}")/logs" || continue
		dir=$(snap_dir "${id}")
		_deliver_file "${BSNG_LOG_LOCAL}" "${dir}/logs/backup.log" || rc=1
		if [[ -n ${RSYNC_LOG:-} ]]; then
			_deliver_file "${RSYNC_LOG}" "${dir}/logs/rsync.log" || rc=1
		fi
		if [[ -n ${BSNG_PROGRESS_LOCAL:-} ]]; then
			_deliver_file "${BSNG_PROGRESS_LOCAL}" "${dir}/logs/progress.txt" || rc=1
		fi
		if [[ -n ${BSNG_EXCL_LOCAL:-} ]]; then
			_deliver_file "${BSNG_EXCL_LOCAL}" "${dir}/logs/exclusions.txt" || rc=1
		fi
	done
	# Cet utilitaire a changé d'arbre pour copier : il le rend à l'appelant.
	SNAP_FAMILY=${saved_family}
	return "${rc}"
}

# Livre une seule fois les journaux du run. Appelé avant le titre de fin, sur
# échec, et dans le piège EXIT (Ctrl+C) : idempotent.
_flush_logs() {
	((BSNG_LOGS_FLUSHED != 0)) && return 0
	BSNG_LOGS_FLUSHED=1
	((${OPT_DRY_RUN:-0} == 0)) || return 0
	[[ -n ${BSNG_RUN_ID:-} && -n ${BSNG_LOG_LOCAL:-} ]] || return 0
	# Le suivi écrit dans le fichier de progression : le couper pendant qu'on le
	# recopie évite de copier un fichier en cours d'écriture.
	local saved_progress=${PROGRESS_FILE:-}
	local rc=0
	PROGRESS_FILE=""
	ui_run_with_spinner "sending logs to the repository" _flush_logs_do || rc=$?
	PROGRESS_FILE=${saved_progress}
	if ((rc != 0)); then
		log_warn_row "logs not copied to the repository" \
			"kept in ${BSNG_LOG_LOCAL}"
	fi
	return 0
}

# Liste des utilisateurs avec un shell de connexion.
# Comptes humains : root et les uid >= 1000 avec un shell de connexion. Les
# comptes de service (git, avahi…) ont un shell mais ni session ni crontab à
# inventorier.
system_users() {
	local passwd=/etc/passwd
	local login _ uid _ _ _ shell
	while IFS=: read -r login _ uid _ _ _ shell; do
		[[ ${uid} =~ ^[0-9]+$ ]] || continue
		((uid == 0 || uid >= 1000)) || continue
		case ${shell} in
		*/nologin | */false | /bin/sync | */git-shell | '') continue ;;
		esac
		printf '%s\n' "${login}"
	done <"${passwd}"
}

# Envoi d'un fichier par courriel : ne meurt jamais, rend 0 ou 1.
#   $1 sujet, $2 fichier, $3 groupe nominal au partitif (« du courriel »),
#   $4 ce qui est annoncé une fois parti (« courriel envoyé »).
# Deux formes parce que le genre diffère entre le journal (« alerte d'échec
# envoyée ») et le courriel de routine.
_send_mail() {
	local subject=$1 body=$2 label=$3 done_label=$4
	local -a mailcmd=()
	# Commande, arguments compris : « bsng-mail » ou « msmtp -a backups », etc.
	read -r -a mailcmd <<<"${CFG[MAIL_COMMAND]:-mail}"
	local email=${CFG[EMAIL]:-}
	[[ -n ${email} ]] || return 0
	if ! have_cmd "${mailcmd[0]}"; then
		log_warn "mail command missing: ${mailcmd[0]}"
		return 1
	fi
	[[ -f ${body} ]] || return 1
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "sending ${label} to ${email}"
		return 0
	fi
	# La sortie du MTA (« mail: Cannot start /usr/sbin/sendmail… ») partait
	# telle quelle à l'écran, sur trois lignes sans étiquette. On la capture :
	# le détail va au journal, une seule ligne reste à l'écran.
	local out err rc=0
	err=$(mktemp) || err=""
	out=$("${mailcmd[@]}" -s "${subject}" "${email}" <"${body}" 2>${err:+"${err}"}) || rc=$?
	if ((rc != 0)); then
		local reason
		reason=$(head -1 -- "${err:-/dev/null}" 2>/dev/null) || reason=""
		[[ -n ${reason} ]] && _log_file WARN "courriel : ${reason}"
		[[ -n ${out} ]] && _log_file WARN "courriel : $(printf '%s' "${out}" | head -1)"
		[[ -n ${err} ]] && rm -f -- "${err}"
		log_warn "sending ${label} to ${email} failed${reason:+: ${reason}}"
		return 1
	fi
	[[ -n ${err} ]] && rm -f -- "${err}"
	log_info "${done_label} to ${email}"
	return 0
}

# Courriel de fin de run réussi : le journal complet (le fichier local, encore
# présent au moment de l'envoi — la livraison au dépôt vient après).
send_email() {
	local id=$1
	local log=${BSNG_LOG_LOCAL:-${LOG_DIR}/${id}.log}
	_send_mail "[${HOST_RAW}] ${BSNG_APP} ${id}" "${log}" \
		"the email" "email sent"
}

# Alerte d'échec : la seule qui compte quand la sauvegarde ne s'est pas faite.
# Corps court (message + fin du journal), pour qu'il se lise dans la notification.
_backup_mail_failure() {
	local rc=$1
	[[ -n ${CFG[EMAIL]:-} ]] || return 0
	local id=${BSNG_RUN_ID:-unknown}
	local log=${BSNG_LOG_LOCAL:-${LOG_DIR}/${id}.log}
	local body
	body=$(mktemp) || return 0
	{
		printf 'backup failed on %s\n\n' "${HOST_RAW}"
		printf 'snapshot : %s\n' "${id}"
		printf 'code     : %s\n' "${rc}"
		printf 'message  : %s\n' "${BSNG_LAST_ERROR:-unknown}"
		# Un échec d'identité ou de transport survient avant l'ouverture du
		# journal : ne pas annoncer un chemin qui n'existe pas.
		if [[ -f ${log} ]]; then
			printf 'log      : %s\n' "${log}"
			printf '\n--- end of log ---\n'
			tail -n 40 -- "${log}" 2>/dev/null
		else
			printf 'log      : no log opened\n'
		fi
	} >"${body}" 2>/dev/null
	_send_mail "[${HOST_RAW}] ${BSNG_APP} ${id} — FAILED" "${body}" \
		"the failure alert" "failure alert sent" || true
	rm -f -- "${body}"
}

# Piège EXIT du run : prévenir avant de déverrouiller (le journal doit encore
# appartenir à ce run quand on le lit).
# Interruption demandée (Ctrl+C, systemd stop) : on ne tue pas le shell sur
# place. Le drapeau est posé et on sort par le piège EXIT, qui efface la ligne
# d'avancement, supprime le snapshot en cours et déverrouille — un SIGINT ne
# doit pas laisser un dossier creux que le run suivant nettoiera en silence.
BSNG_INTERRUPTED=0
BSNG_INTERRUPT_SIGNAL=""
_backup_on_signal() {
	BSNG_INTERRUPTED=1
	BSNG_INTERRUPT_SIGNAL=$1
	exit "${EX_CANCELLED}"
}

_backup_exit() {
	local rc=$?
	# Une ligne d'avancement interrompue laisserait le curseur au milieu d'une
	# ligne sans terminer : on l'efface avant tout message.
	if ((${UI_SPINNER_ACTIVE:-0} != 0)); then
		printf '\r\033[K'
		UI_SPINNER_ACTIVE=0
	fi
	if ((BSNG_INTERRUPTED != 0)) && ((${BSNG_RUN_OK:-0} == 0)); then
		# Interruption, pas échec : aucun courriel d'alerte. Les journaux sont
		# livrés avant de supprimer le snapshot — la cause de l'arrêt reste
		# lisible sur le dépôt.
		log_warn_row "run interrupted" \
			"SIG${BSNG_INTERRUPT_SIGNAL} — the snapshot in progress is removed"
		_flush_logs
		if [[ -n ${BSNG_RUN_ID:-} ]]; then
			backup_cleanup_failed "${BSNG_RUN_ID}"
		fi
	# Un run qui double une sauvegarde en cours n'est pas un échec : l'autre run
	# fait le travail, et alerter à chaque chevauchement (minuteur + run manuel)
	# serait un faux positif à chaque fois.
	elif ((rc != 0 && rc != EX_LOCKED)) &&
		((${BSNG_MAIL_ARMED:-0} != 0)) && ((${BSNG_RUN_OK:-0} == 0)); then
		_backup_mail_failure "${rc}"
	fi
	# Filet de sécurité : tout chemin de sortie non prévu (die au préflight,
	# sortie inattendue) livre les journaux s'ils ne l'ont pas été.
	_flush_logs
	dest_unlock
	return 0
}
