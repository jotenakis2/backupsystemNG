# shellcheck enable=all
# shellcheck shell=bash
#
# backup : crée un snapshot. Chaque famille est indépendante et reprend les
# fichiers inchangés du snapshot précédent via --link-dest (déduplication).

RSYNC_LOG=""
# Octets réellement écrits par rsync (somme des « Literal data » des parties) :
# avec --link-dest, c'est le coût du run, que la taille apparente du snapshot ne
# montre pas. Zéro est une information (run entièrement dédupliqué).
# Tranches du journal rsync, par famille : un run à deux arbres écrivait le MÊME
# journal (des dizaines de Mio) dans les deux snapshots. Chaque arbre reçoit
# désormais la tranche que SON transfert a écrite.
declare -A BACKUP_RSYNC_FROM=()
declare -A BACKUP_RSYNC_TO=()
# Fenêtres du journal du run et du fichier de progression, par famille : chaque
# arbre ne reçoit QUE ce qui concerne sa partie (voir _flush_logs_do).
# 1 = garder aussi une copie des journaux au dépôt. Vrai par défaut : un run
# interrompu supprime ses arbres, il faut bien une trace quelque part. Le run
# réussi le passe à 0 (chaque arbre porte alors la sienne, sans doublon).
BSNG_FLUSH_KEEP_REPO=1
declare -A BACKUP_WIN_FROM=()
declare -A BACKUP_WIN_TO=()
# Compteur d'entrées de chaque partie : c'est lui qui porte la liste des
# fichiers écrits, livrée en `logs/changes.txt.gz`.
declare -A BACKUP_COUNT_FILE=()
# Snapshot de référence de chaque partie, globale comme DEL_FILE : la livraison
# des journaux se fait hors de `cmd_backup`. Une table `local -A` y est absente,
# et un tableau absent redevient INDEXÉ : le crochet « [famille] » est alors une
# expression arithmétique, d'où « set -u : system : variable sans liaison ».
declare -A BACKUP_PREV_OF=()
declare -A BACKUP_TIME_FROM=()
declare -A BACKUP_TIME_TO=()
BACKUP_LITERAL=0
BACKUP_RSYNCED=0
# Les statistiques de rsync manquaient dans le journal : « écrit : 0 » serait
# alors un mensonge, on annonce « inconnu ».
BACKUP_STATS_MISSING=0
# Volume de la partie métadonnées (mesuré après coup : elle n'écrit pas par rsync).
BACKUP_META_BYTES=0
# Journaux du run : écrits en local (répertoire de run volatil) pendant tout le
# transfert, puis livrés au dépôt à la fin — sur un NAS, chaque ligne de rsync
# écrite pendant le transfert est une opération réseau qui vole du débit.
BSNG_LOG_LOCAL=""
BSNG_EXCL_LOCAL=""
BSNG_EXCL_BASE=""
BSNG_PROGRESS_LOCAL=""
BSNG_LOGS_FLUSHED=0
# Compteur d'entrées traitées : rsync écrit une ligne par élément dans un fichier
# local, que le spinner relit (aucune requête au serveur, aucun calcul réseau).
PROGRESS_COUNT_FILE=""
PROGRESS_FILE=""
EXCL_READ=0
BACKUP_WARNING_CODES=""
declare -a BACKUP_WARNING_MSGS=()

# Relevé de métadonnées : toujours au journal, à l'écran seulement en --verbose.
# Un inventaire de paquets installés, la liste des unités activées ou les
# capacités de fichiers sont des PIÈCES du snapshot, pas des événements du run :
# ils n'ont pas à occuper la sortie d'une sauvegarde ordinaire.
_run_detail() {
	_log_file INFO "$(printf '%s %s' "$1" "$2")"
	if ((${OPT_VERBOSE:-0} != 0 && ${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_BLUE}" "[INFO]" "$1" "$2"
	fi
	return 0
}

# Une ligne du bloc de contexte : libellé sur colonne fixe, valeur ensuite. La
# largeur se compte en caractères (ui_pad/display_width) et non en octets, sinon
# « référence » décale la colonne d'un cran.
_run_ctx() {
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_BLUE}" "[INFO]" "$1" "$2"
	fi
	_log_file INFO "$(printf '%s %s' "$1" "$2")"
}

# Bilan de fin, même grille : la couleur verte garde le sens du succès
# (ui_ok fait de même en pleine phrase), et le journal note un niveau OK — la
# mise en page de la console ne change pas ce que le journal enregistre.
_run_ok() {
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_GREEN}" "[INFO]" "$1" "$2"
	fi
	# Le journal suit l'écran, pas l'inverse : la ligne s'affiche [INFO], elle
	# s'écrit [INFO]. Un journal qui disait [OK] là où l'écran disait [INFO]
	# obligeait à connaître deux vocabulaires pour relire le même run.
	_log_file INFO "$(printf '%s %s' "$1" "$2")"
}

# Titre de fin : le pendant du titre de début, y compris en simulation. Un run
# qui annonce « start » dit où il s'arrête, même quand il n'a rien écrit.
_run_end_title() {
	local when=${1:-}
	[[ -n ${when} ]] || when=$(now_local)
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end ${when}"
	return 0
}

# Exclusion automatique du recouvrement de la racine système ⊃ DATA_PATHS (voir
# _system_overlap_excludes) : tableau d'options rsync, et drapeau inscrit dans
# le manifeste pour que la restauration sache que la partie system est
# complémentaire.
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
# Extrait du journal rsync les lignes qui disent CE QUI a posé problème : un
# refus de propriétaire ou de droits, un fichier illisible ou disparu, une erreur
# d'E/S. Le journal complet reste livré (compressé) ; celui-ci évite d'avoir à
# dézipper 4 Mio pour répondre à « quels fichiers ? ». Doublons retirés, ordre
# d'apparition conservé, plafonné : au-delà, c'est un motif, pas une liste.
# $1 journal, $2 octet de départ, $3 octet de fin, $4 fichier de sortie.
# Rend le nombre de lignes écrites.
_rsync_issues_extract() {
	local log=$1 from=${2:-} to=${3:-0} out=$4 n=0
	: >"${out}"
	[[ -r ${log} ]] || { printf '0\n' ; return 0 ; }
	_slice_bytes "${log}" "${from}" "${to}" 2>/dev/null |
		grep -aE 'rsync: .*(failed|refused)|file has vanished|send_files failed|read errors|IO error|Operation not permitted|Permission denied|failed to set times' |
		awk '!seen[$0]++' | head -400 >"${out}" || true
	n=$(grep -c . -- "${out}" 2>/dev/null) || n=0
	printf '%s\n' "${n:-0}"
}

# Combien de lignes de problème dans une tranche du journal rsync. Sert au
# bilan, qui s'écrit AVANT la livraison des journaux : compter ici plutôt que
# lire un tableau rempli plus tard.
# $1 journal, $2 octet de départ, $3 octet de fin.
_rsync_issues_count() {
	local log=$1 from=${2:-} to=${3:-0} n=0
	[[ -r ${log} ]] || { printf '0\n' ; return 0 ; }
	n=$(_slice_bytes "${log}" "${from}" "${to}" 2>/dev/null |
		grep -acE 'rsync: .*(failed|refused)|file has vanished|send_files failed|read errors|IO error|Operation not permitted|Permission denied|failed to set times' || true)
	printf '%s\n' "${n:-0}"
}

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

# Bilan d'une partie. Trois états, et pas deux : « aucun fichier écrit » est une
# MESURE (tout était déjà lié), alors qu'un compte introuvable n'est pas un
# zéro — sur une vraie sauvegarde de / en ssh le journal est arrivé sans les
# statistiques de rsync et le bilan annonçait « no file written » après 30 Gio.
_part_bilan() {
	local -i entries=$1 measured=$2 dt=$3
	if ((measured == 0)); then
		printf 'count unavailable (no rsync statistics) · %s' "$(fmt_duration "${dt}")"
	elif ((entries == 0)); then
		printf 'no file written · %s' "$(fmt_duration "${dt}")"
	else
		printf '%s · %s' "$(plural "${entries}" "file written" "files written")" "$(fmt_duration "${dt}")"
	fi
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
	RUN_CMD_EXPECTED_RC="23,24" RUN_CMD_QUIET_EXPECTED=1 \
		PROGRESS_FLOW_FROM=rsync PROGRESS_RSYNC_LOG="${RSYNC_LOG}" \
		ui_run_with_spinner "${label}" run_cmd "${RSYNC_LOG}" "${desc}" "$@" || rc=$?
	local -i dt=$((SECONDS - t0))
	# Sans cette ligne, la disparition du spinner laisse la dernière ligne de
	# contexte (« écriture par … ») comme seul repère : on ne sait plus si la
	# partie est finie, ni en combien de temps.
	local -i done_entries=0 have_count=0
	# Le compte vient des statistiques de rsync : voir rsync_stats_files_written
	# (le journal d'éléments peut rester vide alors que le transfert a eu lieu).
	local counted
	if counted=$(rsync_stats_files_written "${RSYNC_LOG}" "${from}"); then
		have_count=1
		done_entries=$((10#${counted}))
	fi
	# Repli : le journal d'éléments, quand il a bien été écrit (le spinner s'en
	# sert aussi pour le débit en fichiers/s).
	if ((have_count == 0)) && [[ -n ${PROGRESS_COUNT_FILE:-} && -r ${PROGRESS_COUNT_FILE} ]]; then
		have_count=1
		done_entries=$(rsync_written_files "${PROGRESS_COUNT_FILE}")
	fi
	# Octets réellement écrits pour CETTE partie : rsync les publie dans ses
	# statistiques (« Literal data »). Les fichiers inchangés sont liés par
	# --link-dest et ne comptent pas ; c'est donc le coût du run, là où la
	# taille apparente du snapshot décrit l'arbre entier.
	# L'ABSENCE de la ligne n'est pas un zéro : elle veut dire que les
	# statistiques ne sont pas arrivées dans le journal. On le retient, pour ne
	# pas afficher « 0 B écrits » (faux) sur un transfert de 30 Gio.
	if [[ -r ${RSYNC_LOG} ]] && ((from >= 0)); then
		local -i lit=0 nlit=0
		nlit=$(tail -c +"$((from + 1))" -- "${RSYNC_LOG}" 2>/dev/null |
			grep -ac '^Literal data:' || true)
		if ((nlit == 0)); then
			BACKUP_STATS_MISSING=1
		fi
		# Le séparateur de milliers suit la LOCALE de rsync : « 6,000,000 » en
		# anglais, « 6.000.000 » en français. Le motif ne retenait que chiffres et
		# virgules et s'arrêtait donc au premier point : 6 000 000 se lisait « 6 »,
		# et le bilan annonçait « 6 B » pour six mégaoctets transférés.
		lit=$(tail -c +"$((from + 1))" -- "${RSYNC_LOG}" 2>/dev/null |
			grep -a '^Literal data:' | grep -ao '[0-9][0-9.,]*' | tr -d '.,' |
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

	# Tranche de journal de CETTE partie : le journal est commun au run, mais
	# chaque arbre ne gardera que sa part (sinon les deux snapshots portent la
	# même copie du journal complet).
	if [[ -n ${RSYNC_LOG} && -f ${RSYNC_LOG} && -n ${SNAP_FAMILY:-} ]]; then
		local to_now
		to_now=$(stat -c %s -- "${RSYNC_LOG}" 2>/dev/null) || to_now=0
		: "${BACKUP_RSYNC_FROM[${SNAP_FAMILY}]:=${from}}"
		BACKUP_RSYNC_TO[${SNAP_FAMILY}]=${to_now}
	fi
	local bilan
	if ((${OPT_DRY_RUN:-0} != 0)); then
		# Simulation : rien n'est mesuré, donc rien à dire des fichiers — une
		# durée, et pas « compte introuvable », qui laisserait croire à une
		# mesure ratée.
		bilan=$(fmt_duration "${dt}")
	else
		bilan=$(_part_bilan "${done_entries}" "${have_count}" "${dt}")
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
	# Dédoublonnage par table associative, pas par parcours du tableau : avec
	# `in_array`, chaque ligne relisait tout ce qui était déjà retenu, et le
	# relevé devenait quadratique — 4 500 entrées suffisaient à le faire durer
	# plusieurs secondes, en pur bash.
	local -A seen=()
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
		if [[ -z ${seen["${path}"]+set} ]]; then
			seen["${path}"]=1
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
	_run_file_share "${out}"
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
		*) ;;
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
				log_warn_row "size survey" "interrupted after ${dut}s: entries listed without size"
			else
				log_warn_row "size survey" "failed (code ${drc}): entries listed without size"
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

# Ce compte appartient-il à la partie data ? Son home tombe-t-il sous
# DATA_ROOT, à un endroit que `data` sauvegarde ? Si oui, ses relevés — outils,
# crontab, minuteries — décrivent le contenu de ce home : ils vont dans la
# partie data, pour qu'un snapshot data restauré seul dise quoi réinstaller.
# Les compter deux fois (system ET data) décrirait deux fois le même home.
_account_in_data() {
	local user=$1 home=""
	home=$(_user_home "${user}") || return 1
	[[ -n ${home} ]] || return 1
	data_tree_rel "${home}" >/dev/null 2>&1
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
# Un fichier PAR COMPTE ET PAR GESTIONNAIRE (`mise-alice.list`,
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
		_run_detail "${rows[i]}" "${rows[i + 1]}"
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
		# shellcheck disable=SC2016 # le programme entre quotes SIMPLES est celui
		# que zsh exécute : $PATH, $fpath et ${ZDOTDIR:-} doivent être développés
		# PAR LUI, dans le shell de l'utilisateur — pas ici, où ils n'ont aucun sens.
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
				*) ;;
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
			_run_detail "environment (${user})" "${desc}"
		fi
	done < <(_package_users)
	return 0
}

# Relevés propres aux COMPTES d'une partie : outils installés (mise, npm, cargo,
# rustup, pip) et crontab. La partie data les porte pour les homes qu'elle
# sauvegarde, la partie system pour les comptes hors DATA_ROOT.
_backup_account_records() { # $1=meta $2=system|data
	local meta=$1 scope=$2 user home
	_backup_packages_tools "${meta}" "${scope}"
	local -i have_cron=0
	if have_cmd crontab; then
		mkdir -p -- "${meta}/cron" 2>/dev/null && have_cron=1
	fi
	while IFS= read -r user; do
		[[ -n ${user} && ${user} != root ]] || continue
		home=$(_user_home "${user}") || continue
		[[ -n ${home} ]] || continue
		if [[ ${scope} == system ]]; then
			_account_in_data "${user}" && continue
		else
			_account_in_data "${user}" || continue
		fi
		if ((have_cron)); then
			crontab -u "${user}" -l >"${meta}/cron/crontab-${user}.txt" 2>/dev/null ||
				rm -f -- "${meta}/cron/crontab-${user}.txt"
		fi
		# Ce qui se réveille chez ce compte, et quand. La partie system relève
		# déjà les minuteries de chaque compte ; la partie data, elle, ne le
		# faisait pas : restaurer un home redonnait les fichiers et laissait
		# deviner quoi réarmer — alors que les unités elles-mêmes sont DANS
		# l'arbre, et qu'un `systemctl --user` ne se devine pas.
		_meta_account_timers "${meta}" "${user}"
	done < <(_package_users)
	return 0
}

# Minuteries du bus d'un compte, dans le résumé d'une partie.
#
# Le bus d'un compte n'existe que tant que sa session tourne (/run/user/<uid>) :
# sans lui, `systemctl --user` ne voit rien et le relevé serait un mensonge par
# vide. On écrit donc la liste ET le contenu des unités quand le bus répond, et
# rien quand il ne répond pas — le résumé ne prétend pas avoir vu ce qu'il n'a
# pas pu interroger.
_meta_account_timers() { # $1=meta $2=compte
	local meta=$1 user=$2 uid d
	have_cmd systemctl || return 0
	uid=$(id -u "${user}" 2>/dev/null) || uid=""
	d=${uid:+/run/user/${uid}}
	[[ -n ${d} && -d ${d} ]] || return 0
	mkdir -p -- "${meta}/systemd" 2>/dev/null || return 0
	local -i ntim=0
	ntim=$(_meta_timers_dump "${meta}/systemd/timers-user-${user}" \
		_meta_user_systemctl "${user}" "${d}") || ntim=0
	if ((ntim > 0)); then
		_run_detail "systemd timers (${user})" \
			"$(plural "${ntim}" "unit enabled" "units enabled") in meta/systemd/timers-user-${user}.*"
	fi
	return 0
}

_backup_packages_tools() { # $1=répertoire meta $2=system|data (défaut system)
	local meta=$1 scope=${2:-system}
	local dir="${meta}/packages"
	mkdir -p -- "${dir}" 2>/dev/null || return 0

	local user home in_data=1
	while IFS= read -r user; do
		[[ -n ${user} ]] || continue
		home=$(_user_home "${user}") || continue
		in_data=0
		_account_in_data "${user}" && in_data=1
		# root reste avec la machine : son home n'est pas un arbre de données.
		if [[ ${user} == root ]]; then
			[[ ${scope} == system ]] || continue
		elif [[ ${scope} == system && ${in_data} == 1 ]]; then
			continue
		elif [[ ${scope} == data && ${in_data} == 0 ]]; then
			continue
		fi
		_pkg_inventory_user "${dir}" "${user}" "${home}"
	done < <(_package_users)

	# --- flatpak système : une seule fois, pas une par compte -----------------
	# « flatpak list » sans --user mélange système et utilisateur : lancé pour
	# chaque compte, il recopiait N fois les mêmes applications système.
	# Et c'est un fait de la MACHINE : la partie data n'a pas à le porter.
	if [[ ${scope} == system ]] && have_cmd flatpak; then
		local -a fps=()
		mapfile -t fps < <(flatpak list --system --columns=application,version,origin,size 2>/dev/null || true)
		if ((${#fps[@]} > 0)); then
			{
				printf '# flatpak system — %s\n' "$(now_local)"
				printf '# Reconstruction: flatpak install --system <application>\n'
				printf '\n'
				printf '%s\n' "${fps[@]}"
			} >"${dir}/flatpak-system.list" 2>/dev/null || rm -f -- "${dir}/flatpak-system.list"
			_run_detail "flatpak (system)" "$(plural "${#fps[@]}" application)"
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
			*) ;;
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
	# `/home/*` et non `/home` : le RÉPERTOIRE lui-même est sauvegardé (vide), avec
	# ses droits et son propriétaire. Un système restauré sans /home n'est pas
	# conforme au FHS, et la première commande qui en a besoin (useradd -m,
	# systemd-tmpfiles, un service qui écrit un état) échoue pour une raison qui
	# n'a rien à voir avec la restauration. Le contenu, lui, appartient à la
	# famille data.
	# Guillemets OBLIGATOIRES : sans eux, `/home/*` est développé par le shell
	# contre le /home de la machine qui exécute l'outil, et le motif devient la
	# liste des comptes locaux — le répertoire /home n'est alors plus capturé
	# (mesuré : la sauvegarde lisait --exclude=/home/alice --exclude=/home/test).
	local -a pats=("/home/*")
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
		# `/home` LUI-MÊME n'est jamais exclu : `/home/*` couvre déjà tout son
		# contenu, et l'exclure en plus retirait le répertoire de l'arbre
		# système — mesuré sur une configuration dont la source de données est
		# /home entier (`DATA_PATHS=.`) : la restauration du seul arbre système
		# donnait un système sans /home.
		[[ ${rel%/} == home ]] && continue
		[[ -n ${rel} ]] && pats+=("/${rel%/}")
	done < <(config_sources)
	local p
	for p in "${pats[@]}"; do
		printf '%s\n' "${p}"
	done | awk '!seen[$0]++ { print "--exclude=" $0 }' || true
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
	# En --user, le run ne sauvegarde que le home de l'appelant : les autres
	# comptes de la machine ne sont ni de son ressort ni de sa responsabilité,
	# et les annoncer « in no backup » serait du bruit sur une machine qui n'est
	# pas la sienne.
	if user_mode_on; then
		return 0
	fi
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
		# Deux colonnes, comme le reste du bloc : la phrase entière en valeur
		# d'une ligne étiquetée se lit dans la grille au lieu de flotter sous
		# l'en-tête du run.
		log_warn_row "no data family in this run" \
			"${listing} — will not be backed up at all${reason}"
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
			log_warn_row "account ${acct##*/}" "only ${covered} is covered by the data family; the rest of ${acct} is in no backup."
		else
			log_warn_row "account ${acct##*/}" "${acct} is in no backup (no DATA_PATHS entry covers it)."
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
	_run_file_share "${PROGRESS_COUNT_FILE}"
	return 0
}

# --- --sample : un instantané de TEST ---------------------------------------
# N fichiers au hasard par arbre, chacun de moins de 10 Mio, pour éprouver les
# transports (local, nfs, ssh, archive, push), verify, list et restore en
# quelques secondes au lieu des heures d'un run complet. L'instantané obtenu est
# un vrai snapshot — manifeste, sommes, métadonnées — simplement minuscule.
SAMPLE_MAX_BYTES=$((10 * 1024 * 1024))
SAMPLE_LIST=""
SAMPLE_COUNT=0

# Chemins RELATIFS à leur source : c'est ce qu'attend `rsync --files-from`, et
# les entrées sont séparées par des NUL (un nom de fichier peut porter un saut
# de ligne). -xdev : un montage posé sous la source n'est pas parcouru — le NAS
# monté sous /home coûtait des minutes pour dix fichiers.
_sample_files_list() {
	local root=${1%/} n=$2 dest_list=$3 f rel rc_walk=0
	: >"${dest_list}"
	[[ -n ${root} ]] || root=/
	[[ -d ${root} ]] || return 0
	# Le statut est rendu à l'appelant : une promenade interrompue donne une
	# liste COURTE, pas une liste vide — et le garde-fou « échantillon vide » ne
	# la voit pas. Le run la signalait alors comme un échantillon complet.
	find "${root}" -xdev -type f -size -"${SAMPLE_MAX_BYTES}"c -print0 2>/dev/null |
		shuf -z -n "${n}" 2>/dev/null |
		while IFS= read -r -d '' f; do
			rel=${f#"${root}"}
			printf '%s\0' "${rel#/}"
		done >"${dest_list}" || rc_walk=$?
	return "${rc_walk}"
}

# Prépare la liste pour une partie. Sans --sample, ne fait rien (SAMPLE_COUNT
# reste 0, donc aucun --files-from n'est posé).
_sample_prepare() {
	local src=$1 label=$2
	SAMPLE_LIST=""
	SAMPLE_COUNT=0
	[[ -n ${OPT_SAMPLE_ARG:-} ]] || return 0
	SAMPLE_LIST=$(mktemp "${TMPDIR:-/tmp}/bsng-sample-XXXXXX") ||
		die "${EX_BACKUP}" "cannot create the sample list"
	local walk_rc=0
	_sample_files_list "${src}" "${OPT_SAMPLE_ARG}" "${SAMPLE_LIST}" || walk_rc=$?
	SAMPLE_COUNT=$(tr -cd '\0' <"${SAMPLE_LIST}" | wc -c)
	# Sans fichier éligible (tous au-dessus de 10 Mio, arbre de médias…), la
	# liste vide ne borne RIEN : les deux appels rsync sautent le --files-from
	# et le run devient une copie intégrale, tout en portant le tag « sample »
	# et en annonçant un échantillon. Mesuré sur un arbre à un fichier de 11 Mio.
	if ((SAMPLE_COUNT == 0)); then
		die "${EX_BACKUP}" "--sample drew no eligible file under 10 MiB in ${src}: refusing a full transfer disguised as a sample snapshot."
	fi
	if ((walk_rc != 0)); then
		# Un mode de test ne justifie pas d'arrêter un run : on dit que la
		# promenade a rapporté une erreur, donc que l'échantillon peut être plus
		# court qu'annoncé. Le tag « sample » et l'avertissement restent.
		log_warn_row "sample mode (${label})" \
			"the file walk reported an error (code ${walk_rc}): the sample may be shorter than ${OPT_SAMPLE_ARG}"
	fi
	# Un instantané de dix fichiers ne doit jamais passer pour une sauvegarde :
	# le dire au moment où il est écrit, et le dire dans son nom (tag « sample »).
	log_warn_row "sample mode (${label})" \
		"$(plural "${SAMPLE_COUNT}" file files) drawn at random, each under 10 MiB — TEST snapshot, not a backup"
	return 0
}

_sample_cleanup() {
	[[ -n ${SAMPLE_LIST:-} && -f ${SAMPLE_LIST} ]] && rm -f -- "${SAMPLE_LIST}"
	SAMPLE_LIST=""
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
	local self_excl=""
	local -a extra=()
	read -r -a extra <<<"$(_rsync_flags "${CFG[RSYNC_ARGS_SYSTEM]}")"
	args+=("${extra[@]}")
	# Verrou de la destination, POSÉ AVANT la liste utilisateur : rsync retient la
	# première règle qui correspond, donc une liste qui ré-inclut la destination
	# (« + /media/backup/ ») ne peut pas la faire rentrer. Le motif est ancré sur
	# la racine de CE transfert (voir dest_self_exclusion).
	if ! dest_is_remote; then
		self_excl=$(dest_self_exclusion "${src}")
		if [[ -n ${self_excl} ]]; then
			args+=("--exclude=${self_excl}")
			_run_ctx "destination excluded (forced)" "${DEST_RAW}"
		fi
	fi
	args+=("--exclude-from=${CFG[EXCLUDE_SYSTEM]}")
	if ((${#SYSTEM_OVERLAP[@]} > 0)); then
		args+=("${SYSTEM_OVERLAP[@]}")
	fi
	if is_true "${CFG[LOG_EXCLUSIONS]:-true}"; then
		# une ligne par entrée cachée, donc par répertoire élagué — pas par fichier
		args+=(--debug=FILTER1)
	fi
	# Toujours : c'est la source du pourcentage et du débit affichés (le détail
	# par fichier reste réservé à --progress, qui l'imprime en direct).
	args+=(--info=progress2)
	_sample_prepare "${src}" "system tree"
	if ((SAMPLE_COUNT > 0)); then
		# --from0 : la liste est séparée par des NUL, comme les noms de fichiers
		# peuvent l'être ; sans lui rsync lit une liste de LIGNES et n'en copie
		# qu'une seule (mesuré : 10 fichiers tirés, 1 copié).
		args+=(--from0 "--files-from=${SAMPLE_LIST}")
	fi
	# Transport ssh : c'est le rsync du client qui filtre, mais la destination
	# vit sur le serveur et il faut lui donner le chemin tel qu'il le voit, pas
	# celui du montage. Les transports locaux, eux, sont déjà couverts par le
	# motif ancré posé plus haut — qui, lui, passe AVANT les listes utilisateur.
	if dest_is_remote; then
		local dest_srv
		args+=("--exclude=${DEST_RAW}")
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
	BACKUP_COUNT_FILE[system]=${PROGRESS_COUNT_FILE}
	if [[ -n ${PROGRESS_COUNT_FILE} ]]; then
		args+=("--log-file=${PROGRESS_COUNT_FILE}" "--log-file-format=%i %n")
	fi
	local prc=0 tgt
	tgt=$(dest_target "${dir}/system")
	local -a run=()
	read -r -a run <<<"$(_run_prefix)"
	_rsync_part "system backup of ${src}" "rsync ${src} → ${dir}/system" "${run[@]}" rsync "${args[@]}" "${src_arg}" "${tgt}/" || prc=$?
	_sample_cleanup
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
	# Les sources d'une même famille s'enchaînent SANS ligne vide : leur bloc
	# (transfert puis relevé d'exclusions) se lit comme une suite, et le bilan
	# de la famille vient ensuite, séparé, lui.
	for src in "${srcs[@]}"; do
		if [[ ${src} == "/" ]]; then
			die "${EX_USAGE}" "source / belongs to the 'system' family, not to 'data'."
		fi
		if ! rel=$(source_rel "${src}"); then
			die "${EX_USAGE}" "data path outside DATA_ROOT ($(data_root_path)): ${src}"
		fi
		dest=${dir}/${rel}
		_log_file INFO "data part destination: ${dest}"

		local -a args=(-a --delete --numeric-ids --stats)
		local self_excl=""
		local -a extra=()
		read -r -a extra <<<"$(_rsync_flags "${CFG[RSYNC_ARGS_DATA]}")"
		args+=("${extra[@]}")
		args+=(--info=progress2)
		_sample_prepare "${src}" "data tree (${rel})"
		if ((SAMPLE_COUNT > 0)); then
			# --from0 : liste séparée par des NUL (voir la partie system).
			args+=(--from0 "--files-from=${SAMPLE_LIST}")
		fi
		# Même verrou côté données, ancré sur la racine de CE transfert : une
		# destination posée sous une source n'est pas un refus, c'est un motif
		# d'exclusion — sans lui, le rsync se recopierait lui-même.
		if ! dest_is_remote; then
			self_excl=$(dest_self_exclusion "${src}")
			if [[ -n ${self_excl} ]]; then
				args+=("--exclude=${self_excl}")
				_run_ctx "destination excluded (forced)" "${DEST_RAW}"
			fi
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
			# La référence ne contient pas forcément CETTE entrée : une entrée
			# ajoutée à DATA_PATHS depuis le dernier snapshot n'y est pas, et rsync
			# signale alors « link-dest arg does not exist » puis recopie — le run
			# finissait en success_warnings pour un cas parfaitement normal.
			if repo_dir_exists "$(snap_rel "${prev}")/${rel}"; then
				args+=("--link-dest=$(dest_path "$(snap_dir "${prev}")/${rel}")")
			else
				log_info "no reference for ${src} in ${prev}: first backup of this entry, nothing to link against"
			fi
		fi
		if dest_is_remote; then
			args+=("--rsync-path=$(dest_rsync_path)" -e "$(dest_ssh_cmd)" --stderr=errors)
		fi
		if ((${OPT_DRY_RUN:-0} == 0)); then
			if dest_is_remote; then
				# Le dossier du SNAPSHOT d'abord, avec la même politique que
				# l'arbre system (2750, groupe des journaux). Sans lui, rsync
				# --mkpath créait les parents avec l'umask du serveur : mesuré sur
				# le NAS, `snapshots/data/<id>` sortait en 755 root:root là où
				# `snapshots/system/<id>` était en 2750 root:logbkp — deux arbres
				# aux droits différents pour la même sauvegarde.
				repo_mkdir "$(snap_rel "${id}")" 700 ||
					die "${EX_BACKUP}" "cannot create snapshot on the server: $(dest_path "$(snap_dir "${id}")")"
				# La racine de la famille data n'est la cible d'AUCUN transfert
				# (ce sont les entrées de DATA_PATHS qui le sont), donc rien ne
				# lui donne le mode d'une source. Sans cet appel,
				# `rsync --mkpath` la créait comme parent intermédiaire — où
				# `--chmod` ne s'applique pas : umask du serveur (755) plus le
				# setgid et le groupe hérités de `<id>`. Mesuré sur le NAS :
				# `data/<id>/data` en 2755 root:logbkp quand
				# `system/<id>/system` était en 555 root:root (lui EST la cible
				# du transfert, donc il reçoit les droits de `/`).
				if [[ ${rel} == */* ]]; then
					repo_mkdir "$(snap_rel "${id}")/${rel%/*}" 700 closed ||
						die "${EX_BACKUP}" "cannot create the tree root on the server: $(dest_path "$(snap_dir "${id}")/${rel%/*}")"
				fi
				# « closed » : le dossier du snapshot est une donnée, le groupe des
				# journaux n'a rien à y faire. C'est LUI la porte (700 sans
				# LOG_GROUP, 2750 avec) ; la racine du contenu, elle, portera le
				# mode de la source — c'est ce qu'une restauration doit rendre.
				repo_mkdir "$(snap_rel "${id}")/${rel}" 700 closed ||
					die "${EX_BACKUP}" "cannot create part on the server: $(dest_path "${dest}")"
			else
				# Même règle qu'en ssh : la racine de la famille est créée
				# explicitement (700), sinon `mkdir -p` la faisait naître de
				# l'umask ambiant, avec le setgid hérité de `<id>`.
				if [[ ${rel} == */* ]]; then
					mkdir -p -- "${dir}/${rel%/*}"
					chmod_exact 700 "${dir}/${rel%/*}"
				fi
				mkdir -p -- "${dest}"
				snap_fix_modes "${dir}"
			fi
		fi
		_progress_count_enable "${id}-data-${src}"
		[[ -n ${PROGRESS_COUNT_FILE} ]] && BACKUP_COUNT_FILE[data]=${PROGRESS_COUNT_FILE}
		if [[ -n ${PROGRESS_COUNT_FILE} ]]; then
			args+=("--log-file=${PROGRESS_COUNT_FILE}" "--log-file-format=%i %n")
		fi
		local prc=0 tgt
		tgt=$(dest_target "${dest}")
		local -a run=()
		read -r -a run <<<"$(_run_prefix)"
		_rsync_part "data backup of ${src}" "rsync ${src} → ${dest}" "${run[@]}" rsync "${args[@]}" "$(src_trailing_slash "${src}")" "${tgt}/" || prc=$?
		_sample_cleanup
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
		*) ;;
		esac
		[[ -d ${d} ]] && printf '%s\n' "${d}"
	done | awk '!seen[$0]++' || true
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
		# Le dépôt, pas le répertoire de staging : en simulation `run_dir` est
		# vide (rien n'est créé), et le message annonçait « /meta ».
		ui_dry_row "collecting system metadata" "$(dest_path "$(snap_dir "${id}")/meta")"
		return 0
	fi
	mkdir -p -- "${meta}"
	local started=${SECONDS} rc=0
	# Le chrono suffit à annoncer l'étape : pas de ligne « — running » séparée,
	# qui doublait l'information avant chaque collecte.
	UI_SPIN_BYTES=0
	ui_run_with_spinner "system metadata backup" _meta_system_do "${meta}" || rc=$?
	UI_SPIN_BYTES=1
	((rc == 0)) || return "${rc}"
	local -i elapsed=$((SECONDS - started))
	BACKUP_META_BYTES=$(_local_size_bytes "${meta}" 2>/dev/null) || BACKUP_META_BYTES=0
	[[ ${BACKUP_META_BYTES} =~ ^[0-9]+$ ]] || BACKUP_META_BYTES=0
	local -i mfiles=0
	mfiles=$(find "${meta}" -type f 2>/dev/null | wc -l) || mfiles=0
	# L'emplacement exact de la partie est une information de reprise : il va au
	# journal. Il se lit sur le DÉPÔT, pas sur le dossier de staging — celui-ci
	# vit ici, et l'annoncer en « hôte:/tmp/... » désignait un chemin qui
	# n'existe que sur le poste, sous une forme qui désigne le serveur.
	_log_file INFO "system metadata stored at $(dest_target "$(snap_dir "${id}")/meta")"
	# « 1 tree » tout seul ne dit rien : on nomme l'arbre que ces relevés
	# décrivent. Le bloc système décrit la racine de la machine sauvegardée.
	_run_ok "system metadata backup" \
		"1 tree (/) · $(plural "${mfiles}" file files) · $(fmt_bytes "${BACKUP_META_BYTES}") · $(fmt_duration "${elapsed}")"
	if ((meta_stage != 0)); then
		repo_put_tree "${meta}" "$(snap_rel "${id}")/meta" || {
			log_error "cannot store the meta part: $(dest_path "${dir}/meta")"
			return 1
		}
	fi
	# Après la livraison : le dossier existe (les deux transports), et il se
	# ferme — 700 root:root, sans le groupe des journaux.
	snap_close_meta "${id}"
	return 0
}

# Collecte des métadonnées système dans $1. Séparée de l'orchestration pour
# tourner sous la ligne d'avancement ; elle n'a pas d'état à rendre (les tailles
# et le nombre de relevés sont mesurés après, sur le dossier écrit).
_meta_system_do() {
	local meta=$1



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
		_meta_write "${meta}/disks.txt" lsblk -f || log_warn_row "disks" "lsblk unavailable, disk list skipped"
		# La PILE de stockage, pas seulement les partitions : TYPE dit si le point
		# de montage repose sur une partition simple, un volume LVM, un conteneur
		# LUKS ou une grappe RAID. C'est ce qui permet à la restauration de dire
		# « il faudra recréer les volumes » au lieu de le laisser découvrir.
		_meta_write "${meta}/storage.txt" lsblk -bno NAME,TYPE,FSTYPE,SIZE,MOUNTPOINT ||
			log_warn_row "storage stack" "not surveyed: the restore will not know whether the system ran on LVM or LUKS"
	fi
	# LVM : storage.txt dit qu'il y a des volumes, pas COMMENT ils sont faits.
	# Un groupe se reconstruit avec ses UUID — ceux du VG et, surtout, ceux des
	# PV — et avec le fichier de métadonnées que LVM tient lui-même dans
	# /etc/lvm/backup : sans l'UUID du PV, `vgcfgrestore` répond « PV not found »
	# et le volume reste fermé. On relève donc les trois vues et on copie le
	# fichier du VG, qui est déjà dans l'arbre système mais que personne ne
	# penserait à aller y chercher.
	# Le relevé ne se lance que si LVM est là ET qu'il a des groupes à décrire.
	if have_cmd vgs; then
		local vglist=""
		vglist=$(vgs --noheadings -o vg_name 2>/dev/null) || vglist=""
		if [[ -n ${vglist//[[:space:]]/} ]]; then
			mkdir -p -- "${meta}/lvm"
			_meta_write "${meta}/lvm/vgs.txt" vgs --noheadings --units b \
				-o vg_name,vg_uuid,vg_size,vg_free,vg_extent_size,vg_pv_count,vg_lv_count
			_meta_write "${meta}/lvm/pvs.txt" pvs --noheadings --units b \
				-o pv_name,pv_uuid,vg_name,pv_size,pv_free,pe_start
			_meta_write "${meta}/lvm/lvs.txt" lvs --noheadings --units b -a \
				-o lv_name,vg_name,lv_uuid,lv_size,lv_attr,lv_layout,segtype
			# Le fichier du VG est au format que `vgcfgrestore` avale : le copier
			# ici évite d'avoir à fouiller l'arbre système au moment où ça compte.
			if [[ -d /etc/lvm/backup ]]; then
				mkdir -p -- "${meta}/lvm/backup"
				cp -L -- /etc/lvm/backup/*.conf "${meta}/lvm/backup/" 2>/dev/null || true
			fi
			local nvg
			nvg=$(wc -l <<<"${vglist}")
			log_info_row "LVM" "$(plural "${nvg}" "volume group" "volume groups") surveyed · meta/lvm/"
		fi
	fi
	# RAID logiciel : `mdadm --detail --scan` imprime exactement la ligne que
	# mdadm.conf attend — UUID de la grappe, niveau, membres. C'est elle qui
	# permet de remonter l'array sur des disques neufs (`--assemble --scan`), ou
	# de le recréer à l'identique. Les superblocs, eux, restent sur les disques :
	# ce relevé dit ce qu'était la grappe, pas où en sont ses membres.
	if have_cmd mdadm; then
		local raidscan=""
		raidscan=$(mdadm --detail --scan 2>/dev/null) || raidscan=""
		if [[ -n ${raidscan//[[:space:]]/} ]]; then
			mkdir -p -- "${meta}/raid"
			printf '%s\n' "${raidscan}" >"${meta}/raid/arrays.txt"
			# Le détail par grappe donne la géométrie (taille de chunk, ordre,
			# état des membres) que --scan résume mais ne dit pas.
			local ligne dev re_membre
			# Motif dans une variable : shellcheck lit mal une expression
			# régulière non quotée contenant une classe négative.
			re_membre='/dev/md[^ ]*'
			while IFS= read -r ligne; do
				[[ ${ligne} =~ ${re_membre} ]] || continue
				dev=${BASH_REMATCH[0]}
				_meta_write "${meta}/raid/detail-${dev##*/}.txt" mdadm --detail "${dev}"
			done <<<"${raidscan}"
			if [[ -f /etc/mdadm.conf ]]; then
				cp -L -- /etc/mdadm.conf "${meta}/raid/mdadm.conf" 2>/dev/null || true
			fi
			log_info_row "RAID" "$(plural "$(wc -l <<<"${raidscan}")" "array" "arrays") surveyed · meta/raid/"
		fi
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
		cp -RL -- /etc/cron.d "${meta}/cron/cron.d" 2>/dev/null || true
	fi
	local user
	while IFS= read -r user; do
		[[ -n ${user} ]] || continue
		# Un compte dont le home est sauvegardé par la partie data a sa crontab
		# LÀ-BAS : deux copies décriraient deux fois le même compte.
		_account_in_data "${user}" && continue
		crontab -u "${user}" -l >"${meta}/cron/crontab-${user}.txt" 2>/dev/null || rm -f -- "${meta}/cron/crontab-${user}.txt"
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
		log_warn_row "packages" "unrecognized distribution (${distro:-?}): package list skipped"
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
			# shellcheck disable=SC2016 # $@ et $1 sont les arguments que `sh -c`
			# reçoit : ils se développent DANS l'enfant, pas dans cette ligne.
			ui_run_with_spinner "file capability survey" \
				sh -c 'getcap -r "$@" 2>/dev/null | sort -u >"$1"' _ "${meta}/capabilities.txt" "${capdirs[@]}" || true
		fi
		if [[ -s ${meta}/capabilities.txt ]]; then
			_run_detail "file capabilities" "$(plural "$(wc -l <"${meta}/capabilities.txt")" binary binaries)"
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
			_run_detail "SELinux rules" "$(plural "$(wc -l <"${meta}/selinux/semanage.txt")" "local rule recorded" "local rules recorded") in meta/selinux/semanage.txt (labels recomputed by restorecon)"
		else
			_run_detail "SELinux" "labels not stored, restorecon recomputes them on restore"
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
			_run_detail "systemd timers (system)" "$(plural "${ntim}" "unit enabled" "units enabled")"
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
				_run_detail "systemd timers (${u})" "$(plural "${nut}" "unit enabled" "units enabled")"
			fi
		done
	fi
	# Un lien cassé dans meta/ ne se restaure pas et ne dit rien de la machine :
	# c'est un artefact mort, pas une métadonnée. On le signale plutôt que de le
	# livrer en silence (os-release.txt l'a été pendant plusieurs runs).
	local broken
	broken=$(find "${meta}" -xtype l -printf '%P ' 2>/dev/null | head -c 200) || broken=""
	if [[ -n ${broken} ]]; then
		log_warn_row "broken links" "in meta/ (copied as is): ${broken}"
	fi

	# empreinte du run
	{
		printf 'generated_utc=%s\n' "$(now_utc)"
		printf 'hostname=%s\n' "${HOST_RAW}"
		printf 'tool=%s\n' "${BSNG_APP}"
		printf 'version=%s\n' "${BSNG_VERSION}"
	} >"${meta}/run-info.txt"
}

# Dépôt du résumé data sur le dépôt (sous la ligne d'avancement).
_meta_data_deliver() {
	repo_put_tree "$1" "$2"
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
		ui_dry_row "collecting data metadata" "$(dest_path "$(snap_dir "${id}")/meta")"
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
	# Les homes de cette partie : ce que leurs comptes ont installé, et quand ils
	# se réveillent. Sans cela, restaurer la seule partie data redonne les
	# fichiers mais laisse deviner quoi réinstaller.
	_backup_account_records "${stage}" data
	local -i mbytes=0 mfiles=0
	mbytes=$(_local_size_bytes "${stage}" 2>/dev/null) || mbytes=0
	mfiles=$(find "${stage}" -type f 2>/dev/null | wc -l) || mfiles=0
	# Les arbres décrits, nommés : « 1 tree » n'apprenait rien, et le résumé
	# enregistre précisément ces chemins (TREE_1=… dans summary.env).
	local tree_list="" e shown=0
	for e in "${srcs[@]}"; do
		((shown >= 2)) && { tree_list+=", …"; break; }
		[[ -n ${tree_list} ]] && tree_list+=", "
		tree_list+="${e}"
		shown=$((shown + 1))
	done
	[[ ${mbytes} =~ ^[0-9]+$ ]] || mbytes=0
	# Même forme que la partie system : ouverture, chrono pendant le dépôt du
	# résumé sur le dépôt, puis le bilan.
	local started=${SECONDS} rc=0
	UI_SPIN_BYTES=0
	ui_run_with_spinner "data metadata backup" _meta_data_deliver "${stage}" "$(snap_rel "${id}")/meta" || rc=$?
	UI_SPIN_BYTES=1
	if ((rc != 0)); then
		rm -rf -- "${stage}"
		log_error "cannot store the data metadata: $(dest_path "$(snap_dir "${id}")/meta")"
		return 1
	fi
	rm -rf -- "${stage}"
	# Même règle que pour la partie system : les relevés de la partie data
	# (root.conf, summary.env, cron, packages) ne se listent pas par le groupe
	# des journaux. Sans cet appel, ce dossier héritait du 2750 de repo_put_tree
	# pendant que celui de la partie system était déjà fermé : deux traitements
	# pour la même chose.
	snap_close_meta "${id}"
	_run_ok "data metadata backup" \
		"$(plural "${trees}" tree trees) (${tree_list}) · $(plural "${mfiles}" file files) · $(fmt_bytes "${mbytes}") · $(fmt_duration "$((SECONDS - started))")"
	# Une collecte partielle n'est pas un détail de forme : un arbre déclaré
	# hors de DATA_ROOT n'a pas été enregistré. Le résumé du snapshot le dit
	# (COLLECTED=partial), et la console aussi.
	if [[ ${collected} != ok ]]; then
		log_warn_row "data metadata backup" \
			"collection partial — a declared tree lies outside DATA_ROOT (COLLECTED=${collected})"
	fi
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
		local path candidates rc_walk=0
		# Les candidats passent par un FICHIER, statut testé : dans
		# `< <(find … | shuf)`, un find qui échoue en route TRONQUAIT
		# l'échantillon, et checksums.sha256 restait cohérent avec lui-même —
		# donc `verify --checksums` passait sur une couverture incomplète.
		candidates=$(mktemp "${TMPDIR:-/tmp}/bsng-checksums-XXXXXX") || return 1
		find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*.tmp' \
			-printf '%s\t%p\0' | shuf -z >"${candidates}" || rc_walk=$?
		if ((rc_walk != 0)); then
			rm -f -- "${candidates}"
			return 1
		fi
		{
			while IFS=$'\t' read -r -d '' size path; do
				# « ((condition)) && action » rend 1 quand la condition est
				# FAUSSE — et sous `set -e`, ce 1 tuait la boucle dès le premier
				# fichier sous le plafond : l'échantillon sortait vide, et le
				# bilan annonçait « 0 files » sans que rien ne signale l'erreur.
				if ((size > cap)); then
					continue
				fi
				if ((total + size > budget)); then
					break
				fi
				printf '%s\0' "${path}"
				total=$((total + size))
			done <"${candidates}"
		} | sort -z | xargs -0 -P 0 -n 200 -r sha256sum | LC_ALL=C sort -k2
		rm -f -- "${candidates}"
		return
	fi
	find . -type f ! -name 'checksums.sha256' ! -name '.checksums.*.tmp' -print0 |
		sort -z | xargs -0 -r sha256sum
}

# Calcule checksums.sha256 à la racine du snapshot (chemins relatifs, triés).
# Coût : lecture complète du snapshot. À la demande (CHECKSUMS ou --checksums).
# Taille apparente d'un dossier LOCAL. `dest_size_bytes` interroge le dépôt par
# le transport : sur un dossier de staging (les métadonnées s'écrivent ici, puis
# rejoignent le dépôt) il mesurait le mauvais chemin, et rendait 0 en ssh — la
# ligne « metadata » du récapitulatif disparaissait alors sans rien dire.
_local_size_bytes() {
	local out
	out=$(du -s --apparent-size -B1 -- "$1" 2>/dev/null | awk 'NF { v = $1 } END { print v }')
	[[ ${out} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${out}"
}

# Assistant distant sous la ligne d'avancement : sa sortie est capturée, son
# code de retour remonte.
_checksums_record_remote() {
	local dir=$1
	shift
	dest_verify_helper record "$(dest_path "${dir}")" "$@"
}

backup_checksums() {
	local id=$1 mode=${2:-full} dir tmp
	# Budget d'octets pour l'échantillon : le coût ne dépend ni de la taille du
	# snapshot ni de ce que le hasard tire. 0 = tout lire, donc « full ».
	local -i budget=0
	if [[ ${mode} == random ]]; then
		budget=$(parse_bytes "${CFG[CHECKSUM_SAMPLE]:-512M}") || budget=0
		((budget == 0)) && mode=full
	fi
	if dest_is_remote; then
		# En ssh, le calcul tourne SUR le serveur (bsng-verify) : la lecture se fait
		# sur son disque, aucune donnée ne remonte. Sans l'assistant, on refuse en
		# le nommant — un snapshot sans empreintes doit se savoir.
		dir=$(snap_dir "${id}")
		local -a extra=()
		[[ ${mode} == random ]] && extra=(--budget "${budget}")
		local hout hrc=0 ck_out=""
		# Sous la ligne d'avancement : le calcul lit le disque du NAS (600 000
		# fichiers à parcourir, 1 Gio à hacher) et dure des minutes. Sans cela,
		# le run restait muet après la dernière ligne de métadonnées, et
		# paraissait bloqué.
		# Surtout PAS de substitution de commande ici : elle capterait la ligne
		# d'avancement elle-même, et l'étape redeviendrait muette. La sortie de
		# la commande va dans un fichier, l'affichage reste sur le terminal.
		ck_out=$(mktemp)
		# Le « débit » de cette étape ne veut rien dire (quelques centaines
		# d'octets de liste écrites) : seul le chrono compte.
		UI_SPIN_BYTES=0
		ui_spin_capture "SHA-256 checksums (${SNAP_FAMILY})" "${ck_out}" \
			_checksums_record_remote "${dir}" "${extra[@]}" || hrc=$?
		UI_SPIN_BYTES=1
		hout=$(cat -- "${ck_out}" 2>/dev/null)
		rm -f -- "${ck_out}"
		if ((hrc != 0)) || [[ ${hout} != *CHECKED=* ]]; then
			die "${EX_BACKUP}" "checksums impossible over ssh: ${DEST_VERIFY_HELPER} returned ${hrc} (${hout:-no message}). Install the helper on the server: sudo bash prepare-nas.sh --apply (or disable CHECKSUMS)."
		fi
		local hcount
		hcount=$(printf '%s\n' "${hout}" | sed -n 's/^CHECKED=//p' | head -1)
		if [[ ${mode} == random ]]; then
			_run_ctx "SHA-256 checksums (${SNAP_FAMILY})" "$(plural "${hcount}" file) (sample, computed on the server)"
		else
			_run_ctx "SHA-256 checksums (${SNAP_FAMILY})" "$(plural "${hcount}" file) (computed on the server)"
		fi
		return 0
	fi
	dir=$(snap_dir "${id}")
	tmp="${dir}/.checksums.$$.tmp"
	# Pas d'annonce en phrase : le compteur d'avancement porte déjà le libellé,
	# et une ligne « computing … (full read) » suivie de la ligne de résultat
	# « … 34 files » disait deux fois la même chose, sur deux mises en forme
	# différentes. Le journal garde la trace du mode.
	log_debug "SHA-256 checksums (${SNAP_FAMILY}): mode ${mode}, budget $(fmt_bytes "${budget}")"
	UI_SPIN_BYTES=0
	if ! ui_run_with_spinner "SHA-256 checksums (${SNAP_FAMILY})" \
		_ui_capture_to "${tmp}" _checksums_compute "${dir}" "${mode}" "${budget}"; then
		UI_SPIN_BYTES=1
		rm -f -- "${tmp}"
		log_warn_row "checksums" "checksum computation failed"
		return 1
	fi
	UI_SPIN_BYTES=1
	mv -f -- "${tmp}" "${dir}/checksums.sha256"
	local count
	count=$(wc -l <"${dir}/checksums.sha256" | tr -d ' ')
	if [[ ${mode} == random ]]; then
		_run_ctx "SHA-256 checksums (${SNAP_FAMILY})" "$(plural "${count}" file) (sample)"
	else
		_run_ctx "SHA-256 checksums (${SNAP_FAMILY})" "$(plural "${count}" file)"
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
	# Les métadonnées font partie du snapshot : pas de ligne vide entre le
	# transfert de la partie et son relevé, c'est la même étape du run.
	if [[ ${fam} == "data" ]]; then
		backup_meta_data "${id}" || return $?
	else
		backup_meta "${id}" || return $?
	fi
	return 0
}

# Tout ce qu'il faut avant d'écrire le premier octet, exécuté sous la ligne
# d'avancement : préflight, restes d'un run interrompu, existence du snapshot,
# dossiers des arbres, références. Rien de ce qui tient dans un descripteur
# (le verrou) ni aucun tableau partagé ne doit passer par ici : le sous-shell
# les perdrait. Le résultat revient par le fichier d'état.
_backup_prepare() { # $1=id $2=fichier d'état $3=dry
	local id=$1 state=$2 dry=$3
	local fam candidate

	dest_preflight

	if ((dry == 0)); then
		# Les restes d'un run interrompu se nettoient ARBRE PAR ARBRE.
		for fam in "${SNAP_FAMILIES[@]}"; do
			SNAP_FAMILY=${fam}
			snap_clean_incomplete
		done
		SNAP_FAMILY=system
	fi

	if repo_dir_exists "snapshots/system/${id}" || repo_dir_exists "snapshots/data/${id}"; then
		die "${EX_BACKUP}" "snapshot ${id} already exists."
	fi

	if ((dry == 0)); then
		for fam in "${fams[@]}"; do
			SNAP_FAMILY=${fam}
			_make_snap_dirs "${id}"
		done
	fi

	: >"${state}"
	for fam in "${fams[@]}"; do
		# La référence appartient à CET arbre : poser l'arbre avant de la
		# chercher, sinon le manifeste lu serait celui de l'autre famille.
		SNAP_FAMILY=${fam}
		candidate=""
		if candidate=$(snap_prev_with_part "${id}" "${fam}"); then
			:
		else
			candidate=""
		fi
		printf 'prev:%s=%s\n' "${fam}" "${candidate}" >>"${state}"
	done
	{
		printf 'fs_type=%s\n' "${DEST_FS_TYPE:-}"
		printf 'fs_device=%s\n' "${DEST_FS_DEVICE:-}"
		printf 'fs_mount=%s\n' "${DEST_FS_MOUNT:-}"
	} >>"${state}"
	SNAP_FAMILY=system
	return 0
}

# Compte les fichiers et mesure la taille de chaque arbre, pour le résumé.
# Séparée pour tourner sous une seule ligne d'avancement : ces parcours sont
# ce qui fait attendre après les empreintes, et deux spinners qui apparaissent
# puis s'effacent ne disent rien de la durée totale.
# Un seul parcours par arbre pour la conclusion : le compte des fichiers et,
# quand il y a un instantané précédent, la liste des disparus. Deux parcours
# par arbre coûtaient une minute chacun sur un dépôt USB ; le compte se lit sur
# la liste déjà construite.

# Listes de suppressions préparées par la conclusion, livrées par le flush.
declare -gA DEL_FILE=()

_backup_conclude() { # $1=id $2=fichier d'état
	local id=$1 state=$2 fam cf n size
	: >"${state}"
	for fam in "${fams[@]}"; do
		SNAP_FAMILY=${fam}
		cf=$(mktemp) || continue
		# Le CONTENU de l'arbre, pas le répertoire du snapshot entier : les
		# métadonnées sont comptées à part (`meta:<arbre>`) et annoncées
		# séparément dans le bilan. Compter tout le répertoire mélangeait les
		# deux, et le manifeste annonçait un total qui ne décrivait aucun arbre.
		dest_count_files "$(snap_dir "${id}")/${fam}" "${cf}" || true
		n=$(cat -- "${cf}" 2>/dev/null) || n=0
		rm -f -- "${cf}"
		[[ ${n} =~ ^[0-9]+$ ]] || n=0
		printf 'files:%s=%s\n' "${fam}" "${n}" >>"${state}"
		# Métadonnées de la partie : quelques fichiers, comptés à part.
		if repo_dir_exists "$(snap_rel "${id}")/meta"; then
			cf=$(mktemp) || cf=""
			if [[ -n ${cf} ]]; then
				dest_count_files "$(snap_dir "${id}")/meta" "${cf}" || true
				n=$(cat -- "${cf}" 2>/dev/null) || n=0
				rm -f -- "${cf}"
				[[ ${n} =~ ^[0-9]+$ ]] || n=0
				printf 'meta:%s=%s\n' "${fam}" "${n}" >>"${state}"
			fi
		fi
		size=$(snap_size_bytes "${id}") || size=0
		[[ ${size} =~ ^[0-9]+$ ]] || size=0
		printf 'size:%s=%s\n' "${fam}" "${size}" >>"${state}"
		# Suppressions : deux parcours côté dépôt, ici, pour que l'attente soit
		# dans ce chrono et non dans celui de la livraison des journaux.
		local prev="" dl=""
		prev=$(snap_prev_with_part "${id}" "${fam}" 2>/dev/null) || prev=""
		if [[ -n ${prev} ]]; then
			dl=$(mktemp) || dl=""
			if [[ -n ${dl} ]] && _changes_deletions "$(snap_dir "${prev}")/${fam}" \
				"$(snap_dir "${id}")/${fam}" "$(dest_rsync_path)" >"${dl}" 2>/dev/null; then
				printf 'del:%s=%s\n' "${fam}" "${dl}" >>"${state}"
			else
				[[ -n ${dl} ]] && rm -f -- "${dl}"
			fi
		fi
	done
	SNAP_FAMILY=system
	return 0
}

cmd_backup() {
	# Root n'est pas une formalité : sans lui /etc/shadow est illisible, les
	# capacités (security.capability) et les xattrs ne sont pas relevés, et
	# « btrfs subvolume list » répond « Operation not permitted ». La sauvegarde
	# serait alors incomplète SANS le dire — exactement ce que ce dépôt refuse.
	# Chaque famille en dépend, et ses métadonnées avec elle.
	# Root, ou le mode --user. Dans ce mode les quatre raisons ci-dessus ne
	# tiennent pas : le home du compte n'a ni /etc/shadow, ni capacités, ni
	# sous-volumes btrfs à décrire, et ses xattrs se lisent sans privilège.
	if ((EUID != 0)) && [[ ${BSNG_TESTING:-0} != 1 ]] && ! user_mode_on; then
		# Une configuration venue du centre utilisateur est la signature d'un run
		# --user : le rappeler ici évite de chercher pourquoi le root manque,
		# alors que le mode existe justement pour ne pas en avoir.
		local hint=""
		case ${BSNG_CONFIG_FILE:-} in
		"$(user_config_dir)"/*) hint=" This configuration lives in $(user_config_dir): add --user to run it as the account." ;;
		*) ;;
		esac
		die "${EX_CONFIG}" "backup must run as root: without it /etc/shadow, capabilities, xattrs and the btrfs topology are not collected (sudo or pkexec).${hint}"
	fi
	need_cmd rsync
	need_cmd findmnt
	need_cmd flock

	# Commande qui écrit : elle peut convertir un ancien
	# DEST_TRANSPORT=local, une fois, dans le fichier de configuration. Pas en
	# simulation : `backup --dry-run` réécrivait le fichier (mesuré : « local »
	# devenait « mountpoint »), donc changeait le transport sans confirmation.
	if ((${OPT_DRY_RUN:-0} == 0)); then
		export BSNG_CONFIG_MIGRATE=1
	fi
	ctx_load
	if user_mode_on; then
		# Ce que le mode a le droit d'écrire : data, et rien d'autre. Le mode ne
		# sauvegarde pas la machine, donc `system` et `all` sont des erreurs
		# d'usage — pas des silences qui produiraient un snapshot incomplet.
		local fam
		for fam in ${OPT_ONLY_RAW:-}; do
			case ${fam} in
			data) ;;
			system | all)
				die "${EX_USAGE}" "--user saves the calling account's home: --only data is implied (got --only ${fam})."
				;;
			*) ;; # une valeur inconnue est refusée par la validation, plus loin
			esac
		done
		is_true "${CFG[BACKUP_DATA]:-true}" ||
			die "${EX_USAGE}" "--user: BACKUP_DATA=false leaves nothing to save (set it to true)."
		if [[ -z ${OPT_ONLY_RAW:-} ]]; then
			# Sans --only, la configuration décide des familles — mais le mode
			# --user n'en connaît qu'une. Les deux variables sont posées : la
			# première empêche le bloc « interrupteurs de la configuration » de
			# remettre system, la seconde est ce que le run lit vraiment.
			OPT_ONLY_RAW="data"
			OPT_PARTS="data"
			log_debug "user mode: only the data family is written"
		fi
		# DATA_ROOT = home de l'appelant, DATA_PATHS dedans : vérifié ici, avant
		# la première écriture, comme le reste des conditions du mode.
		user_validate_sources
	fi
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

	# Les familles de CE run, dites une fois pour toutes les conclusions. Un
	# minuteur ne laisse que cette ligne dans journalctl — l'argv de l'unité
	# n'y est pas — et « backup <id> success » ne disait pas si le run avait
	# écrit system, data, ou les deux. Posée ici, avant les contrôles du
	# dépôt : un run qui meurt sur un dossier refusé doit encore nommer ce
	# qu'il devait écrire. Globale : la conclusion d'échec part d'un piège,
	# hors de portée des locales de cette fonction.
	local -a fam_words=()
	read -r -a fam_words <<<"${OPT_PARTS}"
	local fam_desc
	printf -v fam_desc '%s, ' "${fam_words[@]}"
	BSNG_RUN_PARTS=${fam_desc%, }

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

	# Le titre AVANT toute préparation. Il était écrit une fois le dépôt
	# reconnu, les identifiants vérifiés et les dossiers créés — soit, en ssh,
	# plusieurs connexions au serveur : la console restait vide quelques
	# secondes, et rien ne disait ce qui se passait.
	log_title "${BSNG_APP} ${BSNG_VERSION} — start ${started_local}"
	ui_blank
	# Le travail de préparation est muet par nature (allers-retours vers le
	# dépôt) : un compteur le rend visible.
	ui_ticker_start "preparing the destination"

	local id base tag=${OPT_TAG}
	# --sample marque son instantané : dans `list`, un snapshot de test ne doit
	# pas se confondre avec une sauvegarde.
	if [[ -n ${OPT_SAMPLE_ARG:-} && ${tag} != *sample* ]]; then
		tag="${tag:+${tag}-}sample"
	fi
	# En --user, TOUT instantané porte USERDATA : dans `list`, dans une archive ou
	# sur le serveur, « ce snapshot vient du dépôt du compte, pas de la machine »
	# se lit dans l'identifiant, sans ouvrir le manifeste ni se fier au nom de
	# l'hôte. Composé comme `sample` (le tag de l'utilisateur d'abord, le nôtre
	# en queue), donc stable pour un `*USERDATA` de script.
	if user_mode_on && [[ ${tag} != *USERDATA* ]]; then
		tag="${tag:+${tag}-}USERDATA"
	fi
	base=$(snap_new_id "${tag}")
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
		# UN relevé PAR ARBRE : la section « system part » n'a rien à faire
		# dans l'arbre data. La base est posée ici, le suffixe par famille
		# plus bas (la famille n'est pas encore connue).
		BSNG_EXCL_BASE=${run_dir}/${id}
		BSNG_EXCL_LOCAL=${BSNG_EXCL_BASE}.exclusions.txt
		RSYNC_LOG=${run_dir}/${id}.rsync.log
	else
		BSNG_LOG_LOCAL=${LOG_DIR}/${id}.log
		BSNG_EXCL_BASE=""
		BSNG_EXCL_LOCAL=${dir}/logs/exclusions.txt
		RSYNC_LOG=${LOG_DIR}/${id}.rsync.log
	fi
	# identifiant figé : l'alerte d'échec (piège EXIT) le cite
	BSNG_RUN_ID=${id}

	# Progression live : fichier volatile LOCAL, jamais sur le dépôt.
	# Seule une sauvegarde peut ne rien écrire tout en avançant (déduplication) :
	# c'est le seul endroit où « links » a un sens.
	UI_SPIN_ZERO_TEXT="links"
	PROGRESS_FILE=""
	if [[ -n ${run_dir} ]]; then
		PROGRESS_FILE=${run_dir}/${id}.progress
		: >"${PROGRESS_FILE}" 2>/dev/null || PROGRESS_FILE=""
		_run_file_share "${PROGRESS_FILE}"
	fi
	# Les autres fichiers volatils du run (journal, journal rsync, relevé
	# d'exclusions) suivent la même règle que la progression : lisibles par le
	# groupe de journaux, invisibles aux autres.
	_run_file_share "${BSNG_LOG_LOCAL}"
	[[ -n ${RSYNC_LOG:-} ]] && _run_file_share "${RSYNC_LOG}"
	[[ -n ${BSNG_EXCL_LOCAL:-} ]] && _run_file_share "${BSNG_EXCL_LOCAL}"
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
			# DEUX allers-retours, pas six : la charpente partagée d'un côté
			# (2750, groupe des journaux), l'arbre fermé de l'autre. Chaque
			# `repo_mkdir` séparé ouvrait sa propre session ssh — six connexions
			# avant la première ligne du run.
			# Les arbres aussi sont PARTAGÉS (2750 root:<groupe des journaux>) :
			# ce sont eux qu'il faut traverser pour atteindre
			# `snapshots/<arbre>/<id>/logs/backup.log`. En 700, `sudo cat` était
			# la seule façon de lire un journal — mesuré sur le NAS comme en
			# local, quel que soit le groupe de l'utilisateur. Le CONTENU d'un
			# snapshot reste fermé : `<id>/<arbre>` est créé en 700 plus bas.
			# Seulement les arbres de CE run : un run --user n'écrit que data, et
			# un `system/` vide dans le dépôt se lisait comme un arbre oublié.
			local -a tree_dirs=() tf
			for tf in ${OPT_PARTS}; do
				tree_dirs+=("${SNAP_ROOT}/${tf}")
			done
			repo_mkdir_many 700 share "${DEST_META}" "${DEST_REPO}" "${LOG_DIR}" \
				"${SNAP_ROOT}" "${tree_dirs[@]}" ||
				die "${EX_BACKUP}" "cannot create the repository skeleton: $(dest_path "${DEST_REPO}")"
		else
			local -a tree_dirs=() tf
			for tf in ${OPT_PARTS}; do
				tree_dirs+=("${SNAP_ROOT}/${tf}")
			done
			mkdir -p -- "${LOG_DIR}" "${SNAP_ROOT}" "${tree_dirs[@]}"
			# Rien en 700 ici : même raison qu'en ssh, les arbres doivent être
			# traversables jusqu'aux journaux.
			# le groupe doit pouvoir TRAVERSER jusqu'aux journaux : .backupsystem en
			# 700 root bloquait l'accès même quand logs/ était en 2750
			log_share "${DEST_META}" "${DEST_REPO}" "${SNAP_ROOT}" "${LOG_DIR}" \
				"${tree_dirs[@]}" "${LOG_DIR}"/*.log
		fi
		# Un dépôt --user n'a pas d'arbre système : un `snapshots/system` vide,
		# laissé par une version antérieure du run, se lit comme un arbre oublié
		# plutôt que comme une absence voulue.
		if user_mode_on && ! dest_is_remote && [[ -d ${SNAP_ROOT}/system ]] &&
			[[ -z $(find "${SNAP_ROOT}/system" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) ]]; then
			rmdir -- "${SNAP_ROOT}/system" 2>/dev/null || true
		fi
		: >>"${RSYNC_LOG}" 2>/dev/null || true
		_run_file_share "${RSYNC_LOG}"
		log_open "${BSNG_LOG_LOCAL}" noshare
		# Sonde UNIQUE du journal rsync, une fois les dossiers du dépôt créés.
		# En ssh son chemin reste celui du serveur : il n'existe pas ici, le run
		# continue sans journal, et l'avertissement ne doit sortir qu'une fois —
		# les parties s'exécutent dans un sous-shell (spinner), donc un drapeau
		# posé là-bas ne remonterait pas et il sortait une fois par partie.
		RUNCMD_UNWRITABLE_LOG=""
		if [[ -n ${RSYNC_LOG} ]] && ! { : 2>/dev/null >>"${RSYNC_LOG}"; }; then
			RUNCMD_UNWRITABLE_LOG=${RSYNC_LOG}
			log_warn_row "unwritable log" "${RSYNC_LOG} (output sent to stdout)"
		fi
	fi
	# La préparation est finie : le compteur s'efface, et le bloc de contexte
	# vient sous le titre posé au début du run.
	ui_ticker_stop
	# Le transport D'ABORD : on atteint le dépôt par un transport, puis on nomme
	# le chemin. « destination » seule laissait croire à un chemin local dans un
	# run ssh, où ce chemin n'existe que sur le serveur.
	# Le contrôle du transport a lieu ici : le titre est déjà écrit, et sa ligne
	# rejoint le bloc libellé/valeur au lieu d'un « [INFO] … : … » bancal.
	dest_check_transport
	if [[ -n ${DEST_TRANSPORT_DESC} ]]; then
		_run_ctx "transport ($(dest_transport))" "${DEST_TRANSPORT_DESC}"
	fi
	_run_ctx destination "${DEST_RAW}"
	_run_ctx host "${HOST_SAFE}"
	_run_ctx snapshot "${id}"

	# --- préparation : tout ce qu'il faut avant le premier octet --------------
	# Une seule ligne, avec son chrono : ce sont six ou sept allers-retours vers
	# le dépôt (type de FS, espace libre, verrou, restes d'un run interrompu,
	# existence du snapshot, dossiers des arbres, références). À la sortie, le
	# run a tout pour commencer.
	local -a parts=()
	read -r -a parts <<<"${OPT_PARTS}"
	local part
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
				*) ;;
			esac
		done
	fi


	# Le verrou tient par un descripteur du shell : il reste dans le parent,
	# un sous-shell le relâcherait en mourant.
	((dry == 0)) && dest_lock

	local prep_state prep_out rc_prep=0 prep_started=${SECONDS}
	prep_state=$(mktemp)
	prep_out=$(mktemp)
	UI_SPIN_BYTES=0
	ui_spin_capture "preparation" "${prep_out}" _backup_prepare "${id}" "${prep_state}" "${dry}" || rc_prep=$?
	UI_SPIN_BYTES=1
	# Ce que la préparation avait à dire (espace libre, disques partagés) sort
	# après le chrono : sous la ligne d'avancement, il serait capturé et muet.
	if [[ -s ${prep_out} ]]; then
		cat -- "${prep_out}"
	fi
	rm -f -- "${prep_out}"
	if ((rc_prep != 0)); then
		rm -f -- "${prep_state}"
		exit "${rc_prep}"
	fi
	# Le sous-shell a calculé ; on récupère de quoi continuer.
	local k v fam_prep
	while IFS='=' read -r k v; do
		case ${k} in
		prev:*) BACKUP_PREV_OF["${k#prev:}"]=${v} ;;
		fs_type) DEST_FS_TYPE=${v} ;;
		fs_device) DEST_FS_DEVICE=${v} ;;
		fs_mount) DEST_FS_MOUNT=${v} ;;
		*) : ;;
		esac
	done <"${prep_state}"
	rm -f -- "${prep_state}"
	# Le bilan ferme la préparation : à partir d'ici, tout ce qu'il faut pour
	# écrire le premier octet est en place. Les références trouvées suivent, en
	# lignes de contexte.
	_run_ok "preparation" \
		"destination, lock and references ready · $(fmt_duration "$((SECONDS - prep_started))")"
	for fam_prep in "${fams[@]}"; do
		_run_ctx "${fam_prep} reference" "${BACKUP_PREV_OF[${fam_prep}]:-none}"
	done

	local rc=0
	local -a parts=()
	read -r -a parts <<<"${OPT_PARTS}"
	local part

	# Remis à zéro AVANT tout avertissement : les codes posés plus bas (famille
	# data non demandée, --link-dest, rsync 23/24) doivent survivre.
	BACKUP_WARNING_CODES=""
	BACKUP_LITERAL=0
	BACKUP_RSYNCED=0
	BACKUP_STATS_MISSING=0
	BACKUP_META_BYTES=0
	BACKUP_WARNING_MSGS=()

	# Règle simple et sans exception : la partie system ne copie JAMAIS /home ni
	# les arbres de DATA_PATHS. Ils appartiennent à la partie data, un point
	# c'est tout — une exclusion qui dépend des familles demandées rend le
	# contenu d'un snapshot imprévisible.
	SYSTEM_OVERLAP=()
	mapfile -t SYSTEM_OVERLAP < <(_system_overlap_excludes)
	local -i data_requested=0 system_requested=0
	for part in "${fams[@]}"; do
		[[ ${part} == data ]] && data_requested=1
		[[ ${part} == system ]] && system_requested=1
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
	# On n'annonce que les listes des arbres du run : en `--only system`, la
	# liste data ne sert à rien et laissait croire qu'elle s'appliquait.
	((system_requested != 0)) &&
		_run_ctx "exclusion lists (system)" "${excluded_list}${CFG[EXCLUDE_SYSTEM]}"
	((data_requested != 0)) &&
		_run_ctx "exclusion lists (data)" "${CFG[EXCLUDE_DATA]}"
	if [[ -n ${PROGRESS_FILE} ]]; then
		# La commande que l'UTILISATEUR peut réellement lancer : le répertoire de
		# run est privé (700) et le run tourne sous sudo.
		_run_ctx progress "$(progress_follow_cmd "${PROGRESS_FILE}")"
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

	# une seule fois par run, quelles que soient les familles demandées
	_rsync_flags_note

	# Une ligne vide ferme le bloc de contexte : sans elle, la première famille
	# colle à « progression » (ou à la dernière liste d'exclusions).
	ui_blank
	local -i tree_seen=0 log_pos=0
	local last_fam=""
	for fam in "${fams[@]}"; do
		# Pose explicite : cette famille s'écrit dans CET arbre.
		SNAP_FAMILY=${fam}
		# Le relevé d'exclusions de CET arbre, et de lui seul : chaque arbre
		# garde son journal, son rsync.log et son relevé.
		if [[ -n ${BSNG_EXCL_BASE:-} ]]; then
			BSNG_EXCL_LOCAL=${BSNG_EXCL_BASE}.${fam}.exclusions.txt
		else
			BSNG_EXCL_LOCAL=$(snap_dir "${id}")/${fam}/logs/exclusions.txt
		fi
		((tree_seen > 0)) && ui_blank
		tree_seen=1
		# La fenêtre de CETTE famille s'ouvre ici (les journaux sont des flux :
		# on les tranche par position/instant, pas par contenu).
		log_pos=0
		[[ -f ${BSNG_LOG_LOCAL} ]] && log_pos=$(stat -c %s -- "${BSNG_LOG_LOCAL}" 2>/dev/null)
		BACKUP_WIN_FROM[${fam}]=${log_pos}
		BACKUP_TIME_FROM[${fam}]=$(now_local)
		if [[ -n ${last_fam} ]]; then
			BACKUP_WIN_TO[${last_fam}]=$((log_pos - 1))
			BACKUP_TIME_TO[${last_fam}]=$(now_local)
		fi
		last_fam=${fam}
		_backup_run_parts "${id}" "${BACKUP_PREV_OF[${fam}]:-}" "${fam}" || rc=$?
		((rc == 0)) || break
	done
	if [[ -n ${last_fam} ]]; then
		log_pos=$(stat -c %s -- "${BSNG_LOG_LOCAL}" 2>/dev/null) || log_pos=0
		BACKUP_WIN_TO[${last_fam}]=${log_pos}
		# Pas de borne haute : la dernière partie va jusqu'à la fin du run.
		BACKUP_TIME_TO["${last_fam}"]=""
	fi

	if ((dry != 0)); then
		# Une ligne vide ferme le bloc des transferts : le bilan de fin se lit
		# comme un résultat, pas comme la dernière ligne d'un des deux relevés.
		ui_blank
		_run_ok "dry run finished" "no file written (snapshot ${id})"
		# Même règle que pour un run réel : une ligne, même sous --quiet. Un
		# mode simulation silencieux ne dit pas s'il a tourné.
		log_conclusion "backup (${BSNG_RUN_PARTS}) ${id}: dry run, nothing written$(dest_conclusion_context)"
		_run_end_title
		return "${EX_OK}"
	fi

	# Empreintes : false | random | full. --checksums force « full » pour CE run.
	# « random » enregistre un échantillon : moins cher sur un gros snapshot, mais
	# il ne couvre qu'une partie des fichiers — le manifeste dit lequel des deux.
	# Chaque arbre a son checksums.sha256 : les empreintes se calculent par arbre.
	local checksums="no"
	local ck_mode=${CFG[CHECKSUMS]:-false} ck_forced=0
	if ((${OPT_CHECKSUMS:-0} != 0)); then
		# Le drapeau ne « demande » pas des empreintes : il impose le mode le plus
		# cher, y compris quand la configuration dit `random`. Un run qui passe de
		# quelques secondes à une heure doit le dire avant de commencer.
		[[ ${ck_mode} == false ]] || ck_forced=1
		ck_mode=full
	fi
	if ((rc == 0)) && [[ ${ck_mode} != "false" ]]; then
		# Une ligne vide sépare le calcul des empreintes des transferts : c'est
		# une autre étape, sur le disque du dépôt, pas la fin de la précédente.
		ui_blank
		checksums=${ck_mode}
		if ((ck_forced != 0)); then
			_run_ctx "checksums" \
				"full read — forced by --checksums (config says ${CFG[CHECKSUMS]:-false})"
		fi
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
	# Un compte PAR ARBRE : le manifeste d'un arbre ne décrit que lui. Un
	# compteur unique y écrivait le total, donc le même chiffre dans les deux
	# manifestes (constaté : « files 676 514 » identique pour system et data).
	local -A files_of=() size_of=()
	if ((rc == 0)); then
		# Compter les fichiers et mesurer chaque arbre demande de le PARCOURIR :
		# deux familles, deux parcours, plus la mesure de chaque arbre pour le
		# manifeste. Une seule phase, un seul chrono, et le résumé s'affiche
		# quand tout est là.
		local conc_state conc_out rc_conc=0
		conc_state=$(mktemp)
		conc_out=$(mktemp)
		UI_SPIN_BYTES=0
		ui_spin_capture "conclusion" "${conc_out}" _backup_conclude "${id}" "${conc_state}" || rc_conc=$?
		UI_SPIN_BYTES=1
		[[ -s ${conc_out} ]] && cat -- "${conc_out}"
		rm -f -- "${conc_out}"
		if ((rc_conc == 0)); then
			local ck cv
			while IFS='=' read -r ck cv; do
				case ${ck} in
				files:*)
					# La ligne est « files:<arbre>=<n> » : `read` coupe au premier
					# « = », donc l'arbre est dans la clé et le compte dans `cv`.
					files_of["${ck#files:}"]=${cv}
					files=$((files + cv))
					;;
				meta:*)
					meta_file_count=$((meta_file_count + cv))
					;;
				size:*) size_of["${ck#size:}"]=${cv} ;;
				del:*) DEL_FILE["${ck#del:}"]=${cv} ;;
				*) : ;;
				esac
			done <"${conc_state}"
		fi
		rm -f -- "${conc_state}"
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
			snap_write_manifest "${id}" "failed" "${fam}" "${started}" "${duration}" "${size}" \
				"${files_of[${fam}]:-0}" "${checksums}" "" "" || true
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
	BACKUP_STATUS=""
	local warnings_flag="" warning_codes=""
	if [[ -n ${BACKUP_WARNING_CODES} ]]; then
		status="success_warnings"
		warnings_flag="1"
		warning_codes=${BACKUP_WARNING_CODES}
	fi
	# Le verdict est connu ici et livré par _flush_logs_do, qui tourne après le
	# résumé : chaque arbre reçoit la ligne dans SA tranche de journal, sans
	# embarquer le récit de l'autre partie.
	BACKUP_STATUS=${status}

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
		dest_assert_written "$(snap_dir "${id}")" "${fam}"
		size=${size_of[${fam}]:-0}
		total_size=$((total_size + size))
		# SYSTEM_EXCLUDES ne décrit que la partie system : il n'a de sens que
		# dans l'arbre system.
		local excludes_flag=""
		if [[ ${fam} == system ]]; then
			excludes_flag=${SYSTEM_EXCLUDES_FLAG:-}
		fi
		snap_write_manifest "${id}" "${status}" "${parts_str}" "${started}" "${duration}" "${size}" \
			"${files_of[${fam}]:-0}" "${checksums}" "${warnings_flag}" "${warning_codes}" "${excludes_flag}"
		# Le snapshot emporte son mode d'emploi et la configuration qui l'a
		# produit : un arbre de sauvegarde doit se remonter sans la machine qui
		# l'a écrit, et sans cette documentation sous la main.
		snap_write_docs "${id}" "${fam}" "${status}" "${size}" "${files_of[${fam}]:-0}" "${checksums}" "${started}"
		snap_set_latest "${id}"
	done
	size=${total_size}

	ui_blank
	_run_ok "snapshot created" "${id}"
	local trees_desc=${BSNG_RUN_PARTS}
	ui_kv "trees" "${trees_desc}"
	# Même écriture que partout ailleurs (« 21m52s »), pas des secondes nues :
	# 1312s se convertit de tête, 21m52s se lit.
	ui_kv "duration" "$(fmt_duration "${duration}")"
	if ((meta_file_count > 0)); then
		# `files` compte le CONTENU des arbres (c'est ce que portent les
		# manifestes depuis le découpage par arbre) : les métadonnées ne s'y
		# ajoutent pas, elles se lisent à part. Les soustraire donnait un compte
		# négatif dès qu'un run avait plus de fichiers de métadonnées que de
		# fichiers — mesuré : « files -29 (+ 32 metadata) ».
		ui_kv "files" "$(_fmt_thousands "${files}") (+ $(_fmt_thousands "${meta_file_count}") metadata)"
	else
		ui_kv "files" "$(_fmt_thousands "${files}")"
	fi
	ui_kv "apparent size" "$(fmt_bytes "${size}")"
	if ((BACKUP_STATS_MISSING != 0)); then
		# Ni zéro ni une valeur : la mesure n'a pas eu lieu. Le dire évite de
		# chercher une panne de déduplication qui n'existe pas.
		ui_kv "data written" "unknown (rsync statistics missing from the log)"
	elif ((BACKUP_RSYNCED != 0)); then
		# Le chiffre qui compte sur un dépôt dédupliqué : ce que ce run a
		# réellement écrit. Un rapport dérisoire face à la taille apparente (2,9
		# Kio pour 53 Gio) se lit comme une mesure cassée : on dit que c'est de la
		# déduplication, sinon on cherche une panne qui n'existe pas.
		local written_desc
		written_desc=$(fmt_bytes "${BACKUP_LITERAL}")
		if ((BACKUP_LITERAL == 0)); then
			written_desc+=" (nothing new: every file was already in the repository)"
		elif ((size > 0 && BACKUP_LITERAL < size / 100)); then
			written_desc+=" (deduplicated: the rest was already in the repository)"
		fi
		ui_kv "data written" "${written_desc}"
	fi
	if ((BACKUP_META_BYTES > 0)); then
		# Hors rsync : paquets, crontabs, services, capacités… et leur volume
		# n'apparaît nulle part ailleurs.
		ui_kv "metadata" "$(fmt_bytes "${BACKUP_META_BYTES}")"
	fi
	# Le statut est TOUJOURS dit. Un run propre qui n'affichait rien laissait
	# déduire le succès de l'absence de lignes d'échec, et deux résumés ne se
	# comparaient pas ; le manifeste le portait, l'écran et le journal non.
	ui_kv "status" "${status}"
	if [[ ${status} == "success_warnings" ]]; then
		# Nombre ET codes : « avertissements 24 » se lisait comme vingt-quatre
		# avertissements alors qu'il n'y avait qu'un code, le 24.
		local -a wcodes=()
		IFS=, read -r -a wcodes <<<"${warning_codes}"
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
			for fam_log in "${fams[@]}"; do
				ui_kv "rsync log (${fam_log})" "${SNAP_ROOT}/${fam_log}/${id}/logs/rsync.log.gz"
				_log_file INFO "rsync log (${fam_log}): ${SNAP_ROOT}/${fam_log}/${id}/logs/rsync.log.gz"
				local inum
				inum=$(_rsync_issues_count "${RSYNC_LOG}" "${BACKUP_RSYNC_FROM[${fam_log}]:-}" "${BACKUP_RSYNC_TO[${fam_log}]:-0}")
				if ((inum > 0)); then
					ui_kv "rsync issues (${fam_log})" "${SNAP_ROOT}/${fam_log}/${id}/logs/rsync-issues.txt (${inum} lines)"
					_log_file INFO "rsync issues (${fam_log}): ${SNAP_ROOT}/${fam_log}/${id}/logs/rsync-issues.txt"
				fi
			done
		fi
	fi
	if [[ ${checksums} == "yes" ]]; then
		ui_kv "checksums" "SHA-256 recorded"
	fi
	# Les journaux vivent dans l'arbre de leur partie : on les nomme un par un
	# plutôt que d'envoyer vers un dossier commun qui n'existe plus.
	local fam_log
	for fam_log in "${fams[@]}"; do
		ui_kv "log (${fam_log})" "${SNAP_ROOT}/${fam_log}/${id}/logs/backup.log"
	done
	# Compte rendu d'une ligne, APRÈS le bloc : c'est ce que journalctl montrera
	# d'un run lancé par minuteur (`--quiet`), et ce qui reste lisible six mois
	# plus tard. Placée au milieu du tableau, elle le coupait en deux.
	log_conclusion "backup (${BSNG_RUN_PARTS}) ${id} ${status}: $(plural "${files}" file) · $(fmt_bytes "${size}") · $(fmt_duration "${duration}")$(dest_conclusion_context)"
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

	# Journaux livrés dans chaque arbre avant le titre de fin (et donc avant que
	# le shell ne rende la main) : les chemins annoncés dans le récapitulatif
	# existent.
	_flush_logs ok

	BSNG_RUN_OK=1

	_run_end_title "${finished_local}"

	# --go-snapshot : ouvrir ce qu'on vient d'écrire. Après le titre de fin, pour
	# que le bilan ne se mêle pas à la session, et seulement sur un run réussi :
	# un snapshot inachevé se supprime, il ne s'explore pas.
	if ((${OPT_GO_SNAPSHOT:-0} != 0)); then
		local gfam="" gf
		# La famille à ouvrir est celle que ce run a écrite : la première des
		# deux, dans l'ordre système puis données.
		for gf in system data; do
			if [[ -n ${BACKUP_COUNT_FILE[${gf}]:-} ]]; then
				gfam=${gf}
				break
			fi
		done
		[[ -n ${gfam} ]] || gfam=${SNAP_FAMILY:-system}
		SNAP_FAMILY=${gfam}
		gdir=$(snap_dir "${id}")
		# Le verrou ne couvre que l'écriture du snapshot : une exploration peut
		# durer, et le minuteur suivant ne doit pas la trouver tenue.
		dest_unlock
		ui_blank
		if ! { : </dev/tty; } 2>/dev/null; then
			# Un minuteur n'a pas de terminal : ouvrir une session n'aurait
			# aucun sens. On donne la commande, elle marche depuis un shell.
			log_info_row "snapshot not opened" "no terminal (--go-snapshot ignored)"
			dest_shell_hint "${gdir}" | sed 's/^/        /'
		else
			log_info_row "snapshot opened" "${gdir}"
			ui_kv "leave with" "exit (the run already finished)"
			# Les arbres sont root sur le serveur : l'élévation est nécessaire,
			# et le mot de passe se demande une fois. Le dire AVANT la session
			# évite de prendre l'invite de sudo pour une panne.
			if dest_is_remote; then
				log_info_row "note" "root-only on the server: it will ask for your password"
			fi
			local gsrc=0
			dest_shell_in "${gdir}" || gsrc=$?
			log_debug "go-snapshot: session returned rc=${gsrc}"
			case ${gsrc} in
			0) ;;
			3 | 4)
				# Terminal présent mais inutilisable pour cette session (pty
				# dont le premier plan n'est pas récupérable, python3 absent) :
				# la commande exacte reste la voie de sortie.
				log_info_row "session not opened" "run this from a shell instead:"
				dest_shell_hint "${gdir}" | sed 's/^/        /'
				;;
			*) log_warn_row "session ended" "code ${gsrc}" ;;
			esac
		fi
	fi

	return "${EX_OK}"
}

# Livraison proprement dite (appelée sous le suivi d'activité : quelques Mo sur
# un réseau lent, comme un petit transfert).
# Liste des fichiers d'un arbre, vue du dépôt.
# En ssh, on ne peut PAS parcourir l'arbre sous l'identité ssh : le dossier du
# snapshot est en 700 root (2750 root:<groupe des journaux> quand LOG_GROUP est
# déclaré), donc un `cd` y répond « Permission non accordée » — la racine du
# contenu, elle, porte le mode de la source. La seule lecture root que le
# sudoers du serveur autorise est `sudo rsync` — on liste donc avec lui,
# exactement comme dest_size_bytes.
# Les noms d'un arbre sont demandés deux fois par run : une fois pour compter
# les fichiers (phase de conclusion), une fois pour comparer aux suppressions.
# Le second appel relit la liste mise en cache ici — un parcours de 300 000
# entrées coûte plusieurs secondes sur un dépôt distant.
_tree_list() { # $1=arbre
	local tree=$1 cachef="" key
	if [[ -n ${TREE_LIST_CACHE_DIR:-} && -d ${TREE_LIST_CACHE_DIR} ]]; then
		key=$(printf '%s' "${tree}" | cksum | cut -d' ' -f1)
		cachef="${TREE_LIST_CACHE_DIR}/${key}.list"
		if [[ -s ${cachef} ]]; then
			cat -- "${cachef}"
			return 0
		fi
	fi
	local out
	if dest_is_remote; then
		# Barre finale : les noms sortent relatifs à l'arbre (« alice/… »),
		# pas préfixés par son nom — le compteur rsync, lui, donne des chemins
		# relatifs, et les deux listes doivent se comparer.
		out=$(dest_rsh "$(dest_rsync_path) --list-only -r $(printf '%q' "${tree}/")" 2>/dev/null |
			awk 'NF >= 5 && ($1 ~ /^-/ || $1 ~ /^l/) {
				$1 = $2 = $3 = $4 = ""
				sub(/^ +/, "")
				print
			}' | LC_ALL=C sort) || true
	else
		out=$( (cd "${tree}" 2>/dev/null && find . \( -type f -o -type l \) -printf '%P\n') | LC_ALL=C sort) || true
	fi
	if [[ -n ${cachef} && -n ${out} ]]; then
		printf '%s\n' "${out}" >"${cachef}" 2>/dev/null || true
	fi
	[[ -n ${out} ]] && printf '%s\n' "${out}"
	return 0
}

# Fichiers présents dans l'instantané précédent et absents du nouveau.
# La déduplication passe par --link-dest vers un dossier NEUF : rsync n'a donc
# jamais rien à supprimer et n'écrit aucune ligne « *deleting ». La seule source
# exacte est la comparaison des deux arbres, faite sur le dépôt — aucun nom ne
# traverse le réseau.
# Liste ce qui a disparu entre deux arbres, calculée LÀ OÙ SONT LES FICHIERS.
# Les noms ne traversent plus le réseau : deux parcours côté dépôt, une
# comparaison, et seules les lignes de résultat remontent (quelques octets au
# lieu des 20 Mo de noms par arbre).
_changes_deletions() { # $1=arbre précédent $2=arbre courant $3=chemin rsync (distant)
	local prev=$1 cur=$2 rp
	# En local, `rsync` tout court : le chemin « sudo rsync » ne vaut que pour
	# le serveur, et l'employer ici réclame un mot de passe (ou une empreinte).
	if dest_is_remote; then
		rp=${3:-rsync}
	else
		rp=rsync
	fi
	local script
	script=$(cat <<EOF
set -e
d=\$(mktemp -d)
trap 'rm -rf "\$d"' EXIT
${rp} --list-only -r $(printf '%q' "${prev}/") 2>/dev/null |
	awk 'NF >= 5 && (\$1 ~ /^-/ || \$1 ~ /^l/) { \$1=\$2=\$3=\$4=""; sub(/^ +/, ""); print }' |
	LC_ALL=C sort >"\$d/prev"
${rp} --list-only -r $(printf '%q' "${cur}/") 2>/dev/null |
	awk 'NF >= 5 && (\$1 ~ /^-/ || \$1 ~ /^l/) { \$1=\$2=\$3=\$4=""; sub(/^ +/, ""); print }' |
	LC_ALL=C sort >"\$d/cur"
[ -s "\$d/cur" ] || exit 3
LC_ALL=C comm -23 "\$d/prev" "\$d/cur" | sed 's/^/- /'
EOF
)
	if dest_is_remote; then
		dest_rsh "${script}" 2>/dev/null
	else
		bash -c "${script}" 2>/dev/null
	fi
}

_tree_deletions() { # $1=arbre précédent $2=arbre courant
	local prev=$1 cur=$2 n_cur
	# Une liste courante vide (arbre absent, droit refusé) ferait passer tout
	# l'arbre précédent pour supprimé : on refuse de conclure.
	n_cur=$(_tree_list "${cur}" | wc -l) || return 1
	((n_cur > 0)) || return 1
	# Substitutions de processus, pas de fichiers temporaires : deux listes de
	# 300 000 lignes écrites puis relues, c'était l'essentiel de ce que la ligne
	# d'avancement comptait comme « transféré » pendant la livraison des journaux.
	# Les deux listes sont triées en LC_ALL=C (l'ordre de rsync, octet par
	# octet) ; `comm` DOIT comparer dans la même collation, sinon il déclare
	# « le fichier n'est pas dans l'ordre trié » et rend un résultat partiel.
	LC_ALL=C comm -23 <(_tree_list "${prev}") <(_tree_list "${cur}")
	return 0
}

# Tranche d'un flux : de l'octet `from` à l'octet `to` (bornes incluses).
_slice_bytes() { # $1=fichier $2=from $3=to
	local file=$1 from=$2 to=$3
	if ((to > from)); then
		tail -c +"$((from + 1))" -- "${file}" 2>/dev/null | head -c "$((to - from))" || true
	fi
}

# Tranche d'un flux horodaté : lignes dont l'instant tombe dans [from, to].
# Les journaux commencent tous par « 2026-11-23T18:12:01+01:00 » (25 caractères),
# comparable comme du texte tant que le décalage horaire ne change pas en
# cours de run.
_slice_window() { # $1=fichier $2=instant de début $3=instant de fin (vide : la fin)
	local file=$1 from=$2 to=$3
	[[ -f ${file} ]] || return 0
	[[ -n ${from} ]] || { cat -- "${file}"; return 0; }
	# Borne haute EXCLUSIVE : la fenêtre d'une famille s'arrête à l'instant où
	# la suivante commence, donc une ligne de cette seconde appartient à la
	# suivante — sinon la première ligne de l'autre partie se retrouvait dans
	# les deux journaux.
	if [[ -z ${to} ]]; then
		awk -v from="${from}" '
			{ ts = substr($0, 1, 25); if (ts >= from) print }' "${file}"
	else
		awk -v from="${from}" -v to="${to}" '
			{ ts = substr($0, 1, 25); if (ts >= from && ts < to) print }' "${file}"
	fi
}

_flush_logs_do() {
	local id=${BSNG_RUN_ID}
	local rc=0 fam dir
	local saved_family=${SNAP_FAMILY}
	# Aucune copie au niveau du dépôt : chaque arbre porte les journaux de SA
	# partie, et rien n'est stocké deux fois. Seule exception, le run qui a
	# échoué : ses arbres vont être supprimés, il faut bien garder une trace.
	if ((BSNG_FLUSH_KEEP_REPO != 0)); then
		_deliver_file "${BSNG_LOG_LOCAL}" "${LOG_DIR}/${id}.log" || rc=1
		if [[ -n ${RSYNC_LOG:-} ]]; then
			_deliver_file "${RSYNC_LOG}" "${LOG_DIR}/${id}.rsync.log" || rc=1
		fi
	fi
	# Copies dans chaque arbre écrit par le run, s'il existe encore (un run
	# échoué l'a supprimé). L'existence se demande AU DÉPÔT : en ssh, le chemin
	# local n'existe pas, et l'ancien test « -d » sautait la copie en silence.
	for fam in "${SNAP_FAMILIES[@]}"; do
		# Pose explicite : les journaux de CET arbre.
		SNAP_FAMILY=${fam}
		repo_dir_exists "$(snap_rel "${id}")/logs" || continue
		dir=$(snap_dir "${id}")
		local slice
		slice=$(mktemp)
		# Récit du run : la fenêtre de CETTE partie (transfert, relevé
		# d'exclusions, métadonnées), pas celui des deux.
		_slice_bytes "${BSNG_LOG_LOCAL}" "${BACKUP_WIN_FROM[${fam}]:-0}" "${BACKUP_WIN_TO[${fam}]:-0}" >"${slice}"
		# Le statut du run n'est connu qu'après la dernière partie : il est donc
		# hors des fenêtres de tranche, et on l'ajoute à chacune. Sans lui, le
		# journal livré se terminait sur les faits du transfert, et le lecteur
		# devait déduire le succès de l'absence de lignes d'échec.
		if [[ -n ${BACKUP_STATUS:-} ]]; then
			printf '%s [INFO] status=%s\n' "$(now_local)" "${BACKUP_STATUS}" >>"${slice}"
		fi
		_deliver_file "${slice}" "${dir}/logs/backup.log" || rc=1
		if [[ -n ${RSYNC_LOG:-} ]]; then
			# La tranche de CET arbre, pas le journal entier : il contient la
			# sortie des deux parties, et le recopier deux fois doublait le
			# volume stocké pour la même information.
			local from=${BACKUP_RSYNC_FROM[${fam}]:-} to=${BACKUP_RSYNC_TO[${fam}]:-0}
			# Journal COMPRESSÉ, et compressé ICI : 4,1 Mio deviennent 190 Kio
			# (mesuré sur un run réel de 600 000 fichiers), et le réseau ne porte
			# que le dixième. `-n` laisse le tampon reproductible — sans lui,
			# l'horodatage et le nom rendent deux archives identiques différentes.
			# Les trames de progression sont retirées avant compression : elles
			# faisaient 99,9 % du fichier (9,99 Mio gzippés pour 37 lignes
			# utiles), et le défilement en direct, lui, les a déjà reçues.
			local gz
			gz=$(mktemp) || die "${EX_FAIL}" "cannot create a temporary file"
			if [[ -n ${from} ]]; then
				_slice_bytes "${RSYNC_LOG}" "${from}" "${to}" | strip_progress_frames |
					gzip -nc >"${gz}"
			else
				strip_progress_frames <"${RSYNC_LOG}" | gzip -nc >"${gz}"
			fi
			_deliver_file "${gz}" "${dir}/logs/rsync.log.gz" || rc=1
			rm -f -- "${gz}"
			# Quels fichiers ont posé problème, sans dézipper le journal : la même
			# tranche, filtrée, livrée à côté du journal complet.
			local issues cnt
			issues=$(mktemp) || issues=""
			if [[ -n ${issues} ]]; then
				cnt=$(_rsync_issues_extract "${RSYNC_LOG}" "${from}" "${to}" "${issues}")
				if [[ ${cnt} != 0 ]]; then
					local hdr
					hdr=$(mktemp) || hdr=""
					if [[ -n ${hdr} ]]; then
						{
							printf '# backupsystemNG — rsync issues (%s)\n' "${fam}"
							printf '# %s lines, from the transfer log of this part\n' "${cnt}"
							printf '# attribute failures (owner, group, ACL, times), unreadable or\n'
							printf '# vanished files, I/O errors\n\n'
							cat -- "${issues}"
						} >"${hdr}"
						_deliver_file "${hdr}" "${dir}/logs/rsync-issues.txt" || rc=1
						rm -f -- "${hdr}"
					fi
				fi
				rm -f -- "${issues}"
			fi
		fi
		if [[ -n ${BSNG_PROGRESS_LOCAL:-} ]]; then
			local tfrom=${BACKUP_TIME_FROM[${fam}]:-} tto=${BACKUP_TIME_TO[${fam}]:-}
			if [[ -n ${tfrom} ]]; then
				_slice_window "${BSNG_PROGRESS_LOCAL}" "${tfrom}" "${tto}" >"${slice}"
				_deliver_file "${slice}" "${dir}/logs/progress.txt" || rc=1
			else
				_deliver_file "${BSNG_PROGRESS_LOCAL}" "${dir}/logs/progress.txt" || rc=1
			fi
		fi
		# Le relevé de CETTE famille, pas le fichier commun aux deux.
		local excl=${BSNG_EXCL_LOCAL:-}
		if [[ -n ${BSNG_EXCL_BASE:-} ]]; then
			excl=${BSNG_EXCL_BASE}.${fam}.exclusions.txt
		fi
		if [[ -n ${excl} && -f ${excl} ]]; then
			_deliver_file "${excl}" "${dir}/logs/exclusions.txt" || rc=1
		fi
		# Liste des entrées touchées : le compteur du run porte une ligne par
		# entrée (« date heure [pid] >f+++++++++ chemin »). Une fois le run fini,
		# l'horodatage et le pid ne veulent plus rien dire. On ne garde donc que
		# les FICHIERS (pas les répertoires) et ce qu'il leur est arrivé :
		# « + » créé, « ~ » modifié, « - » supprimé. Les échantillons de rsync
		# (%i, 11 caractères) portent tout : type en 2e position, attributs
		# ensuite — neuf « + » signifient « entrée entièrement nouvelle ».
		local cnt=${BACKUP_COUNT_FILE[${fam}]:-} wl="" wrote=0
		if [[ -n ${cnt} && -s ${cnt} ]] || [[ -n ${DEL_FILE[${fam}]:-} ]]; then
			wl=$(mktemp)
		fi
		if [[ -n ${wl} && -n ${cnt} && -s ${cnt} ]]; then
			wrote=1
			sed -n 's/^[^]]*\] //p' -- "${cnt}" |
				awk '
					{
						flag = $1; path = $0
						sub(/^[^ ]+ +/, "", path)
						if (path == "") next
						if (flag == "*deleting") {
							# un répertoire supprimé se reconnaît à sa barre finale
							if (path !~ /\/$/) print "- " path
							next
						}
						if (length(flag) != 11) next
						kind = substr(flag, 2, 1)
						if (kind != "f" && kind != "L") next
						if (substr(flag, 3) ~ /^\+\+\+\+\+\+\+\+\+$/) print "+ " path
						else print "~ " path
					}' | LC_ALL=C sort >"${wl}"
		fi
		# Ce qui a disparu depuis l'instantané précédent : la liste a été
		# calculée par la phase de conclusion, sur le disque du dépôt. Ici on
		# ne fait que la joindre au reste.
		local dl=${DEL_FILE[${fam}]:-}
		if [[ -n ${dl} && -s ${dl} ]]; then
			[[ -f ${wl} ]] || : >"${wl}"
			cat -- "${dl}" >>"${wl}"
			wrote=1
		fi
		if [[ -f ${wl} ]]; then
			LC_ALL=C sort -k2 -o "${wl}" "${wl}"
			wrote=1
		fi
		if ((wrote != 0)); then
			[[ -n ${DEL_FILE[${fam}]:-} ]] && rm -f -- "${DEL_FILE[${fam}]}" && unset 'DEL_FILE[${fam}]'
			if command -v gzip >/dev/null 2>&1; then
				gzip -c -- "${wl}" >"${wl}.gz" && rm -f -- "${wl}"
				_deliver_file "${wl}.gz" "${dir}/logs/changes.txt.gz" || rc=1
				rm -f -- "${wl}.gz"
			else
				_deliver_file "${wl}" "${dir}/logs/changes.txt" || rc=1
				rm -f -- "${wl}"
			fi
		fi
		rm -f -- "${slice}"
	done
	# Cet utilitaire a changé d'arbre pour copier : il le rend à l'appelant.
	SNAP_FAMILY=${saved_family}
	return "${rc}"
}

# Livre une seule fois les journaux du run. Appelé avant le titre de fin, sur
# échec, et dans le piège EXIT (Ctrl+C) : idempotent.
_flush_logs() {
	# $1 = « ok » quand le run est un succès : ses arbres gardent chacun sa part
	# des journaux, donc aucune copie au niveau du dépôt. Sans argument (échec,
	# interruption, filet EXIT), la copie complète est conservée.
	local mode=${1:-keep}
	((BSNG_LOGS_FLUSHED != 0)) && return 0
	BSNG_FLUSH_KEEP_REPO=1
	[[ ${mode} == ok ]] && BSNG_FLUSH_KEEP_REPO=0
	BSNG_LOGS_FLUSHED=1
	((${OPT_DRY_RUN:-0} == 0)) || return 0
	[[ -n ${BSNG_RUN_ID:-} && -n ${BSNG_LOG_LOCAL:-} ]] || return 0
	# Le suivi écrit dans le fichier de progression : le couper pendant qu'on le
	# recopie évite de copier un fichier en cours d'écriture.
	local saved_progress=${PROGRESS_FILE:-}
	local rc=0
	PROGRESS_FILE=""
	# « sending logs » annonçait un volume (200 Mo) qui n'était pas celui des
	# journaux livrés (15 Mo) : l'étape calcule aussi les changements, et ce
	# calcul écrivait deux listes complètes en temporaire. Le libellé dit les
	# deux, et l'octet n'est plus compté ici — seul le temps parle.
	UI_SPIN_BYTES=0
	ui_run_with_spinner "sending logs and changes" _flush_logs_do || rc=$?
	UI_SPIN_BYTES=1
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
		*) ;;
		esac
		printf '%s\n' "${login}"
	done <"${passwd}"
}

# Un essai d'envoi, avec la commande déjà résolue.
# Renseigne MAIL_RC et MAIL_REASON (« command not found » ou la première ligne
# d'erreur du MTA) : le repli doit pouvoir DIRE pourquoi le premier a échoué.
_mail_try() {
	local subject=$1 body=$2 email=$3
	shift 3
	MAIL_RC=0
	MAIL_REASON=""
	if ! have_cmd "$1"; then
		MAIL_RC=127
		MAIL_REASON="command not found: $1"
		return 1
	fi
	local out err
	err=$(mktemp) || err=""
	out=$("$@" -s "${subject}" "${email}" <"${body}" 2>${err:+"${err}"}) || MAIL_RC=$?
	if ((MAIL_RC != 0)); then
		# La sortie du MTA (« mail: Cannot start /usr/sbin/sendmail… ») partait
		# telle quelle à l'écran, sur trois lignes sans étiquette.
		MAIL_REASON=$(head -1 -- "${err:-/dev/null}" 2>/dev/null) || MAIL_REASON=""
		[[ -n ${MAIL_REASON} ]] || MAIL_REASON=${out%%$'\n'*}
		[[ -n ${out} ]] && _log_file WARN "courriel : $(printf '%s' "${out}" | head -1)"
		[[ -n ${err} ]] && rm -f -- "${err}"
		return 1
	fi
	[[ -n ${err} ]] && rm -f -- "${err}"
	return 0
}

# Envoi d'un fichier par courriel : ne meurt jamais, rend 0 ou 1.
#   $1 sujet, $2 fichier, $3 groupe nominal au partitif (« du courriel »),
#   $4 ce qui est annoncé une fois parti (« courriel envoyé »).
# Deux formes parce que le genre diffère entre le journal (« alerte d'échec
# envoyée ») et le courriel de routine.
#
# UN repli, et un seul : si la commande configurée manque ou échoue, on essaie
# `bsng-mail`, qui parle SMTP lui-même à partir de ~/.config/msmtp/config. Sur
# une machine sans MTA, `mail` (s-nail) n'a pas de sendmail et échoue toujours :
# sans ce repli, aucune alerte ne partait, et le WARN d'échec finissait dans un
# run minuté que personne ne relit. On ne rejoue pas la même commande : un mot
# de passe refusé le resterait, et deux envois pour un serait pire que zéro.
_send_mail() {
	local subject=$1 body=$2 label=$3 done_label=$4
	local -a mailcmd=()
	# Commande, arguments compris : « bsng-mail » ou « msmtp -a backups », etc.
	read -r -a mailcmd <<<"${CFG[MAIL_COMMAND]:-mail}"
	local email=${CFG[EMAIL]:-}
	[[ -n ${email} ]] || return 0
	[[ -f ${body} ]] || return 1
	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "sending ${label} to ${email}"
		return 0
	fi
	if _mail_try "${subject}" "${body}" "${email}" "${mailcmd[@]}"; then
		log_info "${done_label} to ${email}"
		return 0
	fi
	local first=${MAIL_REASON}
	log_warn_row "mail" "sending ${label} to ${email} failed${first:+: ${first}}"
	if [[ ${mailcmd[0]} == bsng-mail ]] || ! have_cmd bsng-mail; then
		return 1
	fi
	# La raison est déjà dans le WARN au-dessus ; cette ligne dit QUI a envoyé,
	# et depuis QUEL fichier de compte — c'est la question suivante quand un
	# envoi part d'une machine où plusieurs comptes existent.
	local cfg_path
	cfg_path=$(bsng-mail --config-path 2>/dev/null) || cfg_path=""
	log_info_row "fallback" "bsng-mail${cfg_path:+, account ${cfg_path}}"
	if _mail_try "${subject}" "${body}" "${email}" bsng-mail; then
		log_info "${done_label} to ${email}"
		return 0
	fi
	log_warn_row "mail" "bsng-mail also failed${MAIL_REASON:+: ${MAIL_REASON}}"
	return 1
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
	# Deuxième signal : on laisse le nettoyage en plan plutôt que de faire
	# patienter encore. Le snapshot incomplet reste sur le dépôt, où `status`
	# le montre — c'est préférable à un Ctrl-C qui ne répond plus.
	if ((BSNG_INTERRUPTED != 0)); then
		# `exit` depuis un trap ne rend pas toujours la main quand un enfant
		# (rsync, ssh) occupe le shell : on se tue, sans filet EXIT.
		trap - EXIT INT TERM
		printf '\n%s interrupted twice — the incomplete snapshot is left in place\n' \
			"backupsystemNG" >&2
		kill -KILL $$
	fi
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
		# Les deux étapes qui suivent ne sont pas instantanées sur un gros run :
		# copie des journaux par le transport, puis suppression de l'arbre. On
		# l'annonce — et on donne de quoi forcer l'arrêt, puisque bash ne reprend
		# pas la main au milieu d'un enfant en cours (rsync, ssh).
		ui_kv "cleanup" "logs, then removal — force with: kill -9 $$"
		# Les deux étapes sont lancées en tâche de fond puis attendues : `wait`
		# rend la main dès qu'un signal arrive, donc un second Ctrl-C est traité
		# immédiatement au lieu d'attendre la fin du transfert de journaux ou de
		# la suppression de l'arbre.
		local slow_pid=0
		_flush_logs &
		slow_pid=$!
		wait "${slow_pid}" 2>/dev/null || true
		if [[ -n ${BSNG_RUN_ID:-} ]]; then
			backup_cleanup_failed "${BSNG_RUN_ID}" &
			slow_pid=$!
			wait "${slow_pid}" 2>/dev/null || true
		fi
	# Un run qui double une sauvegarde en cours n'est pas un échec : l'autre run
	# fait le travail, et alerter à chaque chevauchement (minuteur + run manuel)
	# serait un faux positif à chaque fois.
	elif ((rc != 0 && rc != EX_LOCKED)) &&
		((${BSNG_MAIL_ARMED:-0} != 0)) && ((${BSNG_RUN_OK:-0} == 0)); then
		_backup_mail_failure "${rc}"
	fi
	# L'échec aussi, en une ligne : sous --quiet, le message d'erreur détaillé
	# peut avoir été coupé, et journalctl ne garderait que le code de sortie.
	if ((rc != 0 && ${BSNG_RUN_OK:-0} == 0)); then
		log_conclusion "backup (${BSNG_RUN_PARTS:-?}) ${BSNG_RUN_ID:-?} FAILED (code ${rc})$(dest_conclusion_context)"
	fi
	# Annonce de bureau : même conclusion, autre canal. Ici, avant la livraison
	# des journaux, pour que la ligne « notification envoyée » parte avec eux.
	notify_run_end "${rc}" backup "${BSNG_RUN_PARTS:-}"
	# Filet de sécurité : tout chemin de sortie non prévu (die au préflight,
	# sortie inattendue) livre les journaux s'ils ne l'ont pas été. SAUF quand le
	# verrou a refusé le run : « nothing was modified » serait faux, et le dépôt
	# est justement occupé par un autre run (mesuré : logs/<id>.log apparaissait).
	if ((rc != EX_LOCKED)); then
		_flush_logs
	fi
	dest_unlock
	return 0
}
