# shellcheck enable=all
# shellcheck shell=bash
#
# update : la seule commande qui remplace le binaire installé.
#
# Deux objets distincts, et c'est ce qui rend l'ensemble supportable :
#
#   - une VÉRIFICATION (`update --check`) écrit un petit état (version distante,
#     date) ; c'est le minuteur systemd qui l'appelle. Aucun autre chemin ne
#     fait de réseau : un run de sauvegarde n'a pas à dépendre de GitHub.
#   - l'INSTALLATION (`update`) lit cet état ou redemande, affiche ce qui va
#     changer, demande confirmation, télécharge la release officielle, contrôle
#     l'archive, l'installe, puis vérifie que le binaire installé répond bien la
#     nouvelle version.
#
# Ce que `update` ne fait JAMAIS, même avec --yes :
#   - écrire dans /etc : ni la configuration, ni les clés, ni les gabarits. Les
#     nouveaux gabarits arrivent dans share/templates/ ; `config check` signale
#     les clés que la version installée connaît et que la configuration ignore.
#   - installer une version plus ancienne ou identique (un snapshot d'un schéma
#     plus récent ne se relit pas avec un binaire plus vieux).
#   - installer pendant qu'un run tourne (le binaire est en train de servir).
#   - installer sans confirmation explicite (`--yes` est une décision, pas un
#     défaut).

UPDATE_REPO="jotenakis2/backupsystemNG"
UPDATE_NOTICE_SHOWN=0

# Fichier d'état de la vérification. /var/lib est le bon endroit : root écrit,
# tout le monde peut lire — une alerte doit s'afficher même quand bsng est lancé
# par un simple utilisateur.
update_state_file() {
	# /var/lib pour un run root (tous les comptes le lisent) ; en --user le
	# fichier appartient au compte et vit chez lui, sinon la vérification
	# échouerait en silence sur un répertoire que le compte ne peut pas écrire.
	local dir=${BSNG_STATE_DIR:-}
	if [[ -z ${dir} ]]; then
		if user_mode_on; then
			dir="${XDG_STATE_HOME:-${HOME}/.local/state}/backupsystemNG"
		else
			dir=/var/lib/backupsystemNG
		fi
	fi
	printf '%s/update-check.env\n' "${dir}"
}

_update_state_read() {
	local file=$1 line
	UPDATE_LATEST=""
	[[ -r ${file} ]] || return 1
	# Lecture SANS `source` : un fichier d'état n'est pas du code. Deux clés
	# connues, un jeu de caractères fermé, tout le reste ignoré.
	while IFS= read -r line; do
		[[ ${line} =~ ^(LATEST|CHECKED_AT|CURRENT)=([0-9A-Za-z._:+-]+)$ ]] || continue
		case ${BASH_REMATCH[1]} in
		LATEST) UPDATE_LATEST=${BASH_REMATCH[2]} ;;
		*) ;;
		esac
	done <"${file}"
	[[ -n ${UPDATE_LATEST} ]]
}

_update_state_write() {
	local latest=$1 file dir
	file=$(update_state_file)
	dir=${file%/*}
	mkdir -p -- "${dir}" 2>/dev/null || return 1
	chmod 755 -- "${dir}" 2>/dev/null || true
	if printf 'CHECKED_AT=%s\nLATEST=%s\nCURRENT=%s\n' \
		"$(now_local)" "${latest}" "${BSNG_VERSION}" >"${file}.tmp" 2>/dev/null; then
		mv -f -- "${file}.tmp" "${file}" 2>/dev/null || return 1
		chmod 644 -- "${file}" 2>/dev/null || true
		return 0
	fi
	return 1
}

# $1 > $2 ? Comparaison de versions, pas de sémantique exotique : `sort -V`
# suffit (2.10 > 2.9, ce qu'un test de chaîne se trompe à faire).
_update_version_gt() {
	local a=$1 b=$2
	[[ ${a} != "${b}" ]] || return 1
	[[ $(printf '%s\n%s\n' "${a}" "${b}" | sort -V | tail -1) == "${a}" ]]
}

_update_latest_remote() {
	have_cmd curl || return 1
	local json tag
	json=$(curl -fsS --max-time 10 -H 'Accept: application/vnd.github+json' \
		"https://api.github.com/repos/${UPDATE_REPO}/releases/latest" 2>/dev/null) || return 1
	tag=$(printf '%s\n' "${json}" |
		sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
	[[ -n ${tag} ]] || return 1
	printf '%s\n' "${tag#v}"
}

# Le bandeau est posé AVANT la lecture de la configuration (chaque commande la
# lit à son entrée) : « UPDATE_CHECK=off » doit donc être cherché dans le fichier
# quand l'inventaire n'est pas encore en mémoire, sinon le réglage n'aurait
# aucun effet sur la ligne qu'il est censé couper.
_update_disabled_in_file() {
	[[ ${CFG[UPDATE_CHECK]:-} == off ]] && return 0
	local file=${OPT_CONFIG:-}
	[[ -n ${file} ]] || file=${BSNG_CONFIG_DIR:-/etc/backupsystemNG}/backupsystemNG.conf
	[[ -r ${file} ]] || return 1
	grep -qE '^[[:space:]]*UPDATE_CHECK=["'\'']?off' "${file}" 2>/dev/null
}

# Appelé APRÈS le titre de n'importe quelle commande (voir log_title). Une seule
# ligne, deux colonnes, et seulement si une vérification a VU une version plus
# récente : rien n'est mesuré ici, donc aucun run ne dépend du réseau.
update_notice() {
	((${UPDATE_NOTICE_SHOWN:-0} == 0)) || return 0
	UPDATE_NOTICE_SHOWN=1
	((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)) || return 0
	_update_disabled_in_file && return 0
	_update_state_read "$(update_state_file)" || return 0
	_update_version_gt "${UPDATE_LATEST}" "${BSNG_VERSION}" || return 0
	log_warn_row "update" "${UPDATE_LATEST} is available — 'sudo backupsystem update' installs it (configuration untouched)"
}

_update_check() {
	local latest
	if ! latest=$(_update_latest_remote); then
		# Pas de réseau, pas de token, pas de release : ce n'est pas une erreur
		# d'un run de sauvegarde, et un minuteur qui crie pour ça finit ignoré.
		log_info_row "check" "no answer from the release repository — nothing compared"
		return 0
	fi
	_update_state_write "${latest}" ||
		log_debug "update: state file not writable ($(update_state_file))"
	if _update_version_gt "${latest}" "${BSNG_VERSION}"; then
		log_info_row "available" "${latest} (installed: ${BSNG_VERSION})"
		log_info_row "install" "sudo backupsystem update"
	elif [[ ${latest} == "${BSNG_VERSION}" ]]; then
		log_info_row "up to date" "${BSNG_VERSION} is the latest release"
	else
		log_info_row "ahead" "installed ${BSNG_VERSION} is newer than the latest release (${latest})"
	fi
	return 0
}

# Un run en cours tient le binaire : le remplacer sous ses pieds mélangerait
# deux versions dans la même exécution.
_update_run_in_progress() {
	[[ -d /run/systemd/system ]] || return 1
	local pid
	pid=$(pgrep -f 'backupsystem (backup|prune|archive)' 2>/dev/null | head -1) || return 1
	[[ -n ${pid} ]]
}

_update_prefix() {
	# Le préfixe se déduit du module en cours : /usr/local/lib/backupsystemNG
	# → /usr/local. C'est ce qui garantit qu'on réinstalle AU MÊME endroit que
	# `make install`, et pas dans un /usr/local par défaut.
	local lib=${BSNG_LIB_DIR:-}
	[[ -n ${lib} ]] || return 1
	[[ ${lib} == */lib/backupsystemNG ]] || return 1
	printf '%s\n' "${lib%/lib/backupsystemNG}"
}

_update_install() {
	if ((EUID != 0)); then
		die "${EX_USAGE}" "update installs system files: run 'sudo backupsystem update'"
	fi
	local latest prefix
	if ! latest=$(_update_latest_remote); then
		die "${EX_PREFLIGHT}" "cannot reach the release repository (no network?)"
	fi
	if ! _update_version_gt "${latest}" "${BSNG_VERSION}"; then
		if [[ ${latest} == "${BSNG_VERSION}" ]]; then
			log_info_row "up to date" "${BSNG_VERSION} is the latest release"
		else
			log_info_row "refused" "the release repository offers ${latest}, older than the installed ${BSNG_VERSION} (no downgrade)"
		fi
		return 0
	fi
	if _update_run_in_progress; then
		die "${EX_PREFLIGHT}" "a backup run is in progress — let it finish, then update"
	fi
	prefix=$(_update_prefix) ||
		die "${EX_CONFIG}" "cannot tell where the modules are installed (BSNG_LIB_DIR=${BSNG_LIB_DIR:-unset})"
	log_info_row "prefix" "${prefix}"
	log_info_row "installed" "${BSNG_VERSION}"
	log_info_row "available" "${latest}"
	ui_confirm "install ${latest} over ${BSNG_VERSION}? the configuration in /etc is not touched" no || {
		log_info_row "cancelled" "nothing installed"
		return 0
	}

	local tmp stage url rc=0
	tmp=$(mktemp -d) || die "${EX_PREFLIGHT}" "cannot create a work directory"
	stage=${tmp}/stage
	url="https://github.com/${UPDATE_REPO}/archive/refs/tags/v${latest}.tar.gz"
	log_info_row "download" "${url}"
	if ! curl -fsSL --max-time 300 -o "${tmp}/src.tar.gz" "${url}"; then
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "download failed"
	fi
	mkdir -p -- "${tmp}/src" || {
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "cannot unpack the release"
	}
	tar -xzf "${tmp}/src.tar.gz" -C "${tmp}/src" --strip-components=1 || {
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "the archive is not readable"
	}
	# L'archive doit porter la version annoncée dans son propre binaire : un
	# tag qui ne correspond pas à son contenu est refusé avant toute écriture.
	if ! grep -q "^BSNG_VERSION=\"${latest}\"" "${tmp}/src/bin/backupsystem" 2>/dev/null; then
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "the archive of ${latest} does not carry that version — nothing installed"
	fi
	if [[ ! -f ${tmp}/src/Makefile || ! -d ${tmp}/src/lib ]]; then
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "the archive is incomplete (Makefile or lib/ missing)"
	fi
	# Mise en scène : `make install` dans un répertoire vide, sans toucher au
	# système. Si la construction échoue, rien n'a bougé.
	log_info_row "stage" "installing into a staging tree"
	if ! make -C "${tmp}/src" install "DESTDIR=${stage}" "PREFIX=${prefix}" >"${tmp}/make.log" 2>&1; then
		printf '%s\n' "$(tail -5 "${tmp}/make.log")" >&2
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "make install failed — the installed version is untouched"
	fi
	# Contrôle de la mise en scène AVANT de la copier en place.
	if ! grep -q "^BSNG_VERSION=\"${latest}\"" "${stage}${prefix}/bin/backupsystem" 2>/dev/null; then
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "the staged binary does not report ${latest} — nothing installed"
	fi
	log_info_row "copy" "${stage}${prefix} → ${prefix}"
	if ! rsync -a -- "${stage}${prefix}/" "${prefix}/"; then
		rm -rf -- "${tmp}"
		die "${EX_PREFLIGHT}" "copy failed — rerun 'sudo make install' from the source tree"
	fi
	rm -rf -- "${tmp}"
	# Preuve finale : c'est le binaire INSTALLÉ qui répond, pas celui de l'étape.
	local got
	got=$("${prefix}/bin/backupsystem" --version 2>/dev/null | awk '{print $NF}')
	if [[ ${got} == "${latest}" ]]; then
		log_ok_row "update installed" "${latest} (was ${BSNG_VERSION}) — configuration in /etc untouched"
		_update_state_write "${latest}" || true
		return 0
	fi
	rc=${EX_BACKUP}
	die "${rc}" "installed, but 'backupsystem --version' answers '${got:-nothing}' instead of ${latest} — check ${prefix}"
}

cmd_update() {
	# Pas de boucle sur "$@" : le dispatch appelle ce verbe sans argument, les
	# options (`--check`, `--yes`) étant analysées une fois pour toutes par
	# parse_args. La boucle qui vivait ici était morte, et le lint du programme
	# entier le disait (`SC2119` : « function's $1 does not mean script's $1 »).
	local check=${OPT_CHECK:-0}
	if ((check != 0)); then
		_update_check
		return 0
	fi
	_update_install
}
