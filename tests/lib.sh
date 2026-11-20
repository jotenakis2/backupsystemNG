# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2034 # RC/OUTPUT/SNAPS sont lus par les cas de test
#
# lib.sh — aide commune aux cas de test (sourcée par chaque cas).

set -Eeuo pipefail

: "${BSNG_BIN:?BSNG_BIN doit être défini par run.sh}"
: "${BSNG_ROOT:?BSNG_ROOT doit être défini par run.sh}"

TS=$(mktemp -d "${TMPDIR:-/tmp}/bsng-test.XXXXXX")
trap 'rm -rf -- "${TS}"' EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

assert_eq() {
	local expected=$1 actual=$2 message=${3:-égalité}
	if [[ ${expected} != "${actual}" ]]; then
		fail "${message} : attendu '${expected}', obtenu '${actual}'"
	fi
}

assert_contains() {
	local needle=$1 haystack=$2 message=${3:-contenu}
	if [[ ${haystack} != *"${needle}"* ]]; then
		fail "${message} : '${needle}' absent de '${haystack}'"
	fi
}

assert_exists() {
	[[ -e ${1} ]] || fail "devrait exister : ${1}"
}

assert_missing() {
	[[ ! -e ${1} ]] || fail "devrait être absent : ${1}"
}

assert_is_dir() {
	[[ -d ${1} ]] || fail "devrait être un dossier : ${1}"
}

# Exécute une commande en capturant code et sortie.
# Résultat dans RC et OUTPUT.
run_capture() {
	set +e
	OUTPUT=$("$@" 2>&1)
	RC=$?
	set -e
}

# Le bac à sable vit sur un seul système de fichiers (tmpfs en CI, /home
# ailleurs) : la garde « destination sur / » refuserait chaque init. Équivalent
# par environnement de --allow-local, pour ne pas le répéter partout.
export BSNG_ALLOW_LOCAL=1

sandbox_init() {
	CFG_DIR=${TS}/etc
	DEST=${TS}/dest
	ROOT_SRC=${TS}/root
	HOME_SRC=${TS}/home
	CONF=${CFG_DIR}/backupsystemNG.conf

	mkdir -p -- "${ROOT_SRC}/etc" "${ROOT_SRC}/usr/bin" "${ROOT_SRC}/var/log"
	printf 'bienvenue\n' >"${ROOT_SRC}/etc/motd"
	printf 'binaire\n' >"${ROOT_SRC}/usr/bin/tool"
	printf 'journal\n' >"${ROOT_SRC}/var/log/syslog"

	mkdir -p -- "${HOME_SRC}/alice/docs" "${HOME_SRC}/alice/.cache"
	printf 'notes\n' >"${HOME_SRC}/alice/notes.txt"
	printf 'doc\n' >"${HOME_SRC}/alice/docs/a.txt"
	printf 'cache\n' >"${HOME_SRC}/alice/.cache/junk.bin"

	mkdir -p -- "${DEST}"

	# --allow-local : le bac à sable vit sur UN système de fichiers (tmpfs en CI,
	# /home ailleurs). Sans lui, la garde « destination sur / » refuse le dépôt
	# dès que source et destination partagent le même périphérique — ce qui est
	# le cas par construction ici.
	"${BSNG_BIN}" --no-color init --config-dir "${CFG_DIR}" --destination "${DEST}" \
		--allow-local >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set FULL_SOURCE "${ROOT_SRC}" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set SOURCES "${HOME_SRC}" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set MIN_FREE "1M" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set EMAIL "" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set EXCLUDE_FULL "${CFG_DIR}/exclude-full.txt" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set EXCLUDE_SPECIFIC "${CFG_DIR}/exclude-specific.txt" >/dev/null

	HOST_SAFE=$(uname -n)
	HOST_SAFE=${HOST_SAFE//[^A-Za-z0-9._-]/_}
	REPO=${DEST}/${HOST_SAFE}
	SNAPS=${REPO}/snapshots
}

# Lance backupsystemNG avec la configuration du bac à sable.
bsng() {
	"${BSNG_BIN}" --no-color --config "${CONF}" "$@"
}

latest_id() {
	local target
	target=$(readlink -f -- "${REPO}/latest") || fail "lien latest absent"
	basename -- "${target}"
}
