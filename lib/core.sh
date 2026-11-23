# shellcheck enable=all
# shellcheck shell=bash
#
# Socle : codes de sortie, journalisation, exécution de commandes, garde-fous
# (root, dépendances), piège ERR.

# --- codes de sortie documentés -------------------------------------------
readonly EX_OK=0
readonly EX_FAIL=1
readonly EX_USAGE=2
readonly EX_CONFIG=3
readonly EX_PREFLIGHT=4
readonly EX_BACKUP=5
readonly EX_RESTORE=6
readonly EX_CLOUD=7
readonly EX_LOCKED=8
readonly EX_CANCELLED=9
readonly EX_VERIFY=10

BSNG_LOG_FILE=""
BSNG_LOG_LEVEL=2 # 0 muet, 1 erreurs+warn, 2 info, 3 debug

# Accès aux journaux : LOG_GROUP rend les fichiers lisibles par un groupe, pour
# qu'un membre du groupe puisse lire un run sans être root.
# Sans clé, rien n'est touché : les journaux restent root:root 600.
# Le bit setgid sur le répertoire fait hériter le groupe aux fichiers créés
# ensuite (rsync, copies, progression) sans les rattraper un par un.
log_share() {
	local group=${CFG[LOG_GROUP]:-}
	[[ -n ${group} ]] || return 0
	local path
	for path in "$@"; do
		[[ -e ${path} ]] || continue
		chgrp -- "${group}" "${path}" 2>/dev/null || true
		if [[ -d ${path} ]]; then
			chmod 2750 -- "${path}" 2>/dev/null || true
		else
			chmod 640 -- "${path}" 2>/dev/null || true
		fi
	done
	return 0
}

# Journalisation : console (sauf --quiet) + fichier (si ouvert).
# $2 = « share » (défaut) applique LOG_GROUP au fichier et à son répertoire ;
# un journal volatil hors dépôt s'ouvre avec « noshare » (inutile, et cela
# rendrait le répertoire de run traversable par le groupe).
log_open() {
	local file=$1
	local share=${2:-share}
	local dir=${file%/*}
	# Même règle que _log_file : un journal qu'on ne peut pas créer (dépôt
	# démonté, droits) ne doit pas tuer le run — sinon la sauvegarde meurt sur
	# EX_FAIL au lieu du code documenté.
	if ! { mkdir -p -- "${dir}" 2>/dev/null && : >>"${file}" 2>/dev/null; }; then
		printf '[WARN] unwritable log: %s — further output goes to stdout only\n' \
			"${file}" >&2
		BSNG_LOG_FILE=""
		return 0
	fi
	BSNG_LOG_FILE=${file}
	if [[ ${share} == share ]]; then
		log_share "${dir}" "${file}"
	fi
}

log_close() {
	BSNG_LOG_FILE=""
}

# Répertoire des fichiers volatils d'un run (progression live, sortie brute).
# /tmp : effacé au redémarrage, donc rien ne traîne, et jamais le dépôt de
# sauvegarde — sur un NAS, chaque ligne écrite pendant le transfert est une
# opération réseau qui vole du débit. Les fichiers utiles sont recopiés dans le
# snapshot à la fin.
bsng_run_dir() {
	local -a candidates=(/tmp/backupsystem)
	# En test, un répertoire distinct : /tmp/backupsystem appartient au run réel
	# (root:logbkp 2710) et un test non privilégié n'y écrit pas. Il y écrivait
	# pourtant — TMPDIR valant /tmp — et 18_spinner échouait dès qu'un vrai run
	# avait laissé ce répertoire derrière lui.
	if [[ ${BSNG_TESTING:-0} == 1 ]]; then
		candidates=("${TMPDIR:-/tmp}/backupsystem-test" "/tmp/backupsystem-test-${UID}")
	fi
	# Dernier recours : /tmp inscriptible n'est pas garanti (montage en lecture
	# seule, tmpfs plein). On bascule dans le home du compte qui exécute le run
	# (/root/tmp pour root) plutôt que de réécrire les journaux sur le dépôt.
	local fallback_suffix=""
	if [[ ${BSNG_TESTING:-0} == 1 ]]; then
		fallback_suffix="-test"
	fi
	candidates+=("${HOME:-/root}/tmp/backupsystem${fallback_suffix}")
	local dir owner
	for dir in "${candidates[@]}"; do
		# Un répertoire prévisible en /tmp, écrit par root : si un autre compte l'a
		# créé, il peut y placer des liens symboliques dont le nom est l'identifiant
		# du run (prévisible à la seconde) et faire tronquer un fichier par root.
		# On refuse donc un répertoire qui n'est pas le nôtre, ou un lien.
		if [[ -L ${dir} ]]; then
			continue
		fi
		if [[ -d ${dir} ]]; then
			owner=$(stat -c %u -- "${dir}" 2>/dev/null) || owner=""
			if [[ ${owner} != "${EUID}" ]]; then
				continue
			fi
		fi
		if mkdir -p -- "${dir}" 2>/dev/null; then
			# les libellés contiennent des chemins : répertoire privé
			chmod 700 -- "${dir}" 2>/dev/null || true
			if [[ -w ${dir} && ! -L ${dir} ]]; then
				printf '%s\n' "${dir}"
				return 0
			fi
		fi
	done
	return 1
}

# Descendants d'un PID, à profondeur quelconque, via l'interface "children" de
# /proc : aucun balayage de /proc, aucune commande externe.
proc_descendants() {
	local -a queue=("$1") out=()
	local pid child
	while ((${#queue[@]} > 0)); do
		pid=${queue[0]}
		queue=("${queue[@]:1}")
		out+=("${pid}")
		local child
		while read -r child; do
			[[ -n ${child} ]] || continue
			queue+=("${child}")
		# « cat » d'abord : une redirection directe sur un /proc disparu écrit une
		# erreur que l'on ne peut pas rediriger (elle précède la commande)
		done < <(cat -- "/proc/${pid}/task/${pid}/children" 2>/dev/null | tr ' ' '\n')
	done
	printf '%s\n' "${out[@]}"
}

# Octets écrits cumulés par un processus et ses descendants. 0 si /proc est
# illisible (processus terminé).
#
# wchar, PAS write_bytes : ce dernier ne compte que les octets « envoyés à la
# couche de stockage ». En transport ssh, le client n'écrit rien sur un disque —
# il écrit dans un socket — donc write_bytes reste à 0 pendant qu'un flux de
# 40 Mo/s traverse le réseau. C'est exactement ce qui faisait afficher « links »
# (le repli prévu quand rien ne circule) sur une sauvegarde qui transférait.
# wchar compte tous les octets passés à write(2), tuyaux et sockets compris.
proc_write_bytes() {
	local pid bytes total=0
	for pid in $(proc_descendants "$1"); do
		bytes=$(awk '/^wchar:/{print $2}' "/proc/${pid}/io" 2>/dev/null) || bytes=0
		total=$((total + ${bytes:-0}))
	done
	printf '%s\n' "${total}"
}

_log_file() {
	local level=$1
	shift
	[[ -n ${BSNG_LOG_FILE} ]] || return 0
	local ts
	ts=$(now_local)
	# Un journal qui ne peut plus s'écrire (dépôt démonté, disque plein) ne doit
	# pas tuer la sauvegarde : sur un NAS Wi-Fi, perdre le montage pendant le
	# transfert suffisait à faire échouer un run d'une heure et demie. On prévient
	# une fois sur stderr, puis on continue sans fichier — journald garde la trace.
	if ! printf '%s [%s] %s\n' "${ts}" "${level}" "$*" >>"${BSNG_LOG_FILE}" 2>/dev/null; then
		if [[ -z ${_LOG_WRITE_FAILED:-} ]]; then
			_LOG_WRITE_FAILED=1
			printf '[WARN] unwritable log (%s): further output goes to stdout only\n' \
				"${BSNG_LOG_FILE}" >&2
		fi
		BSNG_LOG_FILE=""
	fi
}

log_debug() {
	_log_file DEBUG "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_debug "$@"
	fi
}

log_info() {
	_log_file INFO "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_info "$@"
	fi
}

# Titre : pas d'étiquette, il ouvre un bloc de contexte (démarrage d'un run,
# début d'un récapitulatif). Il reste journalisé, avec le niveau TITLE.
log_title() {
	_log_file TITLE "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_title "$*"
	fi
}

log_ok() {
	_log_file OK "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_ok "$@"
	fi
}

log_warn() {
	_log_file WARN "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_warn "$@"
	fi
}

# Avertissement en deux colonnes : libellé en colonne 1, valeur en colonne 2,
# même grille que les lignes d'information. Un chemin ou un compte en fin de
# phrase n'a pas à commencer à une colonne différente selon la longueur du
# libellé. Journalisé comme log_warn.
log_warn_row() {
	local label=$1 value=$2
	_log_file WARN "$(printf '%s %s' "${label}" "${value}")"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_YELLOW}" "[WARN]" "${label}" "${value}"
	fi
}

log_error() {
	_log_file ERROR "$@"
	ui_err "$@"
}

# Abandon propre : message + code de sortie documenté.
die() {
	local code=$1
	shift
	trap - ERR
	# retenu pour l'alerte d'échec : au moment du piège EXIT, le message n'est
	# plus dans la portée de la fonction qui a appelé die
	BSNG_LAST_ERROR="$*"
	BSNG_LAST_ERROR_CODE=${code}
	log_error "$@"
	exit "${code}"
}

_on_err() {
	local rc=$1 cmd=$2 line=$3
	trap - ERR
	# Retenu pour l'alerte d'échec (piège EXIT) : sans cela, un échec inattendu
	# partait avec « message : inconnu » alors que le seul texte utile était ici.
	BSNG_LAST_ERROR="unexpected failure (code ${rc}, line ${line}): ${cmd}"
	BSNG_LAST_ERROR_CODE=${rc}
	ui_err "unexpected failure (code ${rc}, line ${line}): ${cmd}"
	if [[ -n ${BSNG_LOG_FILE} ]]; then
		local ts
		ts=$(now_local)
		printf '%s [ERROR] unexpected failure (code %s, line %s): %s\n' "${ts}" "${rc}" "${line}" "${cmd}" \
			>>"${BSNG_LOG_FILE}" 2>/dev/null || true
	fi
	exit "${EX_FAIL}"
}

# Piège d'erreurs commun. Volontairement limité à ERR : les traps EXIT/INT/TERM
# sont posés par les commandes qui ont des ressources à libérer (verrou, logs).
core_trap_err() {
	trap '_on_err $? "${BASH_COMMAND}" "${LINENO}"' ERR
}

core_untrap_err() {
	trap - ERR
}

# Exécute une commande, journalise la ligne exacte, respecte --dry-run.
# Sortie standard/erreur redirigée vers le log si fourni, sinon héritée.
# Retourne le code de la commande.
run_cmd() {
	local logfile=$1
	shift
	# Un journal posé sur un dépôt qui vient de disparaître (NAS démonté au
	# milieu d'un transfert) fait échouer la redirection, et le code retour
	# devient celui de bash : on sonde l'écriture une fois, sinon sortie héritée.
	# « 2>/dev/null » AVANT la redirection qui peut échouer : placé après, bash
	# imprime son propre message sur la console (« Aucun fichier ou dossier de
	# ce nom »), constaté en --dry-run où les dossiers du dépôt n'existent pas
	# encore de ce côté-ci du transport. Et l'avertissement ne s'affiche qu'UNE
	# fois par chemin : run_cmd est appelé une fois par partie, pas par run.
	if [[ -n ${logfile} ]] && ! { : 2>/dev/null >>"${logfile}"; }; then
		if [[ ${_RUNCMD_LOGFILE_WARNED:-} != "${logfile}" ]]; then
			_RUNCMD_LOGFILE_WARNED=${logfile}
			log_warn_row "unwritable log" "${logfile} (output sent to stdout)"
		fi
		logfile=""
	fi
	local desc=$1
	shift
	local quoted
	printf -v quoted '%q ' "$@"
	log_debug "${desc} : ${quoted}"

	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "${desc} : ${quoted}"
		if [[ -n ${logfile} ]]; then
			printf '[DEBUG] %s\n' "${quoted}" >>"${logfile}" 2>/dev/null || true
		fi
		return 0
	fi

	local rc=0
	# Sonde : si le journal n'est plus inscriptible (dépôt NFS tombé, disque
	# plein), on continue SANS journal. Sinon la redirection lèverait ERR et le
	# run mourrait en code 1 au lieu du code documenté.
	if [[ -n ${logfile} ]] &&
		! { printf '\n# %s\n# %s\n' "${desc}" "${quoted}" >>"${logfile}"; } 2>/dev/null; then
		log_warn_row "unwritable log" "${logfile} — output not recorded"
		logfile=""
	fi
	if [[ -n ${logfile} && -t 1 ]] && ((${OPT_PROGRESS:-0} != 0)); then
		"$@" 2>&1 | tee -a "${logfile}"
		rc=${PIPESTATUS[0]}
	elif [[ -n ${logfile} ]]; then
		"$@" >>"${logfile}" 2>&1
		rc=$?
	else
		"$@"
		rc=$?
	fi
	if ((rc != 0)); then
		# Codes attendus : liste séparée par des virgules (ex. « 23,24 » pour
		# rsync, dont 23/24 signalent un transfert partiel, pas un échec).
		if [[ ,${RUN_CMD_EXPECTED_RC:-}, == *,"${rc}",* ]]; then
			# Certains appelants (rsync) tirent de ce code un message précis avec
			# le détail qui compte ; l'annoncer ici doublerait la même information.
			if [[ ${RUN_CMD_QUIET_EXPECTED:-0} != 1 ]]; then
				log_warn "${desc}: expected exit code ${rc} (non-fatal)"
			fi
		else
			log_error "${desc} failed (exit code ${rc})"
		fi
	fi
	return "${rc}"
}

# Fichiers réguliers écrits par rsync, d'après son journal de progression
# (--log-file-format=%i : « >f+++++++++ »). Les lignes d'en-tête et de
# statistiques sont des lignes complètes, pas des transferts : les compter
# faisait afficher « 19 entrées » sur un transfert qui n'avait rien écrit.
rsync_written_files() {
	local file=$1 n
	n=$(grep -c '] >f' -- "${file}" 2>/dev/null) || true
	[[ ${n} =~ ^[0-9]+$ ]] || n=0
	printf '%s\n' "${n}"
}

# --- garde-fous ------------------------------------------------------------

require_root() {
	if ((EUID == 0)); then
		return 0
	fi
	# Échappatoire strictement réservé aux tests automatisés.
	if [[ ${BSNG_TESTING:-0} == 1 ]]; then
		return 0
	fi
	die "${EX_CONFIG}" "this command must run as root (or through pkexec)."
}

# Racine de la partie système. « / » par construction : c'est le système en
# cours qu'on sauvegarde, et les relevés (fstab, lsblk, findmnt, btrfs) doivent
# décrire CELUI-LÀ. Un système à l'arrêt se sauvegarde en entrant dedans par
# chroot. Seule exception, le harnais de tests (BSNG_TESTING=1), qui sauvegarde
# une racine factice : la valeur ne peut pas venir de la configuration.
system_source() {
	local src=/
	if [[ ${BSNG_TESTING:-0} == 1 && -n ${BSNG_SYSTEM_SOURCE:-} ]]; then
		src=${BSNG_SYSTEM_SOURCE}
	fi
	if [[ ${src} != "/" ]]; then
		src=${src%/}
	fi
	printf '%s\n' "${src}"
}

need_cmd() {
	local cmd=$1
	local hint=${2:-}
	if command -v "${cmd}" >/dev/null 2>&1; then
		return 0
	fi
	if [[ -n ${hint} ]]; then
		die "${EX_CONFIG}" "missing command: ${cmd} (${hint})"
	fi
	die "${EX_CONFIG}" "missing command: ${cmd}"
}

have_cmd() {
	command -v "${1}" >/dev/null 2>&1
}

# Vérifie une liste de commandes d'un coup ; renvoie la liste des absentes.
missing_cmds() {
	local -a missing=()
	local cmd
	for cmd in "$@"; do
		have_cmd "${cmd}" || missing+=("${cmd}")
	done
	if ((${#missing[@]} > 0)); then
		printf '%s\n' "${missing[@]}"
		return 1
	fi
	return 0
}
