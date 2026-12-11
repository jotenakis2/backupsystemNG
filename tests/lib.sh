# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2034 # RC/OUTPUT/SNAPS sont lus par les cas de test
#
# lib.sh — aide commune aux cas de test (sourcée par chaque cas).

set -Eeuo pipefail
# Même choix que bin/backupsystem : un échec dans `x=$(f)` remonte. Sans cela,
# une commande morte rendrait une valeur vide que l'assertion prendrait pour
# une réponse — et, côté lint, SC2311 signale chaque site.
shopt -s inherit_errexit

: "${BSNG_BIN:?BSNG_BIN must be set by run.sh}"
: "${BSNG_ROOT:?BSNG_ROOT must be set by run.sh}"

# --- isolation des effets extérieurs ---------------------------------------
# Ici, et pas seulement dans tests/run.sh : un cas lancé À LA MAIN doit être
# aussi inoffensif qu'un cas lancé par la suite. Mesuré le 2026-12-04 — des cas
# exécutés directement faisaient apparaître des notifications de bureau dans la
# session réelle, parmi celles du vrai service.
#   1. le bus de session pointe une adresse morte : notify-send et busctl
#      échouent, le code prend la branche « rien à annoncer » ;
#   2. bsng-mail et msmtp sont doublés par des gardes en tête de PATH (les cas
#      qui les éprouvent posent leurs propres doublures dans $TS/bin, qui passe
#      avant) ;
#   3. le /etc de référence des comptes est un répertoire du bac à sable ;
#   4. sudo est neutralisé : sans cela, un cas qui atteint un vrai `sudo` sur une
#      machine où pam_fprintd est en tête de la pile (Omarchy) prend le lecteur
#      d'empreintes pour trente secondes — les authentifications de la session
#      échouent alors en « device already claimed » — et chacun de ses échecs
#      compte pour pam_faillock, jusqu'au verrouillage du compte.
if [[ ${BSNG_EFFECTS_ISOLATED:-0} != 1 ]]; then
	BSNG_EFFECTS_ISOLATED=1
	export BSNG_EFFECTS_ISOLATED
	_iso_dir=$(mktemp -d "${TMPDIR:-/tmp}/bsng-isolation.XXXXXX")
	mkdir -p -- "${_iso_dir}/bin" "${_iso_dir}/etc"
	export DBUS_SESSION_BUS_ADDRESS="unix:path=${_iso_dir}/no-session-bus"
	export BSNG_ETC_DIR="${_iso_dir}/etc"
	for _c in bsng-mail msmtp; do
		{
			printf '%s\n' '#!/bin/sh'
			printf '%s\n' '# Doublure du harnais : aucun envoi réel pendant les tests.'
			printf '%s\n' "printf 'test isolation: ${_c} refused\\n' >&2"
			printf '%s\n' 'exit 1'
		} >"${_iso_dir}/bin/${_c}"
		chmod +x -- "${_iso_dir}/bin/${_c}"
	done
	# L'annonce de bureau qui porte un clic confie l'attente à `systemd-run
	# --user` : sans cette garde, un cas créerait une vraie unité transitoire
	# dans la session de la personne qui travaille (mesuré : deux unités et
	# deux scripts laissés dans /run/user/<uid>). Un cas qui éprouve le clic
	# pose sa propre doublure dans $TS, plus proche dans le PATH.
	{
		printf '%s\n' '#!/bin/sh'
		printf '%s\n' '# Doublure du harnais : aucune unité transitoire pendant les tests.'
		printf '%s\n' "printf 'test isolation: systemd-run refused\\n' >&2"
		printf '%s\n' 'exit 1'
	} >"${_iso_dir}/bin/systemd-run"
	chmod +x -- "${_iso_dir}/bin/systemd-run"
	# Un vrai sudo dans un test n'a rien à authentifier : la doublure retire ses
	# options et exécute le reste avec l'identité du test.
	cat >"${_iso_dir}/bin/sudo" <<'SH'
#!/bin/sh
# Doublure du harnais : sudo sans privilège, options retirées.
while [ $# -gt 0 ]; do
	case $1 in
	--) shift && break ;;
	-*) shift ;;
	*) break ;;
	esac
done
exec "$@"
SH
	chmod +x -- "${_iso_dir}/bin/sudo"
	unset _c
	export PATH="${_iso_dir}/bin:${PATH}"
fi

TS=$(mktemp -d "${TMPDIR:-/tmp}/bsng-test.XXXXXX")

# Les petits outils des cas (tests/bin) sont des programmes à part : shellcheck
# ne voit plus un corps de fonction appelé dans une condition, et le cas ne
# porte plus de fonction locale à côté de ses assertions. TS et BSNG_ROOT sont
# exportés pour eux (un programme lancé par PATH ne voit que l'environnement).
PATH="$(dirname -- "${BASH_SOURCE[0]}")/bin:${PATH}"
export PATH TS BSNG_ROOT BSNG_BIN

# Le bac à sable doit mourir ENTIER. Un faux rsync, un dd bloqué sur un FIFO ou
# un run laissé en tâche de fond survivent à la fin du cas : ils gardent leur
# chemin ${TS} en ligne de commande et tournent des jours durant — quatre d'entre
# eux ont été retrouvés vivants 41 heures après un test interrompu, dont un en
# train de consommer du CPU.
_test_cleanup() {
	# Sous-shell : ne rien faire. Le piège EXIT est hérité par les ( … ) et les
	# $( … ) du cas ; sans cette garde, la fin du PREMIER sous-shell tuait les
	# processus du cas encore en cours — le verify du cas 09 mourait en 143
	# (SIGTERM) au lieu de rendre son code.
	[[ ${BASHPID:-$$} == "$$" ]] || return 0
	pkill -TERM -f -- "${TS}" 2>/dev/null || true
	sleep 0.2
	pkill -KILL -f -- "${TS}" 2>/dev/null || true
	rm -rf -- "${TS}"
}
trap _test_cleanup EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

# Le pendant de fail pour une vérification qui n'a pas de valeur attendue à
# comparer (présence d'une ligne, absence d'un avertissement…). Plusieurs cas
# le définissaient à la main ; il vit ici une fois.
ok() {
	printf 'ok: %s\n' "$*"
}

assert_eq() {
	local expected=$1 actual=$2 message=${3:-equality}
	if [[ ${expected} != "${actual}" ]]; then
		fail "${message}: expected '${expected}', got '${actual}'"
	fi
}

assert_contains() {
	local needle=$1 haystack=$2 message=${3:-content}
	if [[ ${haystack} != *"${needle}"* ]]; then
		fail "${message}: '${needle}' absent from '${haystack}'"
	fi
}

assert_exists() {
	[[ -e ${1} ]] || fail "should exist: ${1}"
}

assert_missing() {
	[[ ! -e ${1} ]] || fail "should be missing: ${1}"
}

assert_is_dir() {
	[[ -d ${1} ]] || fail "should be a directory: ${1}"
}

# Exécute une commande en capturant code et sortie.
# Résultat dans RC et OUTPUT.
run_capture() {
	set +e
	OUTPUT=$("$@" 2>&1)
	RC=$?
	set -e
}

# run_tty_capture ENTRÉE commande… — la commande tourne sous un pty, avec
# ENTRÉE sur son entrée standard. Nécessaire aux confirmations qui lisent le
# terminal (mot à recopier) : `run_capture` ne fournit pas de tty, et la
# commande refuserait alors de s'exécuter — ce qui est le comportement voulu,
# mais ne teste pas la confirmation elle-même.
run_tty_capture() {
	local input=$1
	shift
	local quoted
	printf -v quoted '%q ' "$@"
	set +e
	OUTPUT=$(printf '%s\n' "${input}" |
		env -u NO_COLOR TERM=xterm-256color script -qec "${quoted}" /dev/null 2>&1)
	RC=$?
	set -e
}

sandbox_init() {
	CFG_DIR=${TS}/etc
	DEST=${TS}/dest
	ROOT_SRC=${TS}/root
	HOME_SRC=${TS}/home
	CONF=${CFG_DIR}/backupsystemNG.conf
	export CONF

	mkdir -p -- "${ROOT_SRC}/etc" "${ROOT_SRC}/usr/bin" "${ROOT_SRC}/var/log"
	printf 'bienvenue\n' >"${ROOT_SRC}/etc/motd"
	printf 'binaire\n' >"${ROOT_SRC}/usr/bin/tool"
	printf 'journal\n' >"${ROOT_SRC}/var/log/syslog"

	mkdir -p -- "${HOME_SRC}/alice/docs" "${HOME_SRC}/alice/.cache"
	printf 'notes\n' >"${HOME_SRC}/alice/notes.txt"
	printf 'doc\n' >"${HOME_SRC}/alice/docs/a.txt"
	printf 'cache\n' >"${HOME_SRC}/alice/.cache/junk.bin"

	mkdir -p -- "${DEST}"

	# Le gabarit livré nomme un groupe de journaux (LOG_GROUP="logbkp") : le bac
	# à sable pose la configuration lui-même, avec la clé VIDE. Sans cela, `init`
	# tenterait de créer logbkp avec les droits de l'utilisateur qui teste, et le
	# cas dépendrait d'un groupe présent ou non sur la machine (absent en CI).
	# Les cas qui veulent un groupe le posent explicitement (20, 30, 48, 67, 68).
	# DESTINATION est posée ici aussi : la validation passe avant que
	# `--destination` ne soit écrit, donc un fichier copié du gabarit doit déjà
	# désigner le bac à sable (sinon `/mnt/backup` serait comparé au chemin).
	mkdir -p -- "${CFG_DIR}"
	cp -- "${BSNG_ROOT}/share/templates/backupsystemNG.conf" "${CONF}"
	conf_put LOG_GROUP ""
	conf_put DESTINATION "${DEST}"

	# --transport local : le bac à sable vit sur UN système de fichiers (tmpfs en
	# CI, /home ailleurs), qui n'est pas un point de montage. C'est exactement ce
	# que ce mode déclare — et il n'y a plus de variable d'environnement pour
	# contourner une garde.
	"${BSNG_BIN}" --no-color init --config-dir "${CFG_DIR}" --destination "${DEST}" \
		--transport local >/dev/null
	# La racine système est « / » par construction : le harnais sauvegarde une
	# racine factice, et c'est la seule exception prévue (BSNG_TESTING=1).
	export BSNG_SYSTEM_SOURCE="${ROOT_SRC}"
	# La racine des données est le home du bac à sable ; "." en désigne la
	# racine elle-même (DATA_PATHS ne porte plus que des entrées relatives).
	"${BSNG_BIN}" --no-color --config "${CONF}" config set DATA_ROOT "${HOME_SRC}" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set DATA_PATHS "." >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set MIN_FREE "1M" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set EMAIL "" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set EXCLUDE_SYSTEM "${CFG_DIR}/exclude-system.txt" >/dev/null
	"${BSNG_BIN}" --no-color --config "${CONF}" config set EXCLUDE_DATA "${CFG_DIR}/exclude-data.txt" >/dev/null
	# L'identité du dépôt enregistre la racine de données : elle est écrite par
	# init, donc il faut la relire APRÈS que le bac à sable a posé DATA_ROOT.
	# Sans ce second init, chaque cas verrait l'avertissement « racine changée »,
	# qui est un vrai avertissement mais pas celui qu'on veut tester ici.
	"${BSNG_BIN}" --no-color init --config-dir "${CFG_DIR}" --destination "${DEST}" \
		--transport local >/dev/null

	HOST_SAFE=$(uname -n)
	HOST_SAFE=${HOST_SAFE//[^A-Za-z0-9._-]/_}
	REPO=${DEST}/${HOST_SAFE}
	# Deux arbres sous snapshots/ : system (system + meta) et data (data +
	# meta). SNAPS en est la racine ; les cas visent l'arbre qu'ils testent.
	SNAPS=${REPO}/snapshots
	SYSSNAPS=${SNAPS}/system
	DATASNAPS=${SNAPS}/data
}

# Écrit une clé directement dans le fichier de configuration, sans passer par
# `config set` — qui valide la valeur avant de l'écrire, et refuse donc ce que
# ces cas veulent tester : un fichier déjà cassé, ou un couple
# DATA_ROOT/DATA_PATHS qu'on change d'un seul geste.
conf_put() {
	local key=$1 value=$2
	KEY="${key}" VAL="${value}" awk '
		BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"]; done = 0 }
		$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; done = 1; next }
		{ print }
		END { if (!done) printf "%s=\"%s\"\n", k, v }
	' "${CONF}" >"${CONF}.tmp" && mv -f -- "${CONF}.tmp" "${CONF}"
}

# Lance backupsystemNG avec la configuration du bac à sable.
# `bsng` n'est plus une fonction mais un programme de tests/bin : appelé depuis
# une condition ou une substitution (`$(bsng …) || true`), une fonction fait
# taire set -e dans son corps et shellcheck le signale à chaque site.

# Identifiant du dernier snapshot de l'arbre demandé (system par défaut).
latest_id() {
	local fam=${1:-system} target
	target=$(readlink -f -- "${SNAPS}/${fam}/latest") || fail "latest link missing (${fam} tree)"
	basename -- "${target}"
}
