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

# Pose un mode EXACT sur un dossier. `chmod 700` ne retire pas le setgid d'un
# répertoire : POSIX laisse l'implémentation le préserver quand le mode numérique
# ne le nomme pas (mesuré avec coreutils 9.12, sur btrfs comme sur tmpfs : un
# dossier né sous un parent setgid ressortait en 2700 après `chmod 700`). Un
# dossier « fermé » qui garde le setgid continue d'étiqueter tout ce qu'on crée
# dedans avec le groupe du parent — donc on retire le bit explicitement quand le
# mode demandé ne le demande pas.
chmod_exact() {
	local mode=$1 path=$2
	chmod "${mode}" -- "${path}" 2>/dev/null || return 1
	if (((10#${mode} & 02000) == 0)); then
		chmod g-s -- "${path}" 2>/dev/null || true
	fi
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
	else
		# Fichier volatil du run (/tmp) : il suit la règle de la progression,
		# pas celle du dépôt — lisible par le groupe de journaux, et lui seul.
		_run_file_share "${file}"
	fi
}

log_close() {
	BSNG_LOG_FILE=""
}

# Le mode --user est-il demandé ? La réponse vit ici, dans le socle, et pas dans
# lib/user.sh : config_load et dest_verify_identity en dépendent, et les cas de
# test qui sourcent un sous-ensemble de modules (util core ui config snapshot
# dest repo tui-i18n) n'incluent pas user.sh — un appel non défini y cassait la
# sortie au lieu de rendre « non ».
user_mode_on() {
	((${OPT_USER:-0} != 0))
}

# Répertoire des fichiers volatils d'un run (progression live, sortie brute).
# /tmp : effacé au redémarrage, donc rien ne traîne, et jamais le dépôt de
# sauvegarde — sur un NAS, chaque ligne écrite pendant le transfert est une
# opération réseau qui vole du débit. Les fichiers utiles sont recopiés dans le
# snapshot à la fin.
bsng_run_dir() {
	# Un nom PAR COMPTE : « /tmp/backupsystem » appartient au premier qui l'a
	# créé — en pratique root — et tout autre compte retombait alors dans
	# « ~/tmp/backupsystem », c'est-à-dire hors de /tmp. Le suffixe rend le
	# répertoire prévisible pour `tail -f` sans jamais mélanger deux identités,
	# et /tmp reste /tmp : vidé au redémarrage, rien ne traîne.
	local -a candidates=("${TMPDIR:-/tmp}/backupsystem-$(id -un)")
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
			# Les libellés contiennent des chemins : jamais lisible par tous. Mais
			# quand un groupe de journaux est déclaré (LOG_GROUP), c'est lui qui
			# doit pouvoir suivre un run en cours — 2750, comme le dépôt : le
			# groupe LISTE le répertoire au lieu de deviner des noms de fichiers,
			# et le setgid fait hériter le groupe aux fichiers créés ensuite.
			# 2710 (traversée sans lecture) rendait les compteurs de progression
			# inaccessibles en pratique : leurs noms contiennent l'identifiant du
			# run, que personne ne connaît de l'extérieur.
			local group
			group=$(_log_group)
			if [[ -n ${group} ]]; then
				chgrp -- "${group}" "${dir}" 2>/dev/null || true
				chmod 2750 -- "${dir}" 2>/dev/null || true
			else
				# chmod_exact : un 700 numérique laisse survivre le setgid hérité
				# d'un passage précédent avec groupe, et le répertoire restait en
				# 2700 alors qu'il n'a plus de groupe à qui parler.
				chmod_exact 700 "${dir}" 2>/dev/null || true
			fi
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

# Octets écrits cumulés par le run, lus dans /proc. 0 si /proc est illisible
# (processus terminé).
#
# Deux pièges, tous deux mesurés sur cette machine avec un rsync de 100 Mio :
#
#  1. la SOMME de l'arbre compte plusieurs fois le même octet. Un octet de
#     fichier est écrit par rsync dans un tuyau, puis recopié par le processus
#     du transport (ssh) vers le réseau : deux write(2) pour une donnée. En
#     local, rsync écrit en plus la même charge par son pair (générateur /
#     récepteur). La somme affichait donc le double du débit réel — comparé par
#     l'utilisateur à son compteur réseau ;
#  2. wchar d'un SEUL processus local valait déjà 2× la charge : rsync recopie
#     avec copy_file_range, et le noyau compte ces octets à la fois en lecture
#     et en écriture.
#
# On mesure donc chaque processus une fois, et on retient le MAXIMUM de l'arbre
# — la plus grosse copie d'un même flux — et non la somme. La grandeur retenue
# est celle qui n'est pas doublée par un tuyau : write_bytes (octets arrivés sur
# la couche de stockage, donc sur le disque du dépôt) quand il y en a, sinon
# wchar (dépôt distant : le client n'écrit que dans un socket, et ces octets
# sont exactement le débit du lien).
proc_write_bytes() {
	local pid wc wb rb best_file=0 best_stream=0 best_read=0
	local key val
	for pid in $(proc_descendants "$1"); do
		wc=0
		wb=0
		rb=0
		# Redirection d'erreur sur le GROUPE : un /proc disparu entre la lecture
		# de l'arbre et l'ouverture fait écrire à bash « No such file or
		# directory » avant que « 2>/dev/null » posé sur le « done » ne
		# s'applique — le message fuyait dans la sortie du run.
		{
			while read -r key val; do
				case ${key} in
				wchar:) wc=${val} ;;
				write_bytes:) wb=${val} ;;
				read_bytes:) rb=${val} ;;
				*) ;;
				esac
			done <"/proc/${pid}/io"
		} 2>/dev/null || true
		((wc > best_stream)) && best_stream=${wc:-0}
		((wb > best_file)) && best_file=${wb:-0}
		# Une copie LOCALE (copy_file_range) n'écrit ni ne lit par write()/read() :
		# seuls les octets lus sur le disque bougent. Sans eux, une restauration
		# locale affichait un débit nul alors qu'elle copiait.
		((rb > best_read)) && best_read=${rb:-0}
	done
	# Le plus GRAND des deux, pas « fichier s'il existe » : une RESTAURATION
	# tire les données par un rsync dont les seules écritures disque sont sa
	# ligne de journal (quelques octets, via splice), tandis que le débit réel
	# passe par le ssh (octets écrits). Prendre best_file rendait « 4 o » puis
	# plus rien pendant un transfert à 60 Mo/s.
	local best=${best_file}
	((best_stream > best)) && best=${best_stream}
	((best_read > best)) && best=${best_read}
	printf '%s\n' "${best}"
}

# Commande à annoncer pour suivre le flux d'un run en cours. Le répertoire de
# run est privé (700) et un run réel tourne sous sudo : annoncer « tail -f »
# seul envoie l'utilisateur sur un « Permission denied » sur son propre écran.
# euid et sudo_user sont paramétrables pour être vérifiables (EUID est en
# lecture seule).
progress_follow_cmd() {
	local file=$1 euid=${2:-} sudo_user=${3:-}
	if [[ -z ${euid} ]]; then
		euid=${EUID}
		sudo_user=${SUDO_USER:-}
	fi
	# Le groupe se vérifie AVANT sudo : un membre du groupe de journaux lit le
	# fichier directement (640 dans un répertoire 2710), et `sudo` lui imposerait
	# une authentification pour rien.
	local group who=""
	group=$(_log_group)
	if [[ -n ${group} ]]; then
		who=${sudo_user}
		[[ -n ${who} ]] || who=$(id -un 2>/dev/null) || who=""
		if [[ -n ${who} ]] && grep -qx -- "${group}" < <(id -nG "${who}" 2>/dev/null | tr ' ' '\n'); then
			printf 'tail -f %s\n' "${file}"
			return 0
		fi
	fi
	if ((euid == 0)) && [[ -n ${sudo_user} ]]; then
		printf 'sudo tail -f %s\n' "${file}"
	else
		printf 'tail -f %s\n' "${file}"
	fi
}

# Groupe des journaux déclaré, ou rien. CFG peut ne pas exister (appel avant le
# chargement de la configuration) : sous `set -u`, `${CFG[...]}` y échouerait.
_log_group() {
	declare -p CFG >/dev/null 2>&1 || return 0
	if [[ -v CFG[LOG_GROUP] ]]; then
		printf '%s\n' "${CFG[LOG_GROUP]}"
	fi
	return 0
}

# Un fichier volatil du run (journal, progression, compteur) suit la règle des
# journaux livrés : lisible par le groupe de journaux quand il est déclaré, et
# par personne d'autre. Sans cela, /tmp/backupsystem/<id>.progress restait en
# 600 root alors que LOG_GROUP=logbkp était renseigné.
_run_file_share() {
	local f=$1 group
	group=$(_log_group)
	[[ -n ${group} && -e ${f} ]] || return 0
	chgrp -- "${group}" "${f}" 2>/dev/null || true
	chmod 640 -- "${f}" 2>/dev/null || true
	return 0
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
# Lignes différées jusqu'au bandeau de démarrage. Un contrôle de destination
# s'exécute parfois AVANT que la session ne s'ouvre : un avertissement publié là
# se lit au-dessus du titre, sans le contexte qu'il commente (« first run from
# 'homeAlain' » apparaissait avant le ⧉ de démarrage).
_LOG_DEFERRED=()

log_defer_row() { # $1 niveau (INFO|WARN), $2 étiquette de grille, $3 texte
	_LOG_DEFERRED+=("${1}"$'\t'"${2}"$'\t'"${3}")
}

log_defer_warn() { # $1 étiquette, $2 texte
	log_defer_row WARN "${1}" "${2}"
}

log_flush_deferred() {
	local row level label text
	((${#_LOG_DEFERRED[@]} == 0)) && return 0
	for row in "${_LOG_DEFERRED[@]}"; do
		IFS=$'\t' read -r level label text <<<"${row}"
		if [[ ${level} == WARN ]]; then
			log_warn_row "${label}" "${text}"
		else
			log_info_row "${label}" "${text}"
		fi
	done
	_LOG_DEFERRED=()
}

log_title() {
	_log_file TITLE "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_title "$*"
		# Après le PREMIER titre (le bandeau de démarrage), et une seule fois
		# par exécution : « une version est disponible » se lit là où l'on
		# regarde déjà, sans qu'aucune commande n'aille sur le réseau.
		update_notice
	fi
	log_flush_deferred
}

log_ok() {
	# Journal : même étiquette que l'information. À l'écran, la couleur dit la
	# réussite ; un journal qui mélange [OK] et [INFO] oblige à connaître deux
	# vocabulaires pour le relire après coup.
	_log_file INFO "$@"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_ok "$@"
	fi
}

# Conclusion d'un run : UNE ligne, que `--quiet` ne coupe pas.
#
# Les minuteurs systemd lancent `backup --quiet --only <fam>` et
# `prune --yes --quiet` : journalctl n'y voyait alors que les erreurs, et un run
# réussi ne laissait aucune trace — impossible de distinguer « a bien tourné »
# de « n'a rien fait ». Cette ligne est le seul compte rendu que le silence
# automatique laisse passer : identifiant, volumes, durée, verdict.
log_conclusion() {
	# Retenue pour l'annonce de bureau : la notification dit la MÊME chose que
	# la ligne de journal, sans deuxième formulation à tenir à jour.
	BSNG_CONCLUSION="$*"
	_log_file INFO "conclusion : $*"
	((${OPT_JSON:-0} == 0)) || return 0
	# À l'écran : SEULEMENT en mode silencieux. Un run interactif affiche déjà
	# le bloc de synthèse, et la conclusion en répétait chaque chiffre. En
	# revanche un run de minuteur (`--quiet`) n'imprime que ça — c'est la ligne
	# que journalctl garde, et sans elle « a tourné » ressemblait à « rien fait ».
	((${OPT_QUIET:-0} != 0)) || return 0
	printf '%s: %s\n' "${BSNG_APP:-backupsystemNG}" "$*"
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
# Même grille que log_warn_row, mais pour une information : ce qui était écrit
# « [INFO] phrase avec un : au milieu » se lit maintenant en deux colonnes.
log_info_row() {
	local label=$1 value=$2
	_log_file INFO "$(printf '%s %s' "${label}" "${value}")"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_BLUE}" "[INFO]" "${label}" "${value}"
	fi
}

# Même chose quand le fait est une RÉUSSITE (« rien à élaguer », « rien à
# faire ») : la couleur dit le succès sans rendre la ligne bavarde. Définie UNE
# fois : deux définitions du même nom, et c'est la seconde qui gagne — le niveau
# écrit dans le fichier de journal dépendait donc de l'ordre du fichier.
log_ok_row() {
	local label=$1 value=$2
	# Même règle que `log_ok` et `_run_ok` : l'étiquette du journal est celle de
	# l'écran ([INFO]), la couleur verte porte le succès.
	_log_file INFO "$(printf '%s %s' "${label}" "${value}")"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_GREEN}" "[INFO]" "${label}" "${value}"
	fi
}


log_warn_row() {
	local label=$1 value=$2
	_log_file WARN "$(printf '%s %s' "${label}" "${value}")"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_YELLOW}" "[WARN]" "${label}" "${value}"
	fi
}

# Bilan d'un parcours complet (`verify --snapshot all`) : le rouge dit que le
# run a rendu un code d'échec, sans avoir à le déduire du nombre de lignes.
log_err_row() {
	local label=$1 value=$2
	_log_file ERROR "$(printf '%s %s' "${label}" "${value}")"
	if ((${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_RED}" "[ERROR]" "${label}" "${value}"
	fi
}

# Tracé en deux colonnes, même grille que le bloc de contexte du run : un
# libellé et sa valeur ne commencent pas à une colonne différente selon qu'ils
# sont informatifs ou de simple tracé. Journalisé comme log_debug.
log_debug_row() {
	local label=$1 value=$2
	_log_file DEBUG "$(printf '%s %s' "${label}" "${value}")"
	if ((${OPT_VERBOSE:-0} != 0 && ${OPT_QUIET:-0} == 0 && ${OPT_JSON:-0} == 0)); then
		ui_row "${C_BLUE}" "DEBUG" "${label}" "${value}"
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
	# Un compteur d'attente en cours laisserait sa dernière trame à l'écran :
	# `die` sort sans repasser par `ui_ticker_stop`, et la ligne survivait sous
	# le verdict (« INFO reading (data tree) 31s »).
	if declare -F ui_ticker_stop >/dev/null; then
		ui_ticker_stop
	fi
	# retenu pour l'alerte d'échec : au moment du piège EXIT, le message n'est
	# plus dans la portée de la fonction qui a appelé die
	BSNG_LAST_ERROR="$*"
	log_error "$@"
	exit "${code}"
}

_on_err() {
	local rc=$1 cmd=$2 line=$3
	trap - ERR
	if declare -F ui_ticker_stop >/dev/null; then
		ui_ticker_stop
	fi
	# Retenu pour l'alerte d'échec (piège EXIT) : sans cela, un échec inattendu
	# partait avec « message : inconnu » alors que le seul texte utile était ici.
	BSNG_LAST_ERROR="unexpected failure (code ${rc}, line ${line}): ${cmd}"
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
# Journal devenu incrivable en cours de route : le dire UNE fois par chemin.
# Deux sondes coexistent dans `run_cmd` (avant le lancement, puis pour l'en-tête
# de la commande) : sans ce garde-fou, un dépôt qui disparaît produisait deux
# avertissements pour un seul fait.
_runlog_unwritable() {
	local path=$1
	[[ ${_RUNCMD_LOGFILE_WARNED:-} == "${path}" ]] && return 0
	_RUNCMD_LOGFILE_WARNED=${path}
	log_warn_row "unwritable log" "${path} (output sent to stdout)"
	return 0
}

run_cmd() {
	local logfile=$1
	shift
	local desc=$1
	shift
	local quoted
	printf -v quoted '%q ' "$@"

	if ((${OPT_DRY_RUN:-0} != 0)); then
		# Le plan, UNE fois : « log_debug » puis « ui_dry » imprimaient la même
		# commande deux fois sous --verbose --dry-run.
		ui_dry "${desc} : ${quoted}"
		if [[ -n ${logfile} ]]; then
			# « 2>/dev/null » AVANT la redirection : si le chemin du journal
			# n'existe pas (ssh, simulation), bash signalerait l'échec avant
			# d'avoir appliqué la redirection d'erreur.
			printf '[DEBUG] %s\n' "${quoted}" 2>/dev/null >>"${logfile}" || true
		fi
		return 0
	fi

	# Journal déjà jugé incrivable par l'appelant — une décision prise une fois
	# par run, parce que les parties s'exécutent dans un sous-shell (spinner) où
	# un drapeau local ne remonte pas : l'avertissement sortait alors une fois
	# par partie. Et rien n'est sondé en simulation, qui n'écrit pas.
	if [[ -n ${logfile} && ${logfile} == "${RUNCMD_UNWRITABLE_LOG:-}" ]]; then
		logfile=""
	fi
	if [[ -n ${logfile} ]] && ! { : 2>/dev/null >>"${logfile}"; }; then
		_runlog_unwritable "${logfile}"
		logfile=""
	fi
	log_debug "${desc} : ${quoted}"

	local rc=0
	# Sonde : si le journal n'est plus inscriptible (dépôt NFS tombé, disque
	# plein), on continue SANS journal. Sinon la redirection lèverait ERR et le
	# run mourrait en code 1 au lieu du code documenté.
	if [[ -n ${logfile} ]] &&
		! { printf '\n# %s\n# %s\n' "${desc}" "${quoted}" >>"${logfile}"; } 2>/dev/null; then
		_runlog_unwritable "${logfile}"
		logfile=""
	fi
	if [[ -n ${logfile} && -t 1 ]] && ((${OPT_PROGRESS:-0} != 0)); then
		# La progression de rsync sort sur la SORTIE STANDARD (mesuré : rien sur
		# stderr). Sa sortie d'erreur, elle, porte aussi la bannière du serveur :
		# pam_motd écrit sur le canal ssh AVANT que rsync ne démarre, et rsync ne
		# peut pas la filtrer (ce n'est pas un de ses messages). La faire passer
		# par « tee » l'affichait donc en plein écran au milieu de la
		# progression ; elle rejoint le journal, où elle ne gêne personne.
		# shellcheck disable=SC2094 # « tee » lit le TUYAU, pas le fichier : rien
		# n'est lu et écrit en même temps, seul le journal reçoit les deux flux.
		"$@" 2>>"${logfile}" | tee -a "${logfile}"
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
				log_warn_row "${desc}" "expected exit code ${rc} (non-fatal)"
			fi
		else
			log_error "${desc} failed (exit code ${rc})"
		fi
	fi
	return "${rc}"
}

# Nombre de fichiers réguliers transférés, lu dans les statistiques de rsync
# (« Number of regular files transferred: »). C'est rsync lui-même qui le dit :
# la valeur existe quel que soit le chemin d'exécution, alors que le journal
# d'éléments (--log-file) peut rester vide — constaté sur une sauvegarde de /
# en ssh, où le bilan annonçait « no file written » après 30 Gio écrits.
#
# $2 est l'offset de départ dans le journal : le fichier est commun aux parties
# du run, seule la tranche écrite par CETTE partie compte.
rsync_stats_files_written() {
	local log=$1 from=${2:-0} counted
	[[ -n ${log} && -r ${log} ]] || return 1
	# Le séparateur de milliers suit la LOCALE de rsync : « 1,082 » en anglais,
	# « 1.082 » en français, « 1 082 » quand c'est une espace. Un motif qui
	# n'acceptait que chiffres et virgules s'arrêtait au séparateur et ne
	# retenait que le dernier groupe — « 082 », que bash lisait ensuite en octal
	# (« valeur trop grande pour la base »). On ne garde donc que les chiffres :
	# la ligne ne porte rien d'autre après les deux-points.
	counted=$(tail -c +"$((from + 1))" -- "${log}" 2>/dev/null |
		grep -a '^Number of regular files transferred:' | tail -1 |
		sed 's/^[^:]*:[[:space:]]*//' | tr -cd '0-9') || counted=""
	[[ ${counted} =~ ^[0-9]+$ ]] || return 1
	# Zéro de tête retiré à la source : tous les appelants manipulent ensuite un
	# entier décimal, sans risquer une lecture octale.
	printf '%d\n' "$((10#${counted}))"
}

# Fichiers réguliers écrits par rsync, d'après son journal de progression
# (--log-file-format='%i %n' : « >f+++++++++ chemin »). Les lignes d'en-tête et de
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
