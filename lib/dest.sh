# shellcheck enable=all
# shellcheck shell=bash
#
# Destination : identité du dépôt, empreinte du système de fichiers, verrou,
# contrôles d'espace / recouvrement, puis préflight commun aux sauvegardes.

DEST_RAW=""
# 1 quand la destination n'a AUCUNE vue locale (ssh sans DESTINATION) : le
# chemin manipulé est alors celui du serveur, et rien ne doit être lu ici.
DEST_NO_LOCAL=0
DEST_META=""
DEST_REPO=""
SNAP_ROOT=""
# Deux arbres de snapshots sous ${SNAP_ROOT} : « system » (system + meta) et
# « data » (data + meta). SNAP_FAMILY dit dans lequel l'appel courant
# travaille ; toute commande le pose explicitement avant d'utiliser snap_dir,
# snap_list, snap_exists, snap_manifest_get ou repo_*_latest, car deux
# snapshots de même identifiant peuvent exister, un par arbre.
SNAP_FAMILIES=(system data)
SNAP_FAMILY="system"
LOG_DIR=""
HOST_RAW=""
HOST_SAFE=""
DEST_TRANSPORT_DESC=""
# Vrai seulement si CE run a effectivement pris le verrou : un run qui échoue
# au préflight (avant dest_lock) ne doit pas trancher le fichier d'un autre.
BSNG_LOCK_HELD=0
# Motif du dernier échec d'un assistant du serveur, tel qu'il l'a écrit
# (« [ERROR] libellé<TAB>valeur »). Renseigné par dest_rsh_quiet. Il existe pour
# les chemins qui MEURENT sur ce code : sous --quiet (les unités systemd) la
# ligne n'est pas affichée, et un run arrêté avant l'ouverture du journal n'a
# nulle part où la consigner — « remote lock failed (code 1) » sans cause a coûté
# une soirée de chasse au pid.
DEST_REMOTE_ERR=""

# Charge la config et calcule tous les chemins dérivés.
# $1 = "soft" : une configuration invalide n'arrête pas — c'est le mode dont
# « doctor » a besoin, puisqu'il diagnostique justement les configurations
# invalides (il mourait en EX_CONFIG avant d'afficher le moindre tableau).
ctx_load() {
	local mode=${1:-strict}
	local file=${OPT_CONFIG:-${BSNG_CONFIG_FILE}}
	config_load "${file}"
	if [[ ${mode} == soft ]]; then
		config_validate relaxed >/dev/null 2>&1 || true
	else
		config_validate
	fi

	# En ssh, DESTINATION est ignoré : la destination EST la racine vue par le
	# serveur (SSH_PATH). Aucune vue locale n'existe, et le reste du code
	# raisonne sur une seule arborescence — c'est ce qui rend la règle
	# vérifiable : plus personne ne touche ce chemin localement.
	DEST_NO_LOCAL=0
	if dest_is_remote; then
		DEST_RAW=$(dest_remote_root)
		# Filet : une racine vide donnerait « /.backupsystem » et écrirait à la
		# racine du serveur. La validation le refuse en amont ; ceci protège les
		# chemins qui n'y passent pas.
		if [[ -z ${DEST_RAW} ]]; then
			die "${EX_CONFIG}" "SSH_PATH is empty: with the ssh transport it names the destination (DESTINATION is ignored)."
		fi
		DEST_NO_LOCAL=1
	else
		DEST_RAW=${CFG[DESTINATION]}
	fi
	DEST_RAW=${DEST_RAW%/}
	DEST_META=${DEST_RAW}/.backupsystem
	# HOST_RAW reste le nom RÉEL de la machine : il sert au verrou (savoir si son
	# détenteur est mort), au courriel et au manifeste. HOST_SAFE nomme le
	# répertoire du dépôt et suit HOST_LABEL, parce qu'une même machine peut avoir
	# deux configurations — deux racines de données — et donc deux dépôts.
	HOST_RAW=$(uname -n)
	HOST_SAFE=$(sanitize_host "${CFG[HOST_LABEL]:-${HOST_RAW}}")
	DEST_REPO=${DEST_RAW}/${HOST_SAFE}
	SNAP_ROOT=${DEST_REPO}/snapshots
	# Défaut neutre : chaque commande choisit son arbre explicitement ensuite.
	# Mais un SECOND chargement ne doit pas défaire ce choix : c'est ainsi qu'un
	# « verify --part data » a déjà lu l'arbre système en annonçant data — un faux
	# vert, la pire des réponses pour un outil de sauvegarde.
	[[ -n ${SNAP_FAMILY:-} ]] || SNAP_FAMILY=system
	LOG_DIR=${DEST_META}/logs

	# Invariant, pas un réglage : tout ce que l'outil crée naît fermé. Un run de
	# minuteur part d'un umask 0022 (celui de systemd), et un dépôt de sauvegarde
	# contient ce qu'il faut pour tout reconstruire — manifestes, crontabs,
	# environnements de shell, archives. `ctx_load` est le seul point d'entrée :
	# l'appliquer ici couvre toutes les commandes, et une valeur permissive en
	# configuration ne peut donc plus l'affaiblir. Partager en lecture reste
	# possible, mais par LOG_GROUP, qui pose ses droits explicitement (2750/640)
	# par-dessus le masque, et jamais sur l'arbre de contenu.
	umask 0077
	return 0
}

# --- transport de la destination -------------------------------------------
# local : la destination est un chemin de CE système (disque monté, NFS, etc.).
# ssh   : les données sont écrites par un rsync qui tourne SUR le serveur. Les
#         chemins restent les mêmes des deux côtés (arborescence partagée,
#         vérifiée au préflight), mais ce sont les appels système du serveur
#         qui posent propriétaire, groupe, ACL et xattrs — d'où -A et -X
#         réellement utilisables, et plus de couche d'identité NFS entre les deux.

dest_transport() { printf '%s\n' "${CFG[DEST_TRANSPORT]:-mountpoint}"; }
dest_is_remote() { [[ $(dest_transport) == ssh ]]; }

# Ce que le transport traverse, pour une ligne d'affichage : le point de
# montage qui porte la destination en local, l'hôte en ssh. Aucune sonde
# distante : une commande en lecture seule (`list`) dit où elle lit sans
# payer l'aller-retour de `dest_check_transport`.
dest_transport_target() {
	local mp
	case $(dest_transport) in
	ssh) printf '%s\n' "${CFG[SSH_HOST]:-?}" ;;
	mountpoint | local)
		mp=$(dest_mount_target "${DEST_RAW}" 2>/dev/null) || mp=""
		printf '%s\n' "${mp:-?}"
		;;
	*) printf '%s\n' "${DEST_RAW}" ;;
	esac
}

# Contexte d'une conclusion en une ligne (`log_conclusion`) : transport,
# destination et fichier de configuration. Sous `--quiet`, journald ne garde
# que cette ligne ; sans ces trois faits, deux dépôts ou deux configurations
# produisaient la même conclusion. Vide tant que le contexte n'est pas chargé
# (échec avant `ctx_load`, configuration illisible).
dest_conclusion_context() {
	local -a bits=()
	if declare -p CFG >/dev/null 2>&1 && [[ -n ${CFG[DEST_TRANSPORT]:-} ]]; then
		bits+=("transport ${CFG[DEST_TRANSPORT]}")
	fi
	if [[ -n ${DEST_RAW:-} ]]; then
		local dest=${DEST_RAW}
		# En ssh, DEST_RAW est le chemin du serveur : sans l'hôte, la
		# destination ne dit pas où elle se trouve.
		if [[ ${CFG[DEST_TRANSPORT]:-} == ssh && -n ${CFG[SSH_HOST]:-} ]]; then
			dest="${CFG[SSH_HOST]}:${dest}"
		fi
		bits+=("destination ${dest}")
	fi
	local conf=${OPT_CONFIG:-${BSNG_CONFIG_FILE:-}}
	if [[ -n ${conf} ]]; then
		bits+=("config: ${conf}")
	fi
	((${#bits[@]} == 0)) && return 0
	printf ' · %s' "${bits[@]}"
	printf '\n'
	return 0
}

# Assistant d'empreintes côté serveur : installe par prepare-nas.sh, autorise
# en root par sudo. Il lit le disque du NAS, donc rien ne traverse le reseau.
readonly DEST_VERIFY_HELPER=/usr/local/sbin/bsng-verify

# Répertoire des trois assistants côté client (share/nas du paquet).
_dest_helper_src_dir() {
	local base=${BSNG_SHARE_DIR:-}
	base=${base%/templates}
	local d
	for d in "${base}/nas" "${BSNG_ROOT:-}/share/nas"; do
		[[ -n ${d} && ${d} != /nas ]] || continue
		[[ -f ${d}/bsng-verify.sh ]] || continue
		printf '%s\n' "${d}"
		return 0
	done
	return 1
}

# Ligne de commande distante d'un assistant, selon le mode.
#
# Mode système : l'assistant est installé par `server-setup` dans
# /usr/local/sbin et passe par une règle sudoers. Mode --user : il vit dans
# ~/.local/bin du compte ssh, s'appelle sans sudo, et la RACINE AUTORISÉE vient
# de l'appelant (BSNG_<OUTIL>_ROOT) au lieu de /etc/bsng-rmtree.root — le
# contrôle reste, sa source change. `$HOME` est laissé littéral : il est développé
# par le shell du serveur, seule façon d'écrire un chemin absolu dans le home
# d'un compte dont on ne connaît pas le nom d'utilisateur.
dest_helper_cmd() {
	local name=$1
	shift
	local -a q=()
	local a
	for a in "$@"; do
		# Quoté SEULEMENT quand c'est nécessaire : un chemin ordinaire part tel
		# quel, lisible dans le journal et dans les doubles de test qui rejouent
		# la ligne ; un chemin avec espace ou métacaractère est protégé.
		case ${a} in
		*[!A-Za-z0-9._/+=,:@%-]* | "") q+=("$(printf '%q' "${a}")") ;;
		*) q+=("${a}") ;;
		esac
	done
	local qargs=""
	((${#q[@]} > 0)) && qargs="${q[*]}"
	if user_mode_on; then
		local env
		case ${name} in
		bsng-verify) env=BSNG_VERIFY_ROOT ;;
		bsng-rmtree) env=BSNG_RMTREE_ROOT ;;
		bsng-lock) env=BSNG_LOCK_ROOT ;;
		*) env="" ;;
		esac
		# shellcheck disable=SC2016 # $HOME appartient au shell du SERVEUR
		printf '%s=%s "$HOME/.local/bin/%s"%s\n' \
			"${env}" "$(printf '%q' "$(dest_remote_root)")" "${name}" "${qargs:+ ${qargs}}"
	else
		printf 'sudo /usr/local/sbin/%s%s\n' "${name}" "${qargs:+ ${qargs}}"
	fi
}

# Pousse les trois assistants dans ~/.local/bin du compte ssh, à CHAQUE run,
# empreintes comparées. Un `make install` côté client laisserait sinon une copie
# périmée sur le serveur, et le format des empreintes dériverait en silence —
# on ne remplace donc que ce qui a changé, et on le dit en une ligne.
# Une seule poussée par run, quelle que soit la première commande qui a besoin
# d'un assistant : `delete` ou `verify` lancés sur une machine neuve doivent
# poser les trois avant de les appeler, sans dépendre d'un `backup` préalable.
_DEST_HELPERS_READY=0
dest_helpers_ensure() {
	[[ ${_DEST_HELPERS_READY} == 1 ]] && return 0
	dest_helpers_push
	_DEST_HELPERS_READY=1
	return 0
}

dest_helpers_push() {
	dest_is_remote && user_mode_on || return 0
	local dir name src lsum rsum
	dir=$(_dest_helper_src_dir) || {
		log_warn_row "helpers" "local helpers not found (share/nas): nothing pushed to ${CFG[SSH_HOST]}"
		return 0
	}
	# shellcheck disable=SC2016 # $HOME appartient au shell du SERVEUR
	if ! dest_rsh 'mkdir -p "$HOME/.local/bin" && chmod 700 "$HOME/.local/bin"' 2>/dev/null; then
		log_warn_row "helpers" "cannot create ~/.local/bin on ${CFG[SSH_HOST]}: the run will fail at the first helper"
		return 0
	fi
	for name in bsng-verify bsng-rmtree bsng-lock; do
		src=${dir}/${name}.sh
		[[ -f ${src} ]] || continue
		lsum=$(sha256sum -- "${src}" 2>/dev/null | awk '{print $1}') || lsum=""
		rsum=$(dest_rsh "sha256sum \"\$HOME/.local/bin/${name}\" 2>/dev/null" 2>/dev/null |
			awk '{print $1}') || rsum=""
		[[ -n ${lsum} && ${rsum} == "${lsum}" ]] && continue
		if dest_rsh_stdin "cat > \"\$HOME/.local/bin/${name}\" && chmod 700 \"\$HOME/.local/bin/${name}\"" \
			<"${src}" 2>/dev/null; then
			log_info_row "helper pushed" "${name} → ${CFG[SSH_HOST]}:~/.local/bin/"
		else
			log_warn_row "helper" "cannot push ${name} to ${CFG[SSH_HOST]}"
		fi
	done
	return 0
}

# En mode système, l'appel reste celui d'avant : argv séparés, sudo. En --user
# il devient un SCRIPT (préfixe d'environnement + $HOME littéral), ce qu'un
# argv ne sait pas exprimer.
dest_verify_helper() {
	if user_mode_on; then
		dest_helpers_ensure
		dest_rsh_quiet "$(dest_helper_cmd bsng-verify "$@")"
		return $?
	fi
	dest_rsh_quiet_q sudo "${DEST_VERIFY_HELPER}" "$@"
}

# Racine de la destination telle que la voit le SERVEUR : SSH_PATH, et rien
# d'autre. Pas de repli sur DESTINATION — en transport ssh il n'existe aucune
# vue locale, donc « le même chemin » ne veut rien dire. La validation refuse un
# SSH_PATH vide avant qu'on arrive ici.
dest_remote_root() {
	printf '%s\n' "${CFG[SSH_PATH]:-}"
}

# Traduit un chemin de la destination (vue locale) vers la vue du serveur.
dest_path() {
	local p=$1
	if ! dest_is_remote; then
		printf '%s\n' "${p}"
		return 0
	fi
	if [[ ${p} == "${DEST_RAW}"* ]]; then
		printf '%s%s\n' "$(dest_remote_root)" "${p#"${DEST_RAW}"}"
	else
		printf '%s\n' "${p}"
	fi
}

# Options ssh effectives : celles de la configuration, PLUS les garde-fous
# qu'elle n'exprime pas. But : `SSH_OPTS="-i /chemin/clé"` doit suffire, sans
# recopier trois « -o » que personne ne sait écrire de tête.
DEST_SSH_OPTS=()
dest_ssh_opts() {
	DEST_SSH_OPTS=()
	local raw=${CFG[SSH_OPTS]:-}
	local -a user=()
	[[ -n ${raw} ]] && read -r -a user <<<"${raw}"
	DEST_SSH_OPTS+=("${user[@]}")
	# L'identité nommée par « -i » (soudée ou séparée) désigne aussi le dossier
	# de son known_hosts.
	local -i i
	local idfile=""
	for ((i = 0; i < ${#user[@]}; i++)); do
		case ${user[i]} in
		-i) idfile=${user[i + 1]:-} ;;
		-i?*) idfile=${user[i]#-i} ;;
		*) ;;
		esac
	done
	local key=" ${raw} "
	# Sans IdentitiesOnly, ssh propose TOUTES les clés de l'agent et le serveur
	# coupe après « too many authentication failures » — un message qui ne dit
	# pas qu'il fallait cette option.
	[[ ${key} == *IdentitiesOnly* ]] || DEST_SSH_OPTS+=(-o IdentitiesOnly=yes)
	# Hôte inconnu = refus, jamais une question : un run de minuteur n'a
	# personne pour répondre, et une empreinte acceptée à la main ne se
	# reproduit pas.
	[[ ${key} == *StrictHostKeyChecking* ]] || DEST_SSH_OPTS+=(-o StrictHostKeyChecking=yes)
	# Le known_hosts de celui qui possède la clé : sous sudo, le défaut est
	# celui de root, et l'empreinte déjà acceptée serait redemandée.
	if [[ ${key} != *UserKnownHostsFile* && -n ${idfile} && ${idfile} == /* ]]; then
		DEST_SSH_OPTS+=(-o "UserKnownHostsFile=$(dirname -- "${idfile}")/known_hosts")
	fi
	return 0
}

# Exécute une commande sur le serveur. BatchMode : aucun mot de passe possible,
# donc un échec clair au lieu d'une attente.
dest_rsh() {
	dest_ssh_opts
	local -a opts=("${DEST_SSH_OPTS[@]}")
	# -n : l'entrée standard de ssh est /dev/null. Sans lui, ssh recopie notre
	# stdin vers la commande distante — et lancé en tâche de fond, il lit le
	# terminal, reçoit SIGTTIN et se suspend, entraînant tout le pipeline.
	ssh -n -o BatchMode=yes -o ConnectTimeout=10 "${opts[@]}" "${CFG[SSH_HOST]}" -- "$@"
}

# Les arguments d'une commande distante, quotés un par un.
#
# ssh recolle ses arguments par des espaces et les fait lire par le shell du
# serveur : `ssh hote -- test -e "/srv/back up/x"` arrive côté serveur en DEUX
# arguments, et `bsng-lock acquire "/srv/back up"` reçoit trois mots au lieu de
# deux (il sort alors en 2, traduit en EX_PREFLIGHT). Mesuré avec un faux ssh
# qui recolle comme OpenSSH. À utiliser pour tout ARGV ; garder dest_rsh pour un
# script entier passé en UN argument.
dest_quote_argv() {
	local a
	for a in "$@"; do
		printf '%q ' "${a}"
	done
	printf '\n'
}
dest_rsh_q() {
	local line
	line=$(dest_quote_argv "$@")
	# shellcheck disable=SC2086 # la ligne est déjà quotée argument par argument
	dest_rsh ${line}
}
dest_rsh_quiet_q() {
	local line
	line=$(dest_quote_argv "$@")
	# shellcheck disable=SC2086 # la ligne est déjà quotée argument par argument
	dest_rsh_quiet ${line}
}

# Comme dest_rsh, mais SANS « -n » : ssh recopie alors son entrée standard vers
# la commande distante. Indispensable pour tout ce qui alimente le serveur par
# un tube (`tar -czf - | ssh 'cat > fichier'`). `-n` y envoyait /dev/null, le
# fichier déposé était vide, et l'extraction échouait sur « gzip: unexpected end
# of file » — sans que le transfert, lui, ait signalé la moindre erreur.
dest_rsh_stdin() {
	dest_ssh_opts
	local -a opts=("${DEST_SSH_OPTS[@]}")
	ssh -o BatchMode=yes -o ConnectTimeout=10 "${opts[@]}" "${CFG[SSH_HOST]}" -- "$@"
}

# Ouvre un shell interactif DANS le snapshot qui vient d'être écrit
# (`backup --go-snapshot`). Ce n'est pas un chroot : on regarde le résultat, on
# ne répare pas un système — `chroot --to` fait cela, avec ses montages.
# Deux transports, deux gestes : un `cd` local, ou une session sur le serveur
# avec l'identité et les options qui ont servi au run (mêmes clé, known_hosts).
dest_shell_in() {
	local path=$1 q sh_l
	dest_ssh_opts
	local -a opts=("${DEST_SSH_OPTS[@]}")
	# Le shell demandé vient de l'utilisateur, pas d'une configuration : on ne
	# l'interpole pas. Seul le guillemet simple est protégé.
	q=${path//\'/\'\\\'\'}

	if ! dest_is_remote; then
		[[ -d ${path} ]] || return 1
		# Même mécanique qu'en ssh : le terminal peut être dans le même état,
		# et un `cd` sans shell interactif ne sert à rien.
		if command -v python3 >/dev/null 2>&1; then
			# shellcheck disable=SC2016 # $1 et ${SHELL:-…} appartiennent au bash
			# qui reçoit ce programme en argument : ils se développent chez lui.
			_dest_tty_exec bash -c 'cd -- "$1" && exec "${SHELL:-/bin/bash}" -l' _ "${path}"
			return $?
		fi
		(
			cd -- "${path}" || exit 1
			exec "${SHELL:-/bin/bash}" -l
		)
		return $?
	fi

	# On s'élève D'ABORD, on change de répertoire ensuite : le dossier d'un
	# snapshot est en 700 root (2750 root:<groupe> avec LOG_GROUP), donc le
	# compte ssh n'a pas le droit de le traverser — un `cd` placé avant
	# l'élévation échoue, `&&` court-circuite, aucune session.
	#
	# Deux temps dans UNE session (donc un seul pseudo-terminal, et un cache de
	# mot de passe valable pour les deux) : `sudo -v` valide le mot de passe —
	# c'est là que l'invite apparaît, comme dans `server-setup` — puis le shell
	# démarre en `sudo -n`, sans rien redemander. Une invite perdue au milieu du
	# `sh -c` laissait la console muette, sans message.
	#
	# `-t` force un pseudo-terminal : sans lui, l'élévation n'a pas de quoi
	# demander le mot de passe et ssh ne transmet pas les touches.
	if user_mode_on; then
		# Le snapshot appartient au compte : rien à élever, et `sudo -v`
		# demanderait un mot de passe que le mode n'a pas.
		sh_l="exec sh -c 'cd ${q} && exec \"\${SHELL:-/bin/bash}\" -i'"
	else
		sh_l="sudo -v && exec sudo -n sh -c 'cd ${q} && exec \"\${SHELL:-/bin/bash}\" -i'"
	fi
	log_debug "session ssh: ssh -t -o BatchMode=no ${opts[*]} ${CFG[SSH_HOST]} -- ${sh_l}"

	if command -v python3 >/dev/null 2>&1; then
		# `_dest_tty_exec` reprend le premier plan du terminal s'il appartient à
		# un groupe disparu, force 0/1/2 sur le terminal et EXEC ssh : c'est la
		# seule forme qui ne se fige pas (mesuré ; `setsid --ctty` refuse).
		_dest_tty_exec ssh -t -o BatchMode=no "${opts[@]}" "${CFG[SSH_HOST]}" -- "${sh_l}"
		return $?
	fi
	# Sans python3, on ne sait pas reprendre le premier plan : on n'ouvre que si
	# nos descripteurs sont un terminal, et l'appelant proposera la commande.
	[[ -t 0 && -t 1 ]] || return 3
	ssh -t -o BatchMode=no "${opts[@]}" "${CFG[SSH_HOST]}" -- "${sh_l}"
}

# Reprend le PREMIER PLAN du terminal quand celui-ci appartient à un groupe
# mort, puis exécute la commande donnée. Sans ça, la première lecture du
# terminal arrête le processus (SIGTTIN) et personne ne le relancera : console
# figée, aucune invite, aucune erreur. Mesuré : état « T » permanent, SIGCONT
# inopérant, et `setsid --ctty` refuse (EPERM) — `tcsetpgrp` est le seul recours,
# avec SIGTTOU ignoré le temps de l'appel.
# Le programme tourne sous le même groupe de processus (exec) : aucun
# intermédiaire dont bash aurait à nettoyer l'état du terminal.
# Code de retour 3 : pas de terminal utilisable.
_dest_tty_exec() {
	python3 - "$@" <<'PY'
import os
import signal
import sys

try:
    fd = os.open("/dev/tty", os.O_RDWR)
except OSError:
    sys.exit(3)

pgrp = os.getpgrp()
try:
    fg = os.tcgetpgrp(fd)
except OSError:
    sys.exit(3)

# Le premier plan n'est repris que s'il appartient à un groupe DISPARU : voler
# le terminal au shell de l'utilisateur casserait sa session.
if fg != pgrp and not os.path.exists("/proc/%d" % fg):
    signal.signal(signal.SIGTTOU, signal.SIG_IGN)
    try:
        os.tcsetpgrp(fd, pgrp)
    except OSError:
        pass

for target in (0, 1, 2):
    os.dup2(fd, target)
if fd > 2:
    os.close(fd)

try:
    os.execvp(sys.argv[1], sys.argv[1:])
except OSError:
    sys.exit(4)
PY
}

# La commande exacte à copier-coller : le seul chemin qui marche quand le
# terminal lui-même est perdu (cron, tube, premier plan mort non récupérable).
dest_shell_hint() {
	local path=$1 q
	dest_ssh_opts
	local -a opts=("${DEST_SSH_OPTS[@]}")
	q=${path//\'/\'\\\'\'}
	printf 'ssh -t -o BatchMode=no'
	((${#opts[@]})) && printf ' %q' "${opts[@]}"
	if user_mode_on; then
		printf ' %q -- %q\n' "${CFG[SSH_HOST]}" \
			"sh -c 'cd ${q} && exec \"\${SHELL:-/bin/bash}\" -i'"
		return 0
	fi
	printf ' %q -- %q\n' "${CFG[SSH_HOST]}" \
		"sudo sh -c 'cd ${q} && exec \"\${SHELL:-/bin/bash}\" -i'"
}

# rsync transporte lui-même par ssh : il lui faut la MÊME identité que le
# canal de contrôle (clé, known_hosts), sinon il redemande une empreinte et
# attend une réponse que personne ne donnera.
dest_ssh_cmd() {
	dest_ssh_opts
	printf 'ssh -o BatchMode=yes'
	((${#DEST_SSH_OPTS[@]})) && printf ' %s' "${DEST_SSH_OPTS[@]}"
	printf '\n'
}

# Comme dest_rsh, mais la sortie d'erreur du serveur — le motd de pam_motd, les
# avertissements de connexion — est retenue. Elle n'apparaît que si la commande
# échoue ; c'est l'erreur qui intéresse, pas la bannière.
dest_rsh_quiet() {
	local errf rc=0 line
	DEST_REMOTE_ERR=''
	errf=$(mktemp)
	dest_rsh "$@" 2>"${errf}" || rc=$?
	if ((rc != 0)) && [[ -s ${errf} ]]; then
		# Les assistants du serveur écrivent « [ERROR] libellé<TAB>valeur » : le
		# poste le rend dans la MÊME grille que ses propres lignes, au lieu de
		# recopier une phrase brute au milieu de colonnes alignées. Une ligne
		# sans tabulation (message libre, texte de sudo) passe telle quelle.
		# La dernière est retenue dans DEST_REMOTE_ERR : les appels qui meurent
		# sur ce code la reprennent dans leur message, seule trace possible
		# quand le run s'arrête avant d'avoir un journal.
		while IFS= read -r line; do
			case ${line} in
			'#'* | '') continue ;;
			*) ;;
			esac
			if [[ ${line} =~ ^\[ERROR\]\ ([^[:cntrl:]]*)$'	'(.*)$ ]]; then
				DEST_REMOTE_ERR="${BASH_REMATCH[1]}: ${BASH_REMATCH[2]}"
				log_err_row "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
			else
				printf '%s\n' "${line}" >&2
			fi
		done < <(tail -3 "${errf}")
	fi
	rm -f -- "${errf}"
	return "${rc}"
}

# Le rsync distant. En mode --user il n'y a aucune élévation : le compte ssh
# écrit dans son dépôt avec ses propres droits, et SSH_RSYNC_PATH est ignoré —
# une règle sudoers côté serveur est exactement ce que le mode supprime.
dest_rsync_path() {
	if user_mode_on; then
		printf '%s\n' "rsync"
		return 0
	fi
	printf '%s\n' "${CFG[SSH_RSYNC_PATH]:-sudo rsync}"
}

# Argument de destination pour rsync.
dest_target() {
	local path=$1
	if dest_is_remote; then
		printf '%s:%s\n' "${CFG[SSH_HOST]}" "$(dest_path "${path}")"
	else
		printf '%s\n' "${path}"
	fi
}

# Suppression d'une arborescence de la destination. En transport ssh, c'est le
# serveur qui supprime, en local : un rm par NFS coûte deux allers-retours par
# entrée, et la suppression d'un snapshot est justement le pire cas.
dest_rm_tree() {
	local target=$1
	case ${target} in
	"" | / | /.) die "${EX_FAIL}" "refusing to delete '${target}'" ;;
	*) ;;
	esac
	if dest_is_remote; then
		# Un rm lancé par ssh prendrait l'identité de l'utilisateur, qui ne
		# possède pas les fichiers écrits par le rsync root. L'assistant
		# bsng-rmtree est le seul binaire autorisé en plus de rsync, et il refuse
		# tout chemin hors de la racine de sauvegarde. En mode --user, c'est le
		# même assistant, poussé chez le compte et appelé sans sudo.
		if user_mode_on; then
			dest_helpers_ensure
			dest_rsh_quiet "$(dest_helper_cmd bsng-rmtree "$(dest_path "${target}")")"
			return $?
		fi
		dest_rsh_quiet_q sudo /usr/local/sbin/bsng-rmtree "$(dest_path "${target}")"
		return $?
	fi
	rm_tree "${target}"
}

# Phrase de simulation d'une suppression : ce qui sera VRAIMENT lancé selon le
# transport. Un dépôt ssh ne se supprime pas par un `rm` local — le chemin
# distant n'existe pas sur le poste, et c'est l'assistant du serveur qui efface,
# en root. Afficher « rm -rf /srv/backups/... » laissait croire le contraire.
dest_rm_preview() {
	local target=$1
	if dest_is_remote; then
		if user_mode_on; then
			printf 'on %s: %s' "${CFG[SSH_HOST]}" "$(dest_helper_cmd bsng-rmtree "$(dest_path "${target}")")"
			return 0
		fi
		printf 'on %s: sudo /usr/local/sbin/bsng-rmtree %s' \
			"${CFG[SSH_HOST]}" "$(dest_path "${target}")"
		return 0
	fi
	printf 'rm -rf %s' "${target}"
}

# Taille apparente, mesurée là où l'arborescence vit vraiment.
dest_size_bytes() {
	local path=$1 out
	# Taille APPARENTE dans les deux transports : somme des tailles de fichiers,
	# chaque inode compté une fois dans l'arbre. Avec --link-dest, les blocs
	# partagés entre snapshots sont comptés dans chacun — c'est la définition de
	# « apparente » ; le coût réel du run est ailleurs (données écrites par
	# rsync), et le volume total du dépôt ne se lit pas snapshot par snapshot.
	if dest_is_remote; then
		# `du` sous l'identité SSH ne lit pas les arbres fermés (700/2700) : il
		# rendait la
		# taille des seuls journaux (216 KiB pour un snapshot de 200 Go). Le rsync
		# du serveur, lui, tourne en root et donne « total size is », qui est la
		# somme des tailles de fichiers (apparente).
		out=$(dest_rsh "$(dest_rsync_path) --list-only -r --stats $(printf '%q' "$(dest_path "${path}")")" 2>/dev/null |
			awk '/^total size is/ { gsub(/[^0-9]/, "", $4); print $4; exit }')
	else
		out=$(du -s --apparent-size -B1 -- "${path}" 2>/dev/null | awk 'NF { v = $1 } END { print v }')
	fi
	[[ ${out} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${out}"
}

# Type de FS tel que le voit le SERVEUR. Le montage local décrit NFS ; ce n'est
# pas lui qui reçoit les attributs quand le transport est ssh.
# Mémoïse de `dest_remote_fs_type`.
#
# Une variable ne suffirait pas : les deux appelants l'utilisent en substitution
# de commande (`x=$(dest_remote_fs_type)`), donc dans un SOUS-SHELL, où une
# affectation ne remonte pas. Mesuré sur une sauvegarde ssh : quatre sessions
# pour la même réponse. Le cache vit donc dans un fichier, nommé d'après $$ —
# le PID du shell principal, que les sous-shells héritent.
DEST_FS_TYPE_CACHE_FILE=""
dest_remote_fs_type() {
	if [[ -z ${DEST_FS_TYPE_CACHE_FILE} ]]; then
		DEST_FS_TYPE_CACHE_FILE="${TMPDIR:-/tmp}/backupsystem-fstype.$$"
	fi
	if [[ -s ${DEST_FS_TYPE_CACHE_FILE} ]]; then
		cat -- "${DEST_FS_TYPE_CACHE_FILE}"
		return 0
	fi
	local out
	out=$(dest_rsh_q stat -f -c %T -- "$(dest_path "${DEST_REPO}")" 2>/dev/null) || return 1
	out=$(printf '%s\n' "${out}" | awk 'NF { v = $1 } END { print v }')
	[[ -n ${out} ]] || return 1
	printf '%s\n' "${out}" >"${DEST_FS_TYPE_CACHE_FILE}" 2>/dev/null || true
	printf '%s\n' "${out}"
}

# Vérifie que les deux vues désignent bien la même arborescence, puis que le
# rsync distant existe. Sans cette preuve, on écrirait ailleurs en silence.
# Nombre de fichiers réguliers d'un arbre du snapshot. Par NFS, « find » paie un
# aller-retour par entrée : des heures pour un million de fichiers. En ssh, le
# comptage est fait par le rsync du serveur, sur son disque local, et seule la
# liste traverse le réseau.
dest_count_files() {
	local dir=$1 outfile=$2 n=0
	if dest_is_remote; then
		n=$(dest_rsh "$(dest_rsync_path) --list-only -r $(printf '%q' "$(dest_path "${dir}")")" 2>/dev/null |
			grep -c '^-') || n=0
	else
		n=$(find "${dir}" -type f 2>/dev/null | wc -l) || n=0
	fi
	n=${n//[[:space:]]/}
	[[ ${n} =~ ^[0-9]+$ ]] || n=0
	# écrit dans un fichier : avec un terminal, l'appelant garde la sortie
	# standard pour le spinner, et le comptage reste muet.
	printf '%s\n' "${n}" >"${outfile}"
}

dest_check_transport() {
	if ! dest_is_remote; then
		# Rien à vérifier en local, mais la ligne de contexte doit dire où
		# rsync écrit. La ligne dit ce qui a été DÉCLARÉ, pas ce que le noyau
		# constate : un « mountpoint » dont le volume est absent est refusé
		# plus tôt. Le libellé porte le mode déclaré, la valeur ce qui le
		# caractérise — le point de montage, ici. Pas de doublon avec le chemin
		# du dépôt.
		case $(dest_transport) in
		mountpoint | local) DEST_TRANSPORT_DESC=$(dest_transport_target) ;;
		*) DEST_TRANSPORT_DESC="" ;;
		esac
		return 0
	fi
	need_cmd ssh || die "${EX_CONFIG}" "ssh transport requested but ssh is missing"
	# En ssh il n'y a AUCUNE vue locale : DEST_RAW **est** le chemin du serveur
	# (SSH_PATH). L'ancien contrôle comparait l'inode de la vue locale et celui
	# de la vue distante, avec un jeton écrit d'un côté et relu de l'autre — il
	# ne pouvait plus rien comparer (`stat` local sur un chemin qui n'existe
	# qu'ailleurs) et coûtait un aller-retour ssh par run. Ce qui reste utile,
	# et que ceci fait : vérifier que le serveur voit le chemin.
	local remote
	remote=$(dest_path "${DEST_RAW}")
	local errf err=""
	errf=$(mktemp)
	if ! dest_rsh_q test -e "${remote}" 2>"${errf}"; then
		err=$(ui_one_line "$(<"${errf}")" | cut -c1-240)
		# Une erreur sur la sortie d'erreur = ssh a échoué (clé, known_hosts,
		# réseau, droits). Aucune erreur = le chemin n'existe pas encore, ce qui
		# est l'état normal d'un premier `init` : on laisse faire.
		if [[ -n ${err} ]]; then
			rm -f -- "${errf}"
			die "${EX_CONFIG}" "ssh transport: ${CFG[SSH_HOST]} cannot see ${remote} — ${err}"
		fi
	fi
	rm -f -- "${errf}"
	# Le rsync distant doit exister ET être autorisé en root : sans cette sonde,
	# l'absence de la règle sudoers se découvrait au premier transfert.
	local rver=''
	rver=$(dest_rsh "$(dest_rsync_path)" --version 2>/dev/null |
		awk '/^rsync/{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit }}') || rver=''
	if [[ -z ${rver} ]]; then
		if user_mode_on; then
			die "${EX_CONFIG}" "ssh transport: rsync not found on ${CFG[SSH_HOST]} under the ssh account (it is the only privilege the --user mode needs on the server)"
		fi
		die "${EX_CONFIG}" "ssh transport: \"$(dest_rsync_path)\" not found or not permitted on ${CFG[SSH_HOST]} (sudo NOPASSWD rule?)"
	fi
	# Mode --user : les trois assistants sont poussés chez le compte, à chaque
	# run, empreintes comparées (section 7 du document de conception). Ici pour
	# qu'ils soient en place avant la première ligne qui en parle ; les appels
	# eux-mêmes passent par dest_helpers_ensure, pour les commandes qui ne
	# passent pas par cette sonde (delete, verify).
	dest_helpers_push
	_DEST_HELPERS_READY=1
	# --mkpath (création du chemin distant) demande rsync 3.2.3 : un serveur plus
	# ancien répond à `--version`, passe le doctor, puis casse au premier
	# transfert. Debian 11 et Ubuntu 22.04 sont au-dessus, Debian 10 en dessous.
	# Le plus PETIT des deux doit être la version requise : `sort -V -C` disait
	# l'inverse (3.1.3 puis 3.2.3 est « trié », donc accepté).
	if [[ $(printf '%s\n3.2.3\n' "${rver}" | sort -V | head -1) != "3.2.3" ]]; then
		die "${EX_CONFIG}" "ssh transport: rsync ${rver} on ${CFG[SSH_HOST]} is too old — --mkpath requires 3.2.3 (upgrade it, or use a NFS mount)"
	fi
	# La ligne est rendue par l'appelant, dans le bloc libellé/valeur : un
	# « [INFO] … : … » casserait l'alignement en deux colonnes. Valeur = la CIBLE
	# du transport (l'hôte), le chemin restant sur la ligne « destination ».
	DEST_TRANSPORT_DESC=$(dest_transport_target)
	return 0
}

dest_identity_file() {
	printf '%s/identity.json\n' "${DEST_META}"
}

# Cache du fichier d'identité, pour le transport ssh uniquement : chaque
# lecture coûterait un transfert, et une commande l'interroge plusieurs fois
# (schéma, uuid, hôte, empreinte). En local on lit le fichier directement — il
# est modifiable par un test ou un opérateur entre deux lectures.
_DEST_IDENTITY_CACHE=""

dest_identity_load() {
	if ! dest_is_remote; then
		[[ -f $(dest_identity_file) ]]
		return
	fi
	if [[ -n ${_DEST_IDENTITY_CACHE} && -f ${_DEST_IDENTITY_CACHE} ]]; then
		return 0
	fi
	local tmp rc=0
	tmp=$(mktemp)
	repo_get "${DEST_META}/identity.json" "${tmp}" || rc=$?
	if ((rc != 0)); then
		rm -f -- "${tmp}"
		return 1
	fi
	_DEST_IDENTITY_CACHE=${tmp}
	return 0
}

# Vrai si la destination a été initialisée avec 'backupsystem init'.
# En ssh, l'identité est un fichier DU DÉPÔT : la tester par « -f » interrogeait
# le montage, donc la dernière dépendance au point de montage de tout le
# préflight.
dest_is_initialized() {
	dest_identity_load
}

# Lit « clé » dans un JSON plat (une paire par ligne) : identité du dépôt ou vue
# d'une machine. Même lecture que dest_identity_value, sur un autre fichier.
_json_field() {
	local file=$1 key=$2 value
	[[ -f ${file} ]] || return 1
	value=$(awk -v k="${key}" '
		$0 ~ "^[[:space:]]*\"" k "\"[[:space:]]*:" {
			line = $0
			sub(/^[^:]*:[[:space:]]*/, "", line)
			sub(/,[[:space:]]*$/, "", line)
			gsub(/^"|"$/, "", line)
			print line
			exit
		}' "${file}")
	if [[ -z ${value} && ${key} != "fs_uuid" && ${key} != "device" ]]; then
		return 1
	fi
	printf '%s\n' "${value}"
}

# ---------------------------------------------------------------------------
# Vues par machine
#
# L'identité décrit le DÉPÔT ; la vue décrit ce que CETTE machine voit du
# système de fichiers qui le porte. Un dépôt atteint en ssh (le serveur répond
# /dev/sdb1, avec son UUID) et en NFS (le client répond « serveur:/export », sans
# UUID) n'a pas deux identités mais deux vues — et les comparer entre elles
# refusait la seconde machine alors que rien n'avait changé.
#
# Première visite d'une machine : sa vue est enregistrée, et on le dit. Ensuite
# c'est STRICT : une vue qui change est un refus, sans exception de transport.
# ---------------------------------------------------------------------------

dest_views_dir() {
	printf '%s/views\n' "${DEST_META}"
}

dest_view_file() {
	printf '%s/%s.json\n' "$(dest_views_dir)" "${HOST_SAFE}"
}

_DEST_VIEW_CACHE=""

# Le dossier des vues doit porter le mode du dépôt : un `views/` créé avant ce
# correctif est resté en 2700 (mkdir sous umask 077), et le groupe ne peut pas y
# entrer. Réparation au premier contact, silencieuse et sans effet si c'est déjà
# juste — best-effort : une destination en lecture seule échoue sans bruit.
dest_views_mode_fix() {
	local dir want have
	dir=$(dest_views_dir)
	[[ -d ${dir} && -d ${DEST_META} ]] || return 0
	want=$(stat -c '%a' -- "${DEST_META}" 2>/dev/null) || return 0
	have=$(stat -c '%a' -- "${dir}" 2>/dev/null) || return 0
	[[ ${want} == "${have}" ]] && return 0
	chmod --reference="${DEST_META}" -- "${dir}" 2>/dev/null || true
}

dest_view_load() {
	if ! dest_is_remote; then
		[[ -f $(dest_view_file) ]] || return 1
		dest_views_mode_fix
		return 0
	fi
	if [[ -n ${_DEST_VIEW_CACHE} && -f ${_DEST_VIEW_CACHE} ]]; then
		return 0
	fi
	local tmp rc=0
	tmp=$(mktemp)
	repo_get "$(dest_view_file)" "${tmp}" || rc=$?
	if ((rc != 0)); then
		rm -f -- "${tmp}"
		return 1
	fi
	_DEST_VIEW_CACHE=${tmp}
	return 0
}

# Lit un champ de la vue de cette machine. Rend 1 quand la machine n'a pas encore
# de vue — c'est un état, pas une erreur : l'appelant décide d'enregistrer.
dest_view_value() {
	local key=$1 file
	dest_view_load || return 1
	if dest_is_remote; then
		file=${_DEST_VIEW_CACHE}
	else
		file=$(dest_view_file)
	fi
	_json_field "${file}" "${key}"
}

# Écrit (ou met à jour) la vue de cette machine. Best-effort assumé : une
# commande en lecture seule peut ne pas pouvoir écrire dans le dépôt, et cela ne
# doit pas la faire échouer — la vue sera enregistrée au premier run qui écrit.
dest_write_view() { # $1 kind (mounted|local)
	local kind=${1:-mounted} stage dir
	dest_fs_read "${DEST_RAW}" || return 1
	stage=$(mktemp) || return 1
	cat >"${stage}" <<EOF
{
  "schema": ${BSNG_DEST_SCHEMA},
  "host_label": "$(json_escape "${HOST_SAFE}")",
  "hostname": "$(json_escape "${HOST_RAW}")",
  "transport": "$(json_escape "$(dest_transport)")",
  "fs_uuid": "$(json_escape "${DEST_FS_UUID}")",
  "mountpoint": "$(json_escape "${DEST_FS_MOUNT}")",
  "device": "$(json_escape "${DEST_FS_DEVICE}")",
  "fstype": "$(json_escape "${DEST_FS_TYPE}")",
  "kind": "$(json_escape "${kind}")",
  "updated_utc": "$(now_utc)",
  "tool": "$(json_escape "${BSNG_APP}")",
  "version": "$(json_escape "${BSNG_VERSION}")"
}
EOF
	dir=$(dest_views_dir)
	# `mkdir` prendrait le umask du run (077 en root) : le dossier sortait en 2700
	# alors que le dépôt est en 2750, et le groupe logbkp ne pouvait plus y entrer.
	# On copie le mode du dépôt — sa propriété, son groupe et son setgid — plutôt
	# que de le deviner. Idempotent : refait à chaque écriture.
	if dest_is_remote; then
		dest_rsh_quiet "mkdir -p $(printf '%q' "$(dest_path "${dir}")") && chmod --reference=$(printf '%q' "$(dest_path "${DEST_META}")") $(printf '%q' "$(dest_path "${dir}")")" >/dev/null 2>&1 || true
	else
		if mkdir -p -- "${dir}" 2>/dev/null; then
			chmod --reference="${DEST_META}" -- "${dir}" 2>/dev/null || true
		fi
	fi
	if ! repo_put "${stage}" "$(dest_view_file)" 600; then
		rm -f -- "${stage}"
		return 1
	fi
	rm -f -- "${stage}"
	_DEST_VIEW_CACHE=""
	return 0
}

dest_identity_value() {
	local key=$1 file
	dest_identity_load || return 1
	if dest_is_remote; then
		file=${_DEST_IDENTITY_CACHE}
	else
		file=$(dest_identity_file)
	fi
	[[ -f ${file} ]] || return 1
	local value
	# valeur = tout ce qui suit le premier ':' (les valeurs peuvent contenir
	# elles-mêmes des ':', ex. device NFS "serveur:/export"), puis on retire
	# la virgule finale et les guillemets englobants.
	value=$(awk -v k="${key}" '
		$0 ~ "^[[:space:]]*\"" k "\"[[:space:]]*:" {
			line = $0
			sub(/^[^:]*:[[:space:]]*/, "", line)
			sub(/,[[:space:]]*$/, "", line)
			gsub(/^"|"$/, "", line)
			print line
			exit
		}' "${file}")
	if [[ -z ${value} && ${key} != "fs_uuid" && ${key} != "device" ]]; then
		return 1
	fi
	printf '%s\n' "${value}"
}

# Lit l'empreinte du système de fichiers qui porte un chemin.
# Résultat dans DEST_FS_MOUNT / DEST_FS_UUID / DEST_FS_DEVICE.
DEST_FS_MOUNT=""
DEST_FS_UUID=""
DEST_FS_DEVICE=""
DEST_FS_TYPE=""

# Lit l'empreinte du système de fichiers qui porte `path` : point de montage,
# uuid, périphérique et TYPE. Le type n'est pas décoratif : sans lui, une ligne
# qui annonce « filesystem: /dev/sdb1 on /srv/backups » ne dit pas de quel
# système de fichiers il s'agit, et le mot promet une information qu'elle ne
# donne pas.
# Réveille un automontage (autofs, systemd .automount, /etc/auto.*). Le montage
# n'existe qu'à partir du premier accès : findmnt décrit alors « autofs » avec
# systemd-1 pour source, et le contrôle d'identité refusait un dépôt NFS qui
# existe pourtant. Un stat suffit, et il ne crée rien.
# Dernière ligne d'une sortie multi-lignes. `findmnt -T` imprime CHAQUE montage
# qui contient le chemin : sur un automontage réveillé, deux lignes pour la même
# cible — la porte (autofs, systemd-1) puis l'export posé dessus. La première
# décrit ce qu'on a traversé, la dernière ce qu'on utilise.
_last_line() {
	local out=$1
	printf '%s\n' "${out##*$'\n'}"
}

dest_wake_automount() {
	local p=$1
	[[ -n ${p} ]] || return 0
	stat -L -- "${p}" >/dev/null 2>&1 || true
}

dest_fs_read() {
	local path=$1
	# Mémoïse : la table de montage ne bouge pas pendant un run, et chaque
	# lecture distante est une session ssh. Mesuré sur une sauvegarde système :
	# trois sessions identiques pour la même question.
	if [[ ${DEST_FS_CACHE_PATH:-} == "${path}" && -n ${DEST_FS_MOUNT:-} ]]; then
		# Une réponse « autofs » n'est jamais définitive : c'est une porte qui
		# s'ouvre au premier accès. La mémoïser faisait relire le cache après le
		# réveil — le run ne voyait jamais l'export, et accusait le disque.
		if [[ ${DEST_FS_TYPE} == autofs ]]; then
			# Une porte mémoïsée n'est pas une réponse : on repasse par la sonde
			# complète, qui réveille et relit.
			DEST_FS_CACHE_PATH=""
			dest_fs_read "${path}"
			return $?
		fi
		return 0
	fi
	DEST_FS_MOUNT=""
	DEST_FS_UUID=""
	DEST_FS_DEVICE=""
	DEST_FS_TYPE=""
	if dest_is_remote; then
		# Le dépôt vit sur le disque du SERVEUR : l'interroger localement
		# reviendrait à décrire le montage, donc la dépendance qu'on supprime.
		# findmnt lit /proc/self/mountinfo : aucun privilège particulier.
		local rp out
		rp=$(dest_path "${path}")
		# UNE session pour les quatre champs : ils viennent de la même table de
		# montage du serveur. Quatre appels séparés coûtaient quatre
		# allers-retours — la moitié de l'attente d'un `list` sur un NAS.
		out=$(dest_rsh_quiet "for f in TARGET UUID SOURCE FSTYPE; do findmnt -n -o \"\$f\" -T $(printf '%q' "${rp}") 2>/dev/null || echo; done" 2>/dev/null) || out=""
		{
			IFS= read -r DEST_FS_MOUNT
			IFS= read -r DEST_FS_UUID
			IFS= read -r DEST_FS_DEVICE
			IFS= read -r DEST_FS_TYPE
		} <<<"${out}"
		[[ -n ${DEST_FS_MOUNT} ]] || return 1
		DEST_FS_CACHE_PATH=${path}
		return 0
	fi
	if [[ ! -e ${path} ]]; then
		dest_wake_automount "${path}"
		[[ -e ${path} ]] || return 1
	fi
	local probe
	probe=$(findmnt -n -o TARGET -T "${path}" 2>/dev/null) || return 1
	DEST_FS_MOUNT=$(_last_line "${probe}")
	probe=$(findmnt -n -o UUID -T "${path}" 2>/dev/null) || probe=""
	DEST_FS_UUID=$(_last_line "${probe}")
	probe=$(findmnt -n -o SOURCE -T "${path}" 2>/dev/null) || probe=""
	DEST_FS_DEVICE=$(_last_line "${probe}")
	probe=$(findmnt -n -o FSTYPE -T "${path}" 2>/dev/null) || probe=""
	DEST_FS_TYPE=$(_last_line "${probe}")
	[[ -n ${DEST_FS_MOUNT} ]] || return 1
	# « autofs » n'est pas le système de fichiers du dépôt, c'est la porte. Un
	# accès l'ouvre, mais le montage n'est pas instantané : on réveille puis on
	# relit pendant deux secondes au plus. Une réponse encore autofs au bout du
	# compte est un vrai automontage en panne, et reste une erreur.
	if [[ ${DEST_FS_TYPE} == autofs ]]; then
		dest_wake_automount "${path}"
		local i
		for ((i = 0; i < 10; i++)); do
			sleep 0.2
			DEST_FS_MOUNT=$(findmnt -n -o TARGET -T "${path}" 2>/dev/null) || DEST_FS_MOUNT=""
			DEST_FS_MOUNT=$(_last_line "${DEST_FS_MOUNT}")
			DEST_FS_TYPE=$(findmnt -n -o FSTYPE -T "${path}" 2>/dev/null) || DEST_FS_TYPE=""
			DEST_FS_TYPE=$(_last_line "${DEST_FS_TYPE}")
			[[ ${DEST_FS_TYPE} == autofs ]] || break
		done
		if [[ ${DEST_FS_TYPE} != autofs ]]; then
			DEST_FS_UUID=$(findmnt -n -o UUID -T "${path}" 2>/dev/null) || DEST_FS_UUID=""
			DEST_FS_UUID=$(_last_line "${DEST_FS_UUID}")
			DEST_FS_DEVICE=$(findmnt -n -o SOURCE -T "${path}" 2>/dev/null) || DEST_FS_DEVICE=""
			DEST_FS_DEVICE=$(_last_line "${DEST_FS_DEVICE}")
		fi
	fi
	DEST_FS_CACHE_PATH=${path}
	return 0
}

# Type de système de fichiers qui porte la destination (nfs4, cifs, ext4…).
dest_fs_type() {
	[[ -n ${DEST_RAW:-} ]] || return 1
	# Passe par la sonde complète : elle seule sait qu'un automontage n'est pas
	# une réponse définitive. En lisant findmnt directement, `doctor` annonçait
	# « autofs » comme système de fichiers du dépôt, et le coût des empreintes
	# était calculé sur la porte.
	dest_fs_read "${DEST_RAW}" || return 1
	[[ -n ${DEST_FS_TYPE} ]] || return 1
	printf '%s\n' "${DEST_FS_TYPE}"
}

# Vrai si la destination ne peut pas stocker d'ACL POSIX.
# Mesuré sur un export NFS : setfacl répond EOPNOTSUPP, et rsync sort en code 23
# (« set_acl_file_at: Operation not supported ») après avoir payé un aller-retour
# par fichier. -A n'y protège donc rien : il ne fait que coûter.
dest_ignores_acls() {
	local t
	if dest_is_remote; then
		t=$(dest_remote_fs_type) || return 1
	else
		t=$(dest_fs_type) || return 1
	fi
	case ${t} in
	nfs | nfs4 | cifs | smb3 | smbfs | fuse.sshfs | fuse.rclone* | vfat | exfat) return 0 ;;
	*) ;;
	esac
	return 1
}

# Version NFS négociée (4.2, 4.1, 4.0, 3), vide si la destination n'est pas NFS.
dest_nfs_version() {
	local fs opts
	fs=$(dest_fs_type) || return 1
	case ${fs} in
	nfs | nfs4) ;;
	*) return 1 ;;
	esac
	opts=$(findmnt -n -o OPTIONS -T "${DEST_RAW}" 2>/dev/null) || return 1
	printf '%s\n' "${opts}" | tr ',' '\n' | sed -n 's/^vers=//p' | head -1
}

# Vrai si la destination sait stocker des xattrs.
# NFS : seulement en 4.2 (attributs nommés, RFC 8276), et le serveur doit les
# implémenter — ce qui ne se découvre qu'à l'exécution (code 23, déjà toléré).
# vfat/exfat et la plupart des FUSE : jamais.
# CIFS/SMB n'est pas un dépôt de sauvegarde, et aucun réglage ne le rendra tel.
#
# SMB2/3 ne transporte ni uid, ni gid, ni mode POSIX (MS-SMB2 : un CREATE ne
# porte ces valeurs que via un security descriptor, envoyé par le client avec
# idsfromsid/modefromsid, ou par un chown après coup avec cifsacl). Sans ces
# options, le noyau fait `attrs->ia_valid &= ~(ATTR_UID | ATTR_GID)` et renvoie
# 0 : chown RÉUSSIT sans effet, rsync -a sort en 0, et le dépôt contient de faux
# propriétaires. Avec elles, c'est le propriétaire du processus client (root)
# qui voyage, et Samba autorise ensuite avec l'uid de la SESSION — d'où un
# dossier root:root 755 inscriptible par personne. Dans les deux cas, restaurer
# depuis ce dépôt rendrait un système aux droits faux sans que rien ne parle.
# Le même disque en NFS, ou la même cible via ssh, n'a pas ce défaut.
#   cifs, smb3, smbfs        SMB2 ne transporte pas d'uid/gid, et le serveur
#                            réécrit les modes (mesuré : 0670 relu, 0766 stocké)
#   vfat, exfat, msdos       aucun propriétaire, modes fabriqués depuis les
#   ntfs, ntfs3, fuseblk     options de montage : une restauration rend des
#                            fichiers à tout le monde
#
# Un dépôt doit rendre l'arbre qu'il a pris : sans propriétaires ni modes, ce
# n'est pas une sauvegarde, c'est une copie d'octets. Les formats POSIX
# (ext4, xfs, btrfs, zfs, nfs) sont, eux, acceptés.
# Deux familles, deux traitements — et la différence est mesurable.
#
# SMB : refus inconditionnel. Le client relit ce qu'il a demandé pendant que le
# serveur stocke autre chose (mesuré 0670/0766) : aucune sonde lancée ici ne
# peut distinguer un bon partage d'un mauvais.
#
# FAT, exFAT, NTFS : pas de refus de principe, mais une MESURE. En local, il n'y
# a pas de second point de vue à interroger : ce que `stat` dit EST ce qui est
# stocké. ntfs-3g monté avec `permissions` porte réellement propriétaires et
# modes ; ntfs3 (noyau) et exFAT fabriquent tout depuis uid=/umask= et échouent
# donc à la sonde. C'est elle qui tranche, pas une liste.
dest_fs_refuses_repository() {
	case ${1:-} in
	cifs | smb3 | smbfs) return 0 ;;
	*) ;;
	esac
	return 1
}

# Relation entre la racine autorisée des aides serveur et SSH_PATH.
#
#   same    : identiques — tout est cohérent
#   wide    : la racine autorisée est un PARENT de SSH_PATH. Les aides acceptent
#             le dépôt (leur contrôle est « root ou dessous »), donc tout
#             fonctionne ; seulement elles confinent plus large que nécessaire.
#             Ce n'est pas une panne, c'est une permission plus large à resserrer.
#   narrow  : la racine autorisée est SOUS SSH_PATH. Là, chaque verrou et chaque
#             suppression sont refusés : c'est ce cas qui casse les runs.
#   other   : aucun rapport — refus aussi.
# Un « wide » annoncé comme « every backup will fail » était faux : mesuré sur
# une installation réelle (racine /media/diskusb/data/backup, SSH_PATH
# /media/diskusb/data/backup/ordi), les sauvegardes passaient.
dest_root_relation() {
	local allowed=${1%/} path=${2%/}
	[[ -n ${allowed} && -n ${path} ]] || { printf 'other\n'; return 0; }
	if [[ ${allowed} == "${path}" ]]; then
		printf 'same\n'
	elif [[ ${path} == "${allowed}"/* ]]; then
		printf 'wide\n'
	elif [[ ${allowed} == "${path}"/* ]]; then
		printf 'narrow\n'
	else
		printf 'other\n'
	fi
}

# Systèmes de fichiers pour lesquels il faut MESURER avant d'accepter un dépôt.
dest_fs_needs_probe() {
	case ${1:-} in
	vfat | exfat | msdos | ntfs | ntfs3 | fuseblk) return 0 ;;
	*) ;;
	esac
	return 1
}

# Propriétaires et modes traversent-ils un aller-retour sur CETTE destination ?
# Mesuré, jamais supposé : un chmod et un chown qui « réussissent » sans effet
# sont le défaut par défaut de FAT, d'exFAT et de ntfs3. 0670 ET 1234:1234
# parce qu'aucun umask ni uid par défaut ne les produit.
dest_metadata_roundtrip() {
	local path=${1:-} out=''
	[[ -n ${path} ]] || return 1
	if dest_is_remote; then
		local qp
		printf -v qp '%q' "$(dest_path "${path}")"
		out=$(dest_rsh "p=${qp}; : >\"\$p\" 2>/dev/null && chmod 0670 \"\$p\" && chown 1234:1234 \"\$p\" 2>/dev/null; stat -c '%a %u:%g' \"\$p\" 2>/dev/null; rm -f \"\$p\"" 2>/dev/null) || out=''
	else
		out=''
		if : >"${path}" 2>/dev/null; then
			chmod 0670 "${path}" 2>/dev/null || :
			chown 1234:1234 "${path}" 2>/dev/null || :
			out=$(stat -c '%a %u:%g' "${path}" 2>/dev/null) || out=''
			rm -f -- "${path}" 2>/dev/null || :
		fi
	fi
	out=$(printf '%s\n' "${out}" | awk 'NF { print $1, $2 }' | tail -1)
	# Le propriétaire ne se teste que si on peut changer d'identité : hors root,
	# chown échoue partout et la sonde refuserait un système de fichiers sain.
	# Un run de sauvegarde tourne en root ; les tests, non.
	if ((EUID == 0)); then
		[[ ${out} == "670 1234:1234" ]]
		return
	fi
	[[ ${out} == 670* ]]
}

# Type de système de fichiers d'un chemin quelconque (destination, cible de
# restauration). dest_fs_type ne connaît que DEST_RAW.
dest_fs_type_of() {
	local p=${1:-} t=''
	[[ -n ${p} ]] || return 1
	t=$(findmnt -n -o FSTYPE -T "${p}" 2>/dev/null) || return 1
	[[ -n ${t} ]] || return 1
	printf '%s\n' "${t}"
}

dest_supports_xattrs() {
	local fs vers
	if dest_is_remote; then
		fs=$(dest_remote_fs_type) || return 1
		case ${fs} in
		vfat | exfat | fuse.sshfs | fuse.rclone*) return 1 ;;
		*) ;;
		esac
		return 0
	fi
	fs=$(dest_fs_type) || return 0
	case ${fs} in
	nfs | nfs4)
		vers=$(dest_nfs_version) || return 1
		case ${vers} in
		4.2*) return 0 ;;
		*) ;;
		esac
		return 1
		;;
	vfat | exfat | msdos | ntfs | ntfs3 | fuseblk | cifs | smb3 | smbfs | fuse.sshfs | fuse.rclone*) return 1 ;;
	*) ;;
	esac
	return 0
}

# Vrai si la destination est posée sur le système de fichiers racine.
dest_is_on_root_fs() {
	dest_fs_read "${DEST_RAW}" || return 1
	[[ ${DEST_FS_MOUNT} == "/" ]]
}

# Empreinte enregistrée dans identity.json.
# Résultat dans ID_FS_UUID / ID_FS_MOUNT / ID_FS_DEVICE.
#
# Le champ `kind` de l'identité n'est pas relu : il recopiait le transport
# (`DEST_TRANSPORT=local` → `kind=local`), et un lecteur y voyait « même disque
# que / ». La relation au disque système se mesure sur les systèmes de fichiers,
# dans doctor, et ne se déduit pas d'une déclaration.
ID_FS_UUID=""
ID_FS_MOUNT=""
ID_FS_DEVICE=""
dest_identity_fs() {
	ID_FS_UUID=$(dest_identity_value fs_uuid) || ID_FS_UUID=""
	ID_FS_MOUNT=$(dest_identity_value mountpoint) || ID_FS_MOUNT=""
	ID_FS_DEVICE=$(dest_identity_value device) || ID_FS_DEVICE=""
	return 0
}

# Compare l'empreinte enregistrée à celle du moment. Le contrôle porte sur le
# système de fichiers, pas sur le chemin : un montage absent, un disque
# remplacé ou un init fait hors montage sont détectés ici.
dest_verify_fs() {
	# En transport ssh, l'empreinte enregistrée a été relevée SUR LE SERVEUR à
	# l'init (dest_fs_read interroge le serveur, pas le montage local) : la
	# comparer est donc légitime, et c'est la seule chose qui détecte un montage
	# disparu chez le serveur, un disque remplacé, ou un dépôt qui a basculé sur
	# le système de fichiers du serveur. L'ancien `return 0` laissait ce cas
	# passer : mesuré, identité OLD-UUID contre serveur qui répond NEW-UUID, et
	# le run continuait en 0. Il n'existe aucun autre contrôle (dest_check_transport
	# ne compare pas d'inode) — le commentaire qui l'affirmait était faux.
	local rec_uuid="" rec_mount="" rec_dev=""
	if ! dest_fs_read "${DEST_RAW}"; then
		die "${EX_PREFLIGHT}" "destination unreachable: ${DEST_RAW} (mount missing?)."
	fi

	# Ce qu'on compare est la vue de CETTE machine, jamais celle du créateur du
	# dépôt : en ssh on lit le disque DU SERVEUR (/dev/sdb1, avec son UUID), en
	# NFS on lit un export (sans UUID). Deux transports, deux points de vue sur
	# le même dépôt — les comparer entre eux refusait la seconde machine.
	if dest_view_value fs_uuid >/dev/null 2>&1; then
		rec_uuid=$(dest_view_value fs_uuid) || rec_uuid=""
		rec_mount=$(dest_view_value mountpoint) || rec_mount=""
		rec_dev=$(dest_view_value device) || rec_dev=""
	elif dest_identity_fs && [[ $(dest_identity_value hostname 2>/dev/null || true) == "${HOST_RAW}" ]]; then
		# Dépôt d'avant les vues : son empreinte EST celle de cette machine.
		# Migration : on la recopie telle quelle, sans rien réécrire dans
		# identity.json (un binaire 2.3.x doit continuer à lire ce dépôt).
		rec_uuid=${ID_FS_UUID}
		rec_mount=${ID_FS_MOUNT}
		rec_dev=${ID_FS_DEVICE}
		if ((${OPT_DRY_RUN:-0} == 0)) && dest_write_view mounted 2>/dev/null; then
			log_defer_row INFO "filesystem view" "recorded for '${HOST_SAFE}' (migrated from the repository identity)"
		fi
	else
		# Première visite de cette machine sur ce dépôt : on enregistre sa vue et
		# on le dit. Ensuite, ce sera strict — une vue qui change est un refus.
		local vkind="mounted"
		[[ $(dest_transport) == local ]] && vkind="local"
		if ((${OPT_DRY_RUN:-0} == 0)) && dest_write_view "${vkind}" 2>/dev/null; then
			log_defer_warn "filesystem view" "first run from '${HOST_SAFE}' on this repository: its view is recorded (${DEST_FS_TYPE} ${DEST_FS_DEVICE}); later runs compare against it"
		else
			log_warn_row "filesystem view" "first run from '${HOST_SAFE}', and its view could not be recorded (read-only destination?): not checked this run"
		fi
		return 0
	fi
	if [[ -n ${rec_uuid} ]]; then
		if [[ -z ${DEST_FS_UUID} ]]; then
				# Un UUID qui DISPARAÎT n'est pas un disque qui change quand l'export
				# est le même : c'est la vue qui change (montage local au moment de
				# l'init, export réseau aujourd'hui, automontage entre les deux). Sur un
				# partage réseau, le device désigne le dépôt sans ambiguïté.
				if dest_is_network_fs "${DEST_FS_TYPE}" && [[ ${rec_dev} == "${DEST_FS_DEVICE}" ]]; then
					log_warn_row "filesystem" "${DEST_FS_TYPE} ${DEST_FS_DEVICE} no longer reports a UUID (identity was recorded with ${rec_uuid}); same export, continuing — 'init --reinit' refreshes the identity"
					return 0
				fi
			die "${EX_PREFLIGHT}" "the filesystem of ${DEST_RAW} no longer provides a UUID (${DEST_FS_DEVICE}): the expected destination cannot be found. If the move was intentional: 'backupsystem init --reinit'."
		fi
		if [[ ${rec_uuid} != "${DEST_FS_UUID}" ]]; then
			die "${EX_PREFLIGHT}" "wrong filesystem for ${DEST_RAW}: expected uuid ${rec_uuid}, found ${DEST_FS_UUID} on ${DEST_FS_DEVICE}. Missing mount or different disk. If the move was intentional: 'backupsystem init --reinit'."
		fi
		log_debug "filesystem verified: uuid ${DEST_FS_UUID} (${DEST_FS_DEVICE})"
		return 0
	fi

	# Certains systèmes de fichiers (tmpfs, NFS/CIFS sans UUID, exFAT) n'ont
	# pas d'UUID : on compare alors le device et le point de montage.
	if [[ -n ${rec_dev} && ${rec_dev} != "${DEST_FS_DEVICE}" ]]; then
		die "${EX_PREFLIGHT}" "wrong filesystem for ${DEST_RAW}: expected ${rec_dev}, found ${DEST_FS_DEVICE}."
	fi
	if ! dest_mount_view_ok "${rec_dev}" "${rec_mount}" "${DEST_FS_MOUNT}" "${DEST_FS_TYPE}"; then
		die "${EX_PREFLIGHT}" "wrong mount point for ${DEST_RAW}: expected ${rec_mount}, found ${DEST_FS_MOUNT}. Mount missing? (a local filesystem must be mounted where it was recorded; a network export may be mounted anywhere on each client.)"
	fi
	log_debug "filesystem verified (no uuid): ${DEST_FS_DEVICE} on ${DEST_FS_MOUNT}"
	return 0
}

# Le point de montage fait-il partie de l'identité du dépôt ? Sur un système de
# fichiers local, oui : c'est un disque, et le retrouver monté ailleurs veut dire
# qu'on regarde autre chose. Sur un export réseau, NON : /mnt/nas chez l'un et
# /media/NAS chez l'autre désignent le même export, et le chemin local est un
# détail de client. Le confondre interdisait à deux machines de partager un dépôt
# NFS — cas mesuré, « wrong mount point … expected /mnt/nas, found /media/NAS ».
# Un système de fichiers réseau : son identité tient au device (l'export), pas à
# un UUID de superbloc que le client ne voit pas toujours.
dest_is_network_fs() {
	case ${1:-} in
	nfs | nfs4 | cifs | smb3 | smbfs) return 0 ;;
	*) return 1 ;;
	esac
}
dest_mount_view_ok() { # $1 device enregistré, $2 montage enregistré, $3 montage courant, $4 type
	local rec_dev=$1 rec_mount=$2 cur_mount=$3 cur_type=${4:-}
	[[ -z ${rec_mount} || ${rec_mount} == "${cur_mount}" ]] && return 0
	case ${cur_type} in
	nfs | nfs4 | cifs | smb3 | smbfs) return 0 ;;
	*) : ;;
	esac
	return 1
}

# Vérifie que le snapshot est bien arrivé sur le dépôt. Un dépôt qui disparaît en
# cours de transfert (NAS démonté, export retiré) laisse rsync sortir en 23, ce
# qui ressemble à un succès avec avertissements alors que le dossier est creux :
# mieux vaut un échec net, qui n'écrit pas de manifeste et ne devient pas
# « dernier snapshot ».
dest_assert_written() {
	local dir=$1 fam=${2:-}
	# Contrôle d'EXISTENCE seulement. Reprouver l'empreinte du disque demande le
	# contexte chargé (DEST_RAW, transport) : c'est cmd_backup qui le fait, juste
	# avant, là où il est garanti. Mélanger les deux rendait la fonction
	# inutilisable en test unitaire (cas 21) et brouillait son contrat.
	if [[ -n ${DEST_RAW:-} ]]; then
		dest_verify_fs
	fi
	if dest_is_remote; then
		# en ssh c'est le dépôt qui répond, pas le montage : la question est
		# « le serveur voit-il le snapshot ? », et la réponse vient du transport.
		repo_dir_exists "$(repo_rel "${dir}")" ||
			die "${EX_BACKUP}" "the repository did not receive the snapshot: $(dest_path "${dir}") (server unreachable or permissions?)"
	else
		[[ -d ${dir} ]] ||
			die "${EX_BACKUP}" "the repository disappeared during the backup: ${dir} (mount lost?)"
	fi
	# Le dossier du snapshot ne suffit pas : un montage perdu puis recréé laisse
	# un dossier VIDE, et le run signait « success · 0 file » avec les fichiers
	# transférés à côté (mesuré : arbre remplacé par un dossier vide en cours de
	# route). Le transfert doit avoir laissé l'arbre de CETTE famille.
	[[ -n ${fam} ]] || return 0
	# On ne conclut à l'absence que si les DEUX vues sont d'accord. Interroger le
	# seul dépôt (rsync --list-only) se trompe quand le serveur est simulé sur le
	# disque local (cas 29) ; interroger le seul montage se trompe en vrai ssh.
	# Le contrôle d'empreinte, lui, a déjà dit que la destination est la bonne.
	# Un seul témoin fiable : l'arbre doit exister là où rsync l'a écrit. Le
	# montage local ne le voit pas en vrai ssh, mais le cas 29 simule un serveur
	# sur le disque local — et son faux rsync écrivait NADA, ce qui reproduisait
	# exactement le défaut qu'on répare. Le fixture a été corrigé : il crée
	# l'arbre comme le ferait rsync.
	local present=0
	[[ -d ${dir}/${fam} ]] && present=1
	((present)) || { repo_dir_exists "$(repo_rel "${dir}/${fam}")" && present=1; }
	((present)) ||
		die "${EX_BACKUP}" "the ${fam} tree is missing from the new snapshot: $(dest_path "${dir}/${fam}") — the transfer wrote elsewhere (mount lost, replaced disk?). The snapshot is not signed."
	return 0
}

# Le mode « mountpoint » est une promesse faite à l'utilisateur, pas un détail
# d'implémentation : sans contrôle, une NFS absente laisse écrire dans le
# répertoire vide qui reste sur le disque racine. Le dépôt paraîtrait sain, il
# serait sur le mauvais disque — et c'est exactement le scénario qu'on veut
# rendre impossible.
# Point de montage qui CONTIENT un chemin donné (le plus proche ancêtre
# existant s'il n'existe pas encore).
#
# `mountpoint -q <chemin>` exigeait que la destination SOIT le point de montage :
# /media/NAS/backup était refusé quand le volume est /media/NAS et que le dépôt
# vit dans un sous-dossier — cas banal, et sans autre issue que de déclarer le
# transport « local », ce qui abandonnait la garantie.
_dest_mount_of() { # -> "<point de montage> <source>"
	local p=$1 line
	while [[ -n ${p} && ! -e ${p} ]]; do
		p=$(dirname -- "${p}")
	done
	[[ -n ${p} ]] || return 1
	line=$(findmnt -no TARGET,SOURCE,UUID --target "${p}" 2>/dev/null) || return 1
	line=$(_last_line "${line}")
	[[ -n ${line} ]] || return 1
	printf '%s\n' "${line}"
}

# Verdict du mode « mountpoint », partagé par le préflight et par doctor : une
# seule règle, donc un seul avis. Renvoie 0 si un volume est monté à la
# destination ou au-dessus ET que ce n'est pas le disque du système, 1 sinon,
# 2 si la table de montage est illisible. Renseigne DEST_MOUNT_*.
DEST_MOUNT_TARGET=""
DEST_MOUNT_FSTYPE=""
DEST_MOUNT_SAME_ROOT=0
dest_on_mounted_volume() {
	local path=${1:-${DEST_RAW}}
	DEST_MOUNT_TARGET="" DEST_MOUNT_FSTYPE="" DEST_MOUNT_SAME_ROOT=0
	[[ $(dest_transport) == "mountpoint" ]] || return 0
	[[ -n ${path} && ${path} != "/" ]] || {
		DEST_MOUNT_SAME_ROOT=1
		return 1
	}
	local line target source uuid root_line root_source root_uuid
	if ! line=$(_dest_mount_of "${path}"); then
		return 2
	fi
	# Les trois colonnes sont lues ici : `source` n'est pas héritée de l'appelant.
	# Elle l'était par accident (portée dynamique), donc tout appelant qui ne
	# l'avait pas — doctor, notamment — cassait sous `set -u` sur
	# « ${source} : unbound variable ».
	read -r target source uuid <<<"${line}"
	DEST_MOUNT_TARGET=${target}
	# Dernière ligne, comme partout : sur un automontage réveillé, findmnt décrit
	# la porte puis l'export posé dessus.
	DEST_MOUNT_FSTYPE=$(findmnt -no FSTYPE --target "${target}" 2>/dev/null) || DEST_MOUNT_FSTYPE=""
	DEST_MOUNT_FSTYPE=$(_last_line "${DEST_MOUNT_FSTYPE}")
	# Un volume est monté au-dessus : reste à vérifier que ce n'est pas le même
	# disque que la racine. /home en sous-volume btrfs est un « point de
	# montage » — et pourtant le MÊME système de fichiers, avec une source
	# écrite différemment (« /dev/mapper/root[/@home] »). C'est donc l'UUID qui
	# tranche, et la source seulement quand il n'y en a pas (tmpfs, réseau).
	# Même forme de sortie que pour la destination (TARGET,SOURCE,UUID) : une
	# seule lecture, un seul format à connaître.
	root_line=$(findmnt -no TARGET,SOURCE,UUID --target / 2>/dev/null) || root_line=""
	read -r _ root_source root_uuid <<<"${root_line}"
	if [[ ${target} == "/" ]]; then
		DEST_MOUNT_SAME_ROOT=1
	elif [[ -n ${uuid} && -n ${root_uuid} ]]; then
		[[ ${uuid} == "${root_uuid}" ]] && DEST_MOUNT_SAME_ROOT=1
	elif [[ -n ${source} && ${source} == "${root_source}" ]]; then
		DEST_MOUNT_SAME_ROOT=1
	fi
	((DEST_MOUNT_SAME_ROOT != 0)) && return 1
	return 0
}

dest_expect_mounted() {
	local path=${1:-${DEST_RAW}}
	local rc=0
	dest_on_mounted_volume "${path}" || rc=$?
	((rc == 0)) && return 0
	if ((rc == 2)); then
		die "${EX_PREFLIGHT}" "cannot read the mount table for ${path} (findmnt failed): cannot check that a volume is mounted (DEST_TRANSPORT=mountpoint)."
	fi
	if [[ -z ${path} || ${path} == "/" ]]; then
		die "${EX_PREFLIGHT}" "the root is not a destination: choose a mounted volume (DEST_TRANSPORT=mountpoint), or set DEST_TRANSPORT to local to back up onto the system disk."
	fi
	die "${EX_PREFLIGHT}" "no volume is mounted at ${path} or above it: the destination is on the same filesystem as / (DEST_TRANSPORT=mountpoint). Mount the volume, or set DEST_TRANSPORT to local if it is a local disk."
}

dest_verify_identity() {
	dest_expect_mounted
	if ! dest_is_initialized; then
		# Le conseil doit être suivable : en transport ssh, le chemin n'existe
		# pas ici, et « init --destination <chemin distant> » enverrait
		# chercher un répertoire local qui n'a aucune raison d'exister.
		if dest_is_remote; then
			die "${EX_PREFLIGHT}" "destination not initialized on ${CFG[SSH_HOST]}: $(dest_path "${DEST_RAW}")/identity.json is missing. Run 'backupsystem init' (no --destination needed: SSH_PATH names the server side), or point SSH_PATH at the existing repository."
		fi
		die "${EX_PREFLIGHT}" "destination not initialized: ${DEST_RAW}. Run 'backupsystem init --destination ${DEST_RAW}'."
	fi
	local schema uuid host
	schema=$(dest_identity_value schema) || schema=""
	uuid=$(dest_identity_value uuid) || uuid=""
	host=$(dest_identity_value hostname) || host=""
	if [[ ${schema} != "${BSNG_DEST_SCHEMA}" ]]; then
		die "${EX_PREFLIGHT}" "incompatible destination: schema ${schema:-missing}, expected ${BSNG_DEST_SCHEMA}. Run 'backupsystem init --reinit' again."
	fi
	if [[ -z ${uuid} ]]; then
		die "${EX_PREFLIGHT}" "destination identity unreadable (${DEST_META}/identity.json)."
	fi
	# Une machine qui a déjà sa vue dans ce dépôt y est chez elle : l'identité a
	# été écrite par une autre machine, et c'est normal (chaque hôte a son
	# sous-arbre). L'avertissement ne vaut que pour la PREMIÈRE visite.
	local view_known=0
	dest_view_value host_label >/dev/null 2>&1 && view_known=1
	# Différé : le contrôle tourne avant le bandeau de démarrage, et il tourne
	# deux fois (préflight puis run). Une seule ligne, sous le titre.
	if [[ -n ${host} && ${host} != "${HOST_RAW}" && -z ${_DEST_HOST_WARNED:-} ]]; then
		_DEST_HOST_WARNED=1
		# Une machine qui a déjà sa vue ici y est chez elle (chaque hôte a son
		# sous-arbre) : l'information reste, le niveau redescend.
		if ((view_known)); then
			log_defer_row INFO "host" "the destination was initialized by '${host}', current host '${HOST_RAW}'."
		else
			log_defer_warn "host" "the destination was initialized by '${host}', current host '${HOST_RAW}'."
		fi
	fi
	# La marque du dépôt, dans les deux sens : un dépôt --user n'est écrit que
	# par son compte, et un dépôt système ne s'ouvre pas en --user (lib/user.sh).
	if user_mode_on; then
		user_mark_check "${DEST_META}"
	else
		user_mark_assert_system
	fi
	# L'étiquette nomme le dépôt : si elle a changé, l'outil ne travaille plus dans
	# le même répertoire, et le dire est la seule façon d'éviter un dépôt neuf créé
	# en silence à côté de l'ancien.
	local label root
	label=$(dest_identity_value host_label) || label=""
	# L'identité est celle de la DESTINATION, pas du dépôt : deux étiquettes y
	# cohabitent légitimement (deux racines de données, un même disque). On nomme
	# donc l'écart sans refuser — sinon la seconde configuration serait impossible,
	# et un refus ferait chercher une panne là où il n'y a qu'un choix.
	if [[ -n ${label} && ${label} != "${HOST_SAFE}" && -z ${_DEST_LABEL_WARNED:-} ]]; then
		_DEST_LABEL_WARNED=1
		local level=WARN
		((view_known)) && level=INFO
		log_defer_row "${level}" "host label" "this destination was initialized under the label '${label}'; this run uses '${HOST_SAFE}', so it works in ${DEST_RAW}/${HOST_SAFE}. Set HOST_LABEL=\"${label}\" to reach the other repository."
	fi
	# Une racine de données différente, c'est une AUTRE famille data : deux racines
	# dans un même dépôt rendraient 'latest' ambigu.
	dest_identity_fs
	dest_verify_fs
	return 0
}

# Écrit (ou met à jour) l'identité. Conserve l'uuid existant.
# $1 répertoire .backupsystem, $2 kind (mounted|local), $3 force (0/1)
dest_write_identity() {
	local dir=$1 kind=$2 force=${3:-0}
	local identity=${dir}/identity.json
	# Écrit en local puis déposé : en ssh, « mkdir » et « > » interrogeraient le
	# montage pour un fichier qui appartient au dépôt.
	[[ -n ${dir} ]] || die "${EX_CONFIG}" "empty identity directory"

	local uuid created
	uuid=""
	if [[ -f ${identity} ]]; then
		uuid=$(dest_identity_value uuid) || uuid=""
	fi
	if [[ -z ${uuid} ]]; then
		uuid=$(cat /proc/sys/kernel/random/uuid)
	fi
	created=$(now_utc)
	if [[ -f ${identity} ]]; then
		created=$(dest_identity_value created_utc) || created=$(now_utc)
	fi

	dest_fs_read "${DEST_RAW}" || true
	local stage
	stage=$(mktemp) || die "${EX_CONFIG}" "cannot create temporary file: ${identity}"
	cat >"${stage}" <<EOF
{
  "schema": ${BSNG_DEST_SCHEMA},
  "uuid": "$(json_escape "${uuid}")",
  "hostname": "$(json_escape "${HOST_RAW}")",
  "host_label": "$(json_escape "${HOST_SAFE}")",
  "created_utc": "$(json_escape "${created}")",
  "fs_uuid": "$(json_escape "${DEST_FS_UUID}")",
  "mountpoint": "$(json_escape "${DEST_FS_MOUNT}")",
  "device": "$(json_escape "${DEST_FS_DEVICE}")",
  "kind": "$(json_escape "${kind}")",
  "mode": "$(user_mode_on && printf user || printf system)",
  "owner_uid": "$(id -u)",
  "tool": "$(json_escape "${BSNG_APP}")",
  "version": "$(json_escape "${BSNG_VERSION}")"
}
EOF
	# Dépôt du fichier par la primitive : copie locale ou rsync root côté serveur.
	# Le cache de lecture est invalidé au passage, sinon la valeur écrite resterait
	# invisible jusqu'à la fin du processus.
	repo_put "${stage}" "${identity}" 600 || {
		rm -f -- "${stage}"
		die "${EX_PREFLIGHT}" "identity not written: $(dest_path "${identity}")"
	}
	rm -f -- "${stage}"
	_DEST_IDENTITY_CACHE=""
	# Le mode est posé par repo_put, et par lui seul : 640 root:<groupe des
	# journaux> quand ce groupe est configuré, 600 sinon. Ce `chmod 600` local le
	# DÉGRADAIT en 600 root — un membre du groupe pouvait traverser
	# `.backupsystem/` sans pouvoir lire l'identité, alors que le fichier voisin
	# `manifest.env` était lisible. Il ne s'exécutait pas en ssh (le chemin
	# n'existe pas ici), d'où deux modes pour le même fichier selon le transport.
	if ((force != 0)); then
		log_info_row "identity updated" "${identity}"
	else
		log_info_row "identity created" "${identity}"
		log_info_row "identity uuid" "${uuid}"
	fi
	# Trois lignes plutôt qu'une phrase à parenthèses : le type+le périphérique,
	# le point de montage, l'UUID — chacun dans la colonne des valeurs.
	ui_kv "filesystem" "${DEST_FS_TYPE:-?} on ${DEST_FS_DEVICE:-?}"
	ui_kv "mounted on" "${DEST_FS_MOUNT:-?}"
	ui_kv "filesystem uuid" "${DEST_FS_UUID:-none}"
	return 0
}

# Ancien nom conservé pour la compatibilité interne.
dest_init_identity() {
	dest_write_identity "$@"
}

# Verrou exclusif non bloquant sur le dépôt. Échoue proprement si occupé.
# PIDs de la chaîne d'ancêtres (sudo → bash → …) : ils font partie de CE run et
# ne doivent pas être pris pour une exécution concurrente.
# PID parent, lu dans /proc/<pid>/status. Surtout pas dans « stat » : le nom
# du processus y est entre parenthèses et peut contenir des espaces
# (« (Web Content) », « (irq/9-acpi) »), ce qui décale tous les champs — $4
# n'est alors pas le ppid mais l'état (« I », « S »…).
# Table pid → ppid de tous les processus visibles, construite en UNE passe.
# L'ancienne version lançait un « awk » par niveau de parenté : avec ~600
# processus et des chaînes de plusieurs niveaux, ce seul balayage coûtait
# ~4 s par run (mesuré), alors qu'il ne sert qu'à détecter un run concurrent.
# Un « awk » sur /proc/*/status les lit tous d'un coup.
declare -gA _PPID_MAP=()

_load_ppid_map() {
	_PPID_MAP=()
	local f line pid ppid
	# Lecture en bash pur, fichier par fichier : ~26 ms pour ~400 processus.
	# Un « awk » unique serait aussi rapide mais sort en code 2 dès qu'un
	# processus disparaît entre le glob et l'ouverture — donc sous charge, quand
	# les tests tournent en parallèle — et la table serait tronquée en silence,
	# ou le piège ERR réveillé (constaté : cas 11 en échec).
	for f in /proc/[0-9]*/status; do
		[[ -r ${f} ]] || continue
		ppid=""
		while IFS= read -r line; do
			case ${line} in
			PPid:*)
				ppid=${line#PPid:}
				ppid=${ppid//[[:space:]]/}
				break
				;;
				*) ;;
			esac
		# « 2>/dev/null » AVANT la redirection d'entrée : si le fichier a
		# disparu depuis le test -r, le message part au néant au lieu de
		# polluer la sortie en mode --quiet.
		done 2>/dev/null <"${f}" || continue
		[[ -n ${ppid} ]] || continue
		pid=${f#/proc/}
		_PPID_MAP[${pid%/status}]=${ppid}
	done
}

_ppid_of() {
	local pid=$1 v
	# Cas courant : la table a été chargée par _dest_other_runs.
	if [[ -n ${_PPID_MAP[${pid}]:-} ]]; then
		printf '%s\n' "${_PPID_MAP[${pid}]}"
		return 0
	fi
	# Repli : processus apparu (ou disparu) depuis le chargement.
	v=$(awk '/^PPid:/{ print $2; exit }' "/proc/${pid}/status" 2>/dev/null) || return 1
	[[ ${v} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${v}"
}

_dest_ancestors() {
	# BASHPID, pas $$ : dans une substitution de commande, $$ reste le pid du
	# shell parent et le processus courant se prendrait pour un intrus.
	local -i p=${BASHPID:-$$}
	local out=""
	while ((p > 1)); do
		out+=" ${p}"
		p=$(_ppid_of "${p}") || break
		[[ ${p} =~ ^[0-9]+$ ]] || break
	done
	printf '%s' "${out}"
}

# Autres exécutions vivantes de l'outil, hors de notre propre chaîne. Un flock
# se contourne en supprimant le fichier de verrou (le premier run garde le sien
# sur l'inode disparu, le second en crée un neuf) ; /proc, non.
_dest_other_runs() {
	local ancestors pid cmd conf
	_load_ppid_map
	ancestors=$(_dest_ancestors)
	# Un sous-shell de CE run (spinner, substitution de commande) porte le même
	# argv que le processus principal : il serait pris pour une exécution
	# concurrente. On remonte donc la chaîne de parents de chaque candidat.
	# On ne compare qu'à configuration égale : deux dépôts différents peuvent se
	# sauvegarder en parallèle sans se gêner, et les tests lancent plusieurs
	# exécutions simultanées avec chacun leur fichier de configuration.
	conf=${OPT_CONFIG:-${BSNG_CONFIG_FILE:-}}
	[[ -n ${conf} ]] || return 0
	for pid in /proc/[0-9]*; do
		pid=${pid#/proc/}
		[[ ${ancestors} == *" ${pid} "* ]] && continue
		# sous-shell de CE run (spinner, substitution) : notre pid figure dans sa
		# chaîne de parents. Un run concurrent, lancé depuis un autre shell, non.
		local -i q=${pid} guard=0
		while ((q > 1 && guard++ < 64)); do
			[[ ${q} == "$$" ]] && break
			q=$(_ppid_of "${q}") || q=0
			[[ ${q} =~ ^[0-9]+$ ]] || q=0
		done
		[[ ${q} == "$$" ]] && continue
		# un processus peut disparaître entre l'énumération et la lecture : le
		# message d'échec de la redirection sortait sur stderr et polluait --quiet
		[[ -r /proc/${pid}/cmdline ]] || continue
		local -a argv=()
		mapfile -d '' -t argv 2>/dev/null <"/proc/${pid}/cmdline" || continue
		((${#argv[@]} > 0)) || continue
		# Le fichier de configuration se compare ARGUMENT PAR ARGUMENT : une
		# sous-chaîne suffisait, et « /etc/bsng.conf » matchait
		# « /etc/bsng.conf.bak » ou un chemin de sauvegarde qui contenait le même
		# texte — deux runs indépendants se refusaient mutuellement.
		local -i match=0
		local arg
		for arg in "${argv[@]}"; do
			case ${arg} in
			"${conf}" | "--config=${conf}")
				match=1
				break
				;;
				*) ;;
			esac
		done
		((match)) || continue
		cmd=$(printf '%s ' "${argv[@]}")
		# un seul motif : « backup -- » est déjà couvert par « backup »
		case ${cmd} in
		*" backup"*) printf '%s ' "${pid}" ;;
		*) ;;
		esac
	done
}

# Verrou du dépôt : deux mécanismes, une seule règle — un run à la fois.
#
#   local / mountpoint : flock sur ${DEST_META}/lock. Le noyau le relâche à la
#     mort du processus, donc aucun reste n'est possible et rien n'est à
#     reprendre.
#   ssh : un RÉPERTOIRE créé par le serveur (bsng-lock, mkdir atomique) — un
#     flock ne survit pas à un ssh court. Un répertoire, lui, ne se relâche pas
#     tout seul : sa reprise est une décision, pas une déduction.
# Vrai quand le verrou a été repris après preuve de la mort de son détenteur :
# les processus qui portent encore la configuration sont alors ses orphelins,
# pas des concurrents.
_DEST_LOCK_RECLAIMED=0
LIC_PID=""
LIC_HOST=""
LIC_STARTED=""

_dest_lock_holder_fields() {
	local holder=$1
	LIC_PID=$(printf '%s\n' "${holder}" | sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p')
	LIC_HOST=$(printf '%s\n' "${holder}" | sed -n 's/.*host=\([^ ]*\).*/\1/p')
	LIC_STARTED=$(printf '%s\n' "${holder}" | sed -n 's/.*started=\(.*\)/\1/p')
}

# Le seul cas où l'on peut AFFIRMER que le détenteur est mort : il tournait sur
# cette machine et son pid n'existe plus. Toute autre situation est une
# croyance, et c'est à l'utilisateur de la trancher avec --break-lock.
_dest_lock_proven_stale() {
	[[ ${LIC_HOST} == "${HOST_RAW}" && -n ${LIC_PID} ]] || return 1
	kill -0 "${LIC_PID}" 2>/dev/null && return 1
	return 0
}

# Le message doit dire quand le drapeau sert, sinon il ne sert à rien.
_dest_lock_refuse() {
	local details=$1
	die "${EX_LOCKED}" "another backup is already running (${details}): nothing was modified. If this lock is leftover — run killed by a hard shutdown, machine rebooted, backup abandoned — retry with --break-lock. That flag releases the lock and nothing else: no snapshot is touched."
}

_dest_lock_stamp() {
	printf 'pid=%s host=%s started=%s\n' "$$" "${HOST_RAW}" "$(now_utc)"
}

_dest_lock_local() {
	local lockfile=${DEST_META}/lock
	mkdir -p -- "${DEST_META}"
	# « >> » et non « > » : une redirection qui tronque effacerait le pid et
	# l'hôte du détenteur AVANT même de tenter le flock, et le message n'aurait
	# plus rien à nommer (le verrou, lui, tiendrait toujours).
	# Le même nom porte deux formes selon le transport : un RÉPERTOIRE posé par
	# l'assistant `bsng-lock` (accès ssh), un FICHIER tenu par flock (accès par
	# montage). Une redirection sur un répertoire échouerait avec un message qui
	# ne dit rien du verrou : on nomme le cas.
	if [[ -d ${lockfile} ]]; then
		# Forme répertoire : c'est un run ssh qui la tient. Elle survit à son
		# processus, donc on ne peut pas la déclarer morte — seul --break-lock la
		# retire, et il la retire pour de bon.
		if ((${OPT_BREAK_LOCK:-0} != 0)); then
			rm -rf -- "${lockfile}" 2>/dev/null || true
			log_warn_row "lock" "held through ssh (directory form) — force-released (--break-lock)"
		else
			die "${EX_LOCKED}" "a backup holds this repository through ssh (lock directory $(dest_path "${lockfile}")): nothing was modified. If that run is finished — killed, machine shut down — retry with --break-lock."
		fi
	fi
	exec 9>>"${lockfile}"
	if flock -n 9; then
		_dest_lock_stamp >"${lockfile}"
		return 0
	fi
	local holder=''
	holder=$(cat -- "${lockfile}" 2>/dev/null) || holder=''
	_dest_lock_holder_fields "${holder}"

	# Détenteur VIVANT sur cette machine : le casser ouvre la porte à deux
	# writers sur le même dépôt (latest, --link-dest, manifestes). Il faut donc
	# une confirmation qui ne s'obtient pas par accident : le drapeau deux fois.
	local held_live=0
	if [[ -n ${LIC_PID} ]] && kill -0 "${LIC_PID}" 2>/dev/null; then
		held_live=1
	fi

	if ((${OPT_BREAK_LOCK:-0} == 0)) && _dest_lock_proven_stale; then
		# Deux colonnes : la reprise est une décision du run, pas une phrase au
		# fil de la sortie — elle se lit à côté des autres lignes de contexte.
		log_warn_row "stale lock" "pid ${LIC_PID} gone — taking over"
		_DEST_LOCK_RECLAIMED=1
	elif ((${OPT_BREAK_LOCK:-0} == 0)); then
		_dest_lock_refuse "${lockfile}, ${holder:-unknown holder}"
	elif ((held_live)) && ((${OPT_BREAK_LOCK:-0} < 2)); then
		die "${EX_LOCKED}" "the lockholder (pid ${LIC_PID}) is STILL RUNNING on this machine: a second writer would corrupt the repository. Pass --break-lock twice to force it, and only if you know that process is not writing."
	else
		log_warn_row "lock" "lock force-released (--break-lock${held_live:+ ×2 on a LIVE holder}): ${holder:-unknown holder}"
	fi

	exec 9>&-
	rm -f -- "${lockfile}" 2>/dev/null || true
	exec 9>>"${lockfile}"
	if ! flock -n 9; then
		die "${EX_LOCKED}" "cannot take the lock again on ${lockfile} (another run took it in the meantime)."
	fi
	_dest_lock_stamp >"${lockfile}"
}

_dest_lock_remote_owner() {
	local tmp
	tmp=$(mktemp)
	_dest_lock_stamp >"${tmp}"
	repo_put "${tmp}" "${DEST_META}/lock/owner" 600 || {
		rm -f -- "${tmp}"
		return 1
	}
	rm -f -- "${tmp}"
}

_dest_lock_remote() {
	local rc=0 holder=''
	repo_lock_take || rc=$?
	if ((rc == 0)); then
		_dest_lock_remote_owner || log_warn_row "lock" "lock acquired, holder record not written"
		return 0
	fi
	if ((rc != 3)); then
		# La raison que le serveur a donnée est reprise ici : sous --quiet elle
		# n'est jamais affichée, et ce run meurt avant d'avoir un journal.
		local why=''
		[[ -z ${DEST_REMOTE_ERR} ]] || why=": ${DEST_REMOTE_ERR}"
		die "${EX_PREFLIGHT}" "remote lock failed (code ${rc}) on $(dest_path "${DEST_META}/lock")${why}"
	fi

	holder=$(repo_lock_owner) || holder=''
	_dest_lock_holder_fields "${holder}"

	if ((${OPT_BREAK_LOCK:-0} == 0)) && _dest_lock_proven_stale; then
		# « on this machine » : le pid est prouvé mort ICI, pas sur le serveur —
		# sur un partage, le détenteur peut être une autre machine.
		log_warn_row "stale lock" "pid ${LIC_PID} gone on this machine — taking over"
		_DEST_LOCK_RECLAIMED=1
	elif ((${OPT_BREAK_LOCK:-0} == 0)); then
		local details='unknown holder'
		if [[ -n ${LIC_HOST} ]]; then
			details="host ${LIC_HOST}"
			[[ -n ${LIC_PID} ]] && details+=", pid ${LIC_PID}"
			[[ -n ${LIC_STARTED} ]] && details+=", since ${LIC_STARTED}"
		fi
		_dest_lock_refuse "${details}"
	else
		log_warn_row "lock" "lock force-released (--break-lock): ${holder:-unknown holder}"
		_DEST_LOCK_RECLAIMED=1
	fi

	repo_lock_drop || die "${EX_LOCKED}" "cannot release the lock: $(dest_path "${DEST_META}/lock")"
	repo_lock_take || die "${EX_LOCKED}" "lock taken over in the meantime by another run: $(dest_path "${DEST_META}/lock")"
	_dest_lock_remote_owner || log_warn_row "lock" "lock acquired, holder record not written"
}

dest_lock() {
	if dest_is_remote; then
		_dest_lock_remote
	else
		_dest_lock_local
	fi
	# Le verrou est acquis, mais si le fichier a été supprimé puis recréé, un
	# autre run peut vivre sans le savoir : /proc est la seule vérité — et
	# seulement pour les runs de CETTE machine, ce que celui-ci est toujours.
	#
	# Exception : quand le verrou vient d'être REPRIS après preuve de la mort de
	# son détenteur, les processus qui portent encore la configuration sont ses
	# sous-shells orphelins (ils héritent de l'argv du run disparu) et meurent
	# avec lui. Les compter comme concurrents refusait le run suivant pendant
	# plusieurs secondes, avec un pid qui n'était celui d'aucune sauvegarde.
	if ((_DEST_LOCK_RECLAIMED == 0)); then
		local others
		others=$(_dest_other_runs)
		if [[ -n ${others} ]]; then
			die "${EX_LOCKED}" "another backup is already running (pid ${others% }). Stop it before starting another one."
		fi
	fi
	# Le verrou nous appartient maintenant : un échec ultérieur peut le relâcher
	# sans risquer d'effacer les métadonnées d'un autre.
	BSNG_LOCK_HELD=1
}
dest_unlock() {
	if ((BSNG_LOCK_HELD != 0)); then
		if dest_is_remote; then
			# Le répertoire du verrou appartient au serveur : c'est l'assistant de
			# suppression déjà autorisé qui l'enlève, pas un rm lancé par ssh.
			repo_lock_drop 2>/dev/null || true
		fi
		# Le contenu du fichier n'est PAS effacé : ce n'est pas lui qui dit que le
		# verrou est libre (c'est flock), et l'effacer retirait la seule trace du
		# détenteur. Un run tué alors qu'un enfant tient encore le descripteur
		# hérité laissait un verrou « tenu, détenteur inconnu » — impossible à
		# prouver périmé, donc le run suivant était refusé en 8 sans recours.
	fi
	BSNG_LOCK_HELD=0
	exec 9>&- 2>/dev/null || true
}

# Envoie un fichier local à sa place sur le dépôt. Local : copie par le
# montage. ssh : le rsync du serveur (root), qui pose propriétaire, groupe et
# droits comme pour un transfert. Non nul si le fichier n'est pas arrivé.
_deliver_file() {
	local src=$1 dst=$2
	[[ -f ${src} && ${src} != "${dst}" ]] || return 0
	local mode=600
	if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
		mode=640
	fi
	if dest_is_remote; then
		local -a args=(-a "--chmod=F${mode}")
		if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
			args+=(--chown=":${CFG[LOG_GROUP]}")
		fi
		# La sortie d'erreur du canal ssh (le motd du serveur, les bannières de
		# connexion) est retenue : elle n'a rien à faire sur la console d'une
		# sauvegarde réussie. Elle n'apparaît que si la copie échoue.
		local errf rc=0
		errf=$(mktemp)
		rsync "${args[@]}" --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
			-- "${src}" "${CFG[SSH_HOST]}:$(dest_path "${dst}")" 2>"${errf}" || rc=$?
		if ((rc != 0)); then
			# les lignes de bannière (motd) commencent par « # »
			grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 >&2 || true
			rm -f -- "${errf}"
			return "${rc}"
		fi
		rm -f -- "${errf}"
		return 0
	fi
	cp -f -- "${src}" "${dst}" || return 1
	if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
		log_share "${dst}"
	fi
	return 0
}

dest_mount_target() {
	local path=$1 target
	target=$(findmnt -n -o TARGET -T "${path}" 2>/dev/null) || return 1
	[[ -n ${target} ]] || return 1
	# `findmnt -T` imprime CHAQUE montage qui contient le chemin : sur un
	# automontage réveillé, la porte (autofs) puis l'export posé dessus. C'est la
	# dernière qui décrit le dépôt — et une seule valeur, sinon la ligne
	# « transport » du bilan déborde sur une deuxième ligne sans étiquette.
	_last_line "${target}"
}

dest_free_bytes() {
	local path=$1 bytes
	if dest_is_remote; then
		# l'espace qui compte est celui du SERVEUR : c'est son disque qui reçoit
		# les données, pas celui du poste.
		bytes=$(dest_rsh_quiet_q df -P -B1 -- "$(dest_path "${path}")" 2>/dev/null |
			awk 'NR==2 { print $4 }') || return 1
		[[ ${bytes} =~ ^[0-9]+$ ]] || return 1
		printf '%s\n' "${bytes}"
		return 0
	fi
	bytes=$(df -P -B1 -- "${path}" 2>/dev/null | awk 'NR==2 { print $4 }') || return 1
	[[ ${bytes} =~ ^[0-9]+$ ]] || return 1
	printf '%s\n' "${bytes}"
}

dest_check_space() {
	local min_spec=${CFG[MIN_FREE]:-auto}
	local -i required=0
	if [[ ${min_spec} == "auto" ]]; then
		required=$((10 * 1024 * 1024 * 1024))
	else
		required=$(parse_bytes "${min_spec}") || die "${EX_CONFIG}" "invalid MIN_FREE: ${min_spec}"
	fi
	local free
	free=$(dest_free_bytes "${DEST_RAW}") || die "${EX_PREFLIGHT}" "cannot read free space on ${DEST_RAW}."
	if ((free < required)); then
		die "${EX_PREFLIGHT}" "insufficient free space on ${DEST_RAW}: $(fmt_bytes "${free}") < $(fmt_bytes "${required}") required."
	fi
	log_debug_row "free space" "$(fmt_bytes "${free}") (minimum $(fmt_bytes "${required}"))"
	return 0
}

# Avertit (sans bloquer) si la destination partage le disque de la source.
dest_warn_same_device() {
	local src=$1 dest_dev src_dev
	dest_dev=$(stat -c '%d' -- "${DEST_RAW}" 2>/dev/null) || return 0
	src_dev=$(stat -c '%d' -- "${src}" 2>/dev/null) || return 0
	if [[ ${dest_dev} == "${src_dev}" ]]; then
		# Deux colonnes, comme le reste du run : le fait dans la première, ce
		# qui est en jeu dans la seconde. Une phrase longue au milieu d'un bloc
		# aligné se lisait comme une remarque tombée là.
		log_warn_row "same disk as source" \
			"${src} and ${DEST_RAW} — that is a copy, not a backup"
	fi
	return 0
}

# Refuse les configurations qui se copieraient elles-mêmes.
#
# Une destination POSÉE DANS la source n'est pas refusée : `dest_self_exclusion`
# l'écarte du transfert, avec un motif ancré sur la racine — c'est déjà ce qui
# laissait passer la racine « / », et il n'y a pas de raison de traiter un home
# autrement qu'un système. Restent deux cas impossibles : la destination EST la
# source (aucun motif ne peut l'écarter, le rsync se recopierait à l'infini et
# le motif serait vide), et la source est dans la destination.
dest_check_overlap() {
	local src=$1
	if [[ ${src} == "/" ]]; then
		return 0
	fi
	if [[ ${DEST_RAW%/} == "${src%/}" ]]; then
		die "${EX_PREFLIGHT}" "destination and source are the same directory (${DEST_RAW}): refusal (recursion)."
	fi
	if [[ ${src} == "${DEST_RAW}/"* ]]; then
		die "${EX_PREFLIGHT}" "source ${src} is inside destination ${DEST_RAW}: refusal."
	fi
	return 0
}

# Motif qui écarte la destination d'un transfert dont la racine est $1.
#
# C'est le verrou, pas la politesse : `dest_check_overlap` refuse une
# configuration qui se copie elle-même, mais il laisse passer la racine « / »
# (une sauvegarde système EST censée voir la destination, et l'écarter). Ce
# motif est ANCRÉ sur la racine du transfert — `/rel/` pour une racine
# ordinaire, le chemin absolu quand la racine est « / » — parce qu'un motif qui
# contient une barre oblique se juge depuis la racine du transfert, jamais depuis
# le système de fichiers : `--exclude=/home/alice/backup` ne correspond à rien
# quand la racine est `/home/alice`.
#
# Rien n'est imprimé quand la destination est hors de la racine.
dest_self_exclusion() {
	local src=${1%/} rel
	[[ -n ${src} ]] || src=/
	[[ -n ${DEST_RAW} ]] || return 0
	if [[ ${src} == "/" ]]; then
		printf '%s\n' "${DEST_RAW%/}"
		return 0
	fi
	[[ ${DEST_RAW} == "${src}/"* ]] || return 0
	rel=${DEST_RAW#"${src}"/}
	[[ -n ${rel} ]] || return 0
	printf '/%s/\n' "${rel%/}"
}

# Vérifie qu'une source existe et est un dossier.
source_validate() {
	local src=$1
	if [[ ! -d ${src} ]]; then
		die "${EX_PREFLIGHT}" "source directory missing: ${src}. Nothing was deleted or moved."
	fi
	dest_check_overlap "${src}"
	return 0
}
# Préflight complet pour une sauvegarde.
dest_preflight() {
	local -a parts=()
	local part
	read -r -a parts <<<"${OPT_PARTS:-system data}"

	dest_verify_identity

	# l'inscriptibilité du chemin local ne dit rien du serveur : en ssh le
	# premier dépôt échouerait de toute façon, avec le message du serveur.
	if ! dest_is_remote && [[ ! -w ${DEST_RAW} ]]; then
		die "${EX_PREFLIGHT}" "destination not writable: ${DEST_RAW}"
	fi

	# Le disque qui reçoit les données, dit UNE fois et après le titre du run.
	# `dest_verify_fs` le sait aussi mais se tait : il est appelé deux fois.
	# Le TYPE est nommé : « server filesystem: /dev/sdb1 » promettait le système
	# de fichiers et ne donnait qu'un périphérique.
	if dest_is_remote && dest_fs_read "${DEST_RAW}"; then
		log_debug_row "server filesystem" "${DEST_FS_TYPE:-unknown type} on ${DEST_FS_DEVICE} (mounted on ${DEST_FS_MOUNT})"
	fi
	# Refus explicite plutôt que dépôt trompeur : voir dest_fs_refuses_repository.
	# Contrôlé à CHAQUE run, pas seulement à l'init — un montage peut changer
	# après coup (l'utilisateur remplace son NFS par un SMB).
	local _fs=''
	if dest_is_remote; then
		_fs=$(dest_remote_fs_type 2>/dev/null) || _fs=""
	else
		_fs=$(dest_fs_type 2>/dev/null) || _fs=""
	fi
	if dest_fs_refuses_repository "${_fs}"; then
		# Refus inconditionnel, et seulement pour SMB. Mesuré sur Samba AVEC
		# modefromsid : le client relit 670 (le mode du security descriptor qu'il
		# a envoyé) et le serveur stocke 766 (force create mode) — sans
		# vfs objects = acl_xattr, il n'a nulle part où ranger ce SD. C'est PIRE
		# qu'un refus : aucune sonde lancée ici ne voit l'écart.
		die "${EX_PREFLIGHT}" "destination refused: ${_fs} stores no owners and the server rewrites the modes (measured: the client reads 0670 where the server stores 0766). A system tree would lose /etc/shadow's 0600 root:root, setuid bits and ACLs; a data tree would give back world-readable keys. Use --transport ssh (rsync then runs on the server), a NFS mount, or 'archive --output' on the share."
	fi

	# FAT, exFAT, NTFS : pas de refus de principe — une mesure. En local comme en
	# ssh, ce que `stat` répond EST ce qui est stocké (il n'y a pas de second
	# point de vue qui puisse mentir) : ntfs-3g monté avec `permissions` porte
	# propriétaires et modes, ntfs3 et exFAT les fabriquent depuis uid=/umask=.
	if dest_fs_needs_probe "${_fs}"; then
		if ! dest_metadata_roundtrip "${DEST_RAW}/.bsng-meta-probe.$$"; then
			die "${EX_PREFLIGHT}" "destination refused: ${_fs} does not keep owners and modes here (measured: a file set to 0670 and chowned to 1234:1234 does not read back that way). A restored tree would belong to whoever mounts the disk, with wrong permissions. Mount it with 'permissions' (ntfs-3g), or use a POSIX filesystem (ext4, xfs, btrfs, zfs), or 'archive --output'."
		fi
		log_warn_row "filesystem" "repository on ${_fs}: owners and modes survive (measured), but extended attributes, capabilities and ACLs do not — no -X, no setcap on restore."
	fi

	dest_check_space
	for part in "${parts[@]}"; do
		case ${part} in
		system)
			local sys_src
			sys_src=$(system_source)
			source_validate "${sys_src}"
			dest_warn_same_device "${sys_src}"
			if [[ ! -f ${CFG[EXCLUDE_SYSTEM]} ]]; then
				die "${EX_PREFLIGHT}" "exclusion list missing: ${CFG[EXCLUDE_SYSTEM]} (a system backup without exclusions is refused)."
			fi
			;;
		data)
			local -a srcs=()
			mapfile -t srcs < <(config_sources)
			local src other
			for src in "${srcs[@]}"; do
				source_validate "${src}"
				dest_warn_same_device "${src}"
				for other in "${srcs[@]}"; do
					if [[ ${src} != "${other}" && ${other} == "${src}/"* ]]; then
						log_warn_row "sources" "nested sources: '${src}' contains '${other}' (redundant storage)."
					fi
				done
			done
			;;
		*) die "${EX_USAGE}" "unknown family: ${part} (expected: system, data)" ;;
		esac
	done
	return 0
}
