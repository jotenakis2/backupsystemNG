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

# Journalisation : console (sauf --quiet) + fichier (si ouvert).
log_open() {
	local file=$1
	BSNG_LOG_FILE=${file}
	mkdir -p -- "$(dirname -- "${file}")"
	: >>"${file}"
}

log_close() {
	BSNG_LOG_FILE=""
}

_log_file() {
	local level=$1
	shift
	[[ -n ${BSNG_LOG_FILE} ]] || return 0
	local ts
	ts=$(now_utc)
	printf '%s [%s] %s\n' "${ts}" "${level}" "$*" >>"${BSNG_LOG_FILE}"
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

log_error() {
	_log_file ERROR "$@"
	ui_err "$@"
}

# Abandon propre : message + code de sortie documenté.
die() {
	local code=$1
	shift
	trap - ERR
	log_error "$@"
	exit "${code}"
}

_on_err() {
	local rc=$1 cmd=$2 line=$3
	trap - ERR
	ui_err "échec inattendu (code ${rc}, ligne ${line}) : ${cmd}"
	if [[ -n ${BSNG_LOG_FILE} ]]; then
		local ts
		ts=$(now_utc)
		printf '%s [ERROR] échec inattendu (code %s, ligne %s) : %s\n' "${ts}" "${rc}" "${line}" "${cmd}" >>"${BSNG_LOG_FILE}"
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
	local desc=$1
	shift
	local quoted
	printf -v quoted '%q ' "$@"
	log_debug "${desc} : ${quoted}"

	if ((${OPT_DRY_RUN:-0} != 0)); then
		ui_dry "${desc} : ${quoted}"
		if [[ -n ${logfile} ]]; then
			printf '[DRY] %s\n' "${quoted}" >>"${logfile}"
		fi
		return 0
	fi

	local rc=0
	if [[ -n ${logfile} ]]; then
		printf '\n# %s\n# %s\n' "${desc}" "${quoted}" >>"${logfile}"
	fi
	set +e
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
	set -e
	if ((rc != 0)); then
		if [[ ${RUN_CMD_EXPECTED_RC:-} == "${rc}" ]]; then
			log_warn "${desc} : code ${rc} attendu (non bloquant)"
		else
			log_error "${desc} a échoué (code ${rc})"
		fi
	fi
	return "${rc}"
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
	die "${EX_CONFIG}" "cette commande doit être lancée en root (ou via pkexec)."
}

need_cmd() {
	local cmd=$1
	local hint=${2:-}
	if command -v "${cmd}" >/dev/null 2>&1; then
		return 0
	fi
	if [[ -n ${hint} ]]; then
		die "${EX_CONFIG}" "commande manquante : ${cmd} (${hint})"
	fi
	die "${EX_CONFIG}" "commande manquante : ${cmd}"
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
