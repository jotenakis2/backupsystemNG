#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# cmd_server — préparer le SERVEUR des sauvegardes depuis le poste client.
#
# Le transport ssh a besoin de trois assistants sur le serveur (bsng-verify,
# bsng-rmtree, bsng-lock) pour trois raisons précises :
#
#   bsng-verify   les empreintes se calculent sur le disque du serveur, sinon
#                 16 Gio traversent le réseau à chaque vérification ;
#   bsng-rmtree   supprimer un snapshot sans repasser par NFS ;
#   bsng-lock     prendre le verrou côté serveur, sans shell root.
#
# Ils ne peuvent pas s'installer tout seuls : les déposer exige root, et le
# sudoers du serveur n'autorise QUE des binaires déjà installés. C'est le
# problème de l'œuf et de la poule — d'où cette commande, qui fait tout sauf
# taper le mot de passe.
#
#   backupsystem server-setup             décrit ce qui serait fait
#   backupsystem server-setup --apply     installe (mot de passe sudo demandé)
#   backupsystem server-setup --apply --force
#                                         réinstalle même si les trois
#                                         répondent — seule façon de remplacer
#                                         un helper dépassé, une présence ne
#                                         disant rien de sa version

_CS_FILES=(prepare-nas.sh bsng-verify.sh bsng-rmtree.sh bsng-lock.sh)

# Répertoire qui porte les quatre fichiers, côté client.
_cs_share_dir() {
	local d
	# BSNG_SHARE_DIR désigne .../share/backupsystemNG/templates : le nas est à côté.
	local base=${BSNG_SHARE_DIR:-}
	base=${base%/templates}
	for d in "${base}/nas" "${SHARE_DIR:-}/nas" "${BSNG_ROOT:-}/share/nas"; do
		[[ -n ${d} && ${d} != /nas ]] || continue
		[[ -f ${d}/prepare-nas.sh ]] || continue
		printf '%s\n' "${d}"
		return 0
	done
	return 1
}

# Le nom du binaire que l'on teste à distance, par assistant.
_cs_check() { # $1=nom ; 0 = à jour, 2 = présent mais dépassé, 1 = absent
	local name=$1 path
	case ${name} in
	verify) path=/usr/local/sbin/bsng-verify ;;
	rmtree) path=/usr/local/sbin/bsng-rmtree ;;
	lock) path=/usr/local/sbin/bsng-lock ;;
	*) return 1 ;;
	esac
	# `sudo -n -l <cmd>` : 0 quand la règle existe ET ne demande pas de mot de
	# passe. Lancer l'assistant lui-même ne dit rien — bsng-rmtree refuse un
	# chemin vide (code 2), ce qui ressemblerait à une absence.
	dest_rsh sudo -n -l "${path}" >/dev/null 2>&1 || return 1
	# La règle ne dit rien du CONTENU : un assistant installé il y a deux mois
	# répond comme le neuf, et « nothing to do » laissait une version dépassée en
	# place (constaté : l'assistant d'empreintes ne savait pas rendre le volume
	# couvert). On compare donc les empreintes, et on réinstalle si elles diffèrent.
	# Le fichier local ne porte pas le même nom que la commande : la commande est
	# `bsng-verify`, le fichier livré `bsng-verify.sh`.
	local src="${_CS_SRC_DIR:-}/bsng-${name}.sh" lsum rsum tmp
	[[ -f ${src} ]] || return 0
	lsum=$(sha256sum -- "${src}" 2>/dev/null | awk '{print $1}') || lsum=""
	# La copie installée est en 0700 root : `sha256sum` sous l'identité ssh
	# répond « permission non accordée », et on conclurait à tort que tout va
	# bien. On la rapatrie donc par le seul privilège autorisé (`sudo rsync`) et
	# on compare les empreintes ici.
	tmp=$(mktemp) || return 0
	if ! rsync -a --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "${path}")" "${tmp}" 2>/dev/null; then
		rm -f -- "${tmp}"
		return 0
	fi
	rsum=$(sha256sum -- "${tmp}" 2>/dev/null | awk '{print $1}') || rsum=""
	rm -f -- "${tmp}"
	[[ -n ${lsum} && -n ${rsum} ]] || return 0
	[[ ${lsum} == "${rsum}" ]] || return 2
	# La RACINE fait partie de l'état installé : /etc/bsng-rmtree.root décide du
	# confinement des trois aides. Un SSH_PATH déplacé, ou le fichier effacé,
	# laissait des binaires identiques — donc « nothing to do » — alors que le
	# verrou et chaque suppression échouaient ensuite en code 4.
	local rroot
	rroot=$(dest_rsh cat /etc/bsng-rmtree.root 2>/dev/null) || rroot=""
	rroot=${rroot//$'\r'/}
	# `-n` : sans lui, deux chaînes vides (SSH_PATH vide dans un fichier édité à
	# la main, /etc/bsng-rmtree.root effacé) se comparent égales, et la commande
	# de réparation répond « nothing to do » alors que tout échouera ensuite.
	[[ -n ${rroot} && ${rroot%/} == "${CFG[SSH_PATH]%/}" ]] || return 2
	return 0
}

# Nom de groupe acceptable, avant de le faire passer par sudo sur DEUX
# machines : une valeur de configuration n'est pas une commande.
_cs_group_name_ok() {
	[[ $1 =~ ^[a-z_][a-z0-9_-]{0,30}$ ]]
}

# Le groupe existe-t-il ici, puis là-bas ? Constaté des deux côtés : c'est le
# rsync root du SERVEUR qui pose le groupe sur les fichiers du dépôt, et un nom
# inconnu y échoue en silence (« Unknown --groupmap name on receiver », code 0).
# Un groupe absent du poste, lui, fait refuser la configuration (3) — donc
# `server-setup` est le seul endroit d'où l'on peut encore le créer.
_cs_group_local() { getent group "$1" >/dev/null 2>&1; }
_cs_group_remote() { dest_rsh getent group "$1" >/dev/null 2>&1; }

# Dépose les quatre fichiers sur le serveur, puis vérifie ce qui est arrivé.
# Séparé de l'orchestration pour rester lisible : l'envoi, le contrôle du poids
# et le message forment une étape, pas trois paragraphes au milieu du plan.
_cs_send_helpers() { # $1=répertoire des fichiers $2=archive distante
	# 1. déposer l'archive : tar côté client, cat côté serveur, aucune écriture root.
	# L'archive est d'abord écrite dans un fichier local : un tube ne se pèse pas,
	# et sans poids connu la copie ne peut pas être vérifiée. Le transfert passe
	# par dest_rsh_stdin — `-n` (le ssh des commandes ordinaires) jette l'entrée
	# standard, donc `cat >` recevait un fichier vide, et tar échouait à
	# l'extraction en accusant gzip.
	local rc=0 tgz local_size remote_size
	tgz=$(mktemp) || die "${EX_PREFLIGHT}" "cannot create a local temporary file."
	tar -C "${dir}" -czf "${tgz}" "${_CS_FILES[@]}" ||
		die "${EX_PREFLIGHT}" "cannot build the helper archive from ${dir}."
	local_size=$(stat -c %s -- "${tgz}" 2>/dev/null) || local_size=0
	# La sortie d'erreur est retenue : la bannière de pam_motd sort là, et c'est
	# justement le moment où l'on demande un mot de passe.
	dest_rsh_stdin "cat > ${remote_tgz}" <"${tgz}" 2>/dev/null || rc=$?
	rm -f -- "${tgz}"
	if ((rc != 0)); then
		die "${EX_PREFLIGHT}" "could not send the helpers to ${CFG[SSH_HOST]} (code ${rc})."
	fi
	# Comparaison des tailles : c'est le seul contrôle qui attrape une archive
	# tronquée (elle existe, elle est juste incomplète). Une taille illisible
	# n'est pas une preuve de troncature : on le note et on continue.
	remote_size=$(dest_rsh "wc -c < ${remote_tgz}" 2>/dev/null | tr -d ' ')
	if [[ ${remote_size} =~ ^[0-9]+$ ]]; then
		if ((remote_size != local_size)); then
			die "${EX_PREFLIGHT}" \
				"incomplete transfer to ${CFG[SSH_HOST]}: ${remote_size} of ${local_size} bytes arrived at ${remote_tgz}."
		fi
	else
		log_debug_row "transfer size" "unreadable on ${CFG[SSH_HOST]} — continuing"
	fi
	log_info "helpers sent to ${CFG[SSH_HOST]}:${remote_tgz} ($(fmt_bytes "${local_size}"))"
	return 0
}

cmd_server_setup() {
	# Chargement TOLÉRANT : la configuration peut nommer un groupe qui n'existe
	# pas encore, et c'est précisément ce que cette commande vient créer. La
	# validation stricte reprend après la création, sur un fichier inchangé.
	ctx_load soft
	if [[ $(dest_transport) != ssh ]]; then
		die "${EX_USAGE}" "server-setup only applies to the ssh transport (DEST_TRANSPORT=ssh)."
	fi
	if ((OPT_DRY_RUN != 0 && OPT_APPLY != 0)); then
		die "${EX_USAGE}" "--apply and --dry-run contradict each other: choose one."
	fi
	if ! have_cmd ssh; then
		die "${EX_PREFLIGHT}" "ssh command missing: nothing could be installed."
	fi
	local dir
	if ! dir=$(_cs_share_dir); then
		die "${EX_PREFLIGHT}" "prepare-nas.sh not found (looked in ${SHARE_DIR:-?}/nas, ${BSNG_SHARE_DIR:-?}/nas, ${BSNG_ROOT:-?}/share/nas)."
	fi

	# Le groupe des journaux se crée des DEUX côtés : sur le poste pour que la
	# configuration soit valide et que les journaux y soient lisibles, sur le
	# serveur pour que son rsync puisse le poser sur les fichiers du dépôt.
	local log_group=${CFG[LOG_GROUP]:-}
	local -a group_work=()
	if [[ -n ${log_group} ]]; then
		if ! _cs_group_name_ok "${log_group}"; then
			die "${EX_CONFIG}" "LOG_GROUP is not a valid group name: ${log_group}"
		fi
		_cs_group_local "${log_group}" || group_work+=(local)
		_cs_group_remote "${log_group}" || group_work+=(server)
	fi

	# Répertoire des assistants locaux : `_cs_check` compare son contenu à la
	# copie installée sur le serveur.
	_CS_SRC_DIR=${dir}
	local missing=() outdated=() name rc=0
	for name in verify rmtree lock; do
		rc=0
		_cs_check "${name}" || rc=$?
		case ${rc} in
		0) ;;
		2) outdated+=("${name}") ;;
		*) missing+=("${name}") ;;
		esac
	done
	# --force : réinstaller même quand les trois répondent. Une présence ne dit
	# pas la VERSION — un helper installé il y a deux mois répond exactement
	# comme le neuf, et rien ne signalait qu'il était dépassé.
	if ((OPT_FORCE != 0)); then
		missing=(verify rmtree lock)
		outdated=()
	fi

	if ((${#missing[@]} == 0 && ${#outdated[@]} == 0 && ${#group_work[@]} == 0)); then
		if [[ -n ${log_group} ]]; then
			log_info "nothing to do: the three helpers and the log group ${log_group} are already in place on ${CFG[SSH_HOST]}"
		else
			log_info "nothing to do: bsng-verify, bsng-rmtree and bsng-lock are already installed on ${CFG[SSH_HOST]}"
		fi
		return 0
	fi
	if ((${#missing[@]} > 0)); then
		if ((OPT_FORCE != 0)); then
			log_info "reinstalling on ${CFG[SSH_HOST]} (--force): ${missing[*]}"
		else
			log_info "missing on ${CFG[SSH_HOST]}: ${missing[*]}"
		fi
		log_info "files: ${_CS_FILES[*]} (from ${dir})"
	fi
	if ((${#outdated[@]} > 0)); then
		log_info "outdated on ${CFG[SSH_HOST]}: ${outdated[*]} (the installed copy or /etc/bsng-rmtree.root differs; SSH_PATH=${CFG[SSH_PATH]})"
		log_info "files: ${_CS_FILES[*]} (from ${dir})"
	fi
	for name in "${group_work[@]}"; do
		case ${name} in
		local) log_info "log group ${log_group} missing on this machine" ;;
		server) log_info "log group ${log_group} missing on ${CFG[SSH_HOST]}" ;;
		*) ;;
		esac
	done

	# Le transfert ne demande aucun droit : il dépose l'archive dans /tmp.
	local remote_tgz=/tmp/bsng-nas.tgz remote_dir=/tmp/bsng-nas
	# Le groupe voyage avec l'installation : prepare-nas.sh le crée sur le
	# serveur, puisque seule une session root peut le faire là-bas.
	local group_arg=""
	[[ -n ${log_group} ]] && group_arg="BSNG_LOG_GROUP=${log_group} "
	# La racine autorisée des aides serveur est le dépôt tel que le SERVEUR le
	# voit : c'est SSH_PATH, la seule valeur que la configuration connaisse.
	# prepare-nas.sh n'a plus de défaut — sans ce --root, il refuse de tourner.
	local root_arg="" user_arg=""
	printf -v root_arg '%q' "${CFG[SSH_PATH]:-}"
	root_arg="BSNG_RM_ROOT=${root_arg} "
	local ssh_user=${CFG[SSH_HOST]:-}
	ssh_user=${ssh_user%%@*}
	[[ ${ssh_user} == "${CFG[SSH_HOST]:-}" ]] && ssh_user=""
	[[ -n ${ssh_user} ]] && {
		printf -v user_arg '%q' "${ssh_user}"
		user_arg="BSNG_SSH_USER=${user_arg} "
	}
	local install_cmd
	install_cmd="rm -rf ${remote_dir} && mkdir -p ${remote_dir} && tar -xzf ${remote_tgz} -C ${remote_dir} && ${group_arg}${root_arg}${user_arg}bash ${remote_dir}/prepare-nas.sh --apply"

	if ((OPT_DRY_RUN)); then
		for name in "${group_work[@]}"; do
			case ${name} in
			local) ui_dry "create group ${log_group} on this machine (local sudo)" ;;
			server) ui_dry "create group ${log_group} on ${CFG[SSH_HOST]} (server sudo)" ;;
			*) ;;
			esac
		done
		ui_dry "send ${#_CS_FILES[@]} files to ${CFG[SSH_HOST]}:${remote_tgz}"
		ui_dry "then, as root in one shell: ${install_cmd}"
		return 0
	fi

	for name in "${group_work[@]}"; do
		[[ ${name} == local ]] || continue
		log_info "creating group ${log_group} on this machine (local sudo: its password may be asked)"
		sudo groupadd "${log_group}" ||
			die "${EX_PREFLIGHT}" "could not create group ${log_group} on this machine."
		_cs_group_local "${log_group}" ||
			die "${EX_PREFLIGHT}" "group ${log_group} still unknown after 'groupadd'."
		log_info "group ${log_group} created on this machine"
	done
	# La configuration redevient jugeable : le groupe qu'elle réclamait existe.
	config_validate

	log_info "this writes to ${CFG[SSH_HOST]} (root): a sudoers rule for the three helpers, the helpers themselves${log_group:+, and the log group ${log_group}}."
	log_info "it asks for the sudo password on the server ONCE; nothing else changes."
	ui_confirm "Install the server helpers on ${CFG[SSH_HOST]}?" no || die "${EX_CANCELLED}" "cancelled"

	# 1. déposer l'archive sur le serveur (voir _cs_send_helpers).
	local rc=0
	_cs_send_helpers "${dir}" "${remote_tgz}" || rc=$?

	# 2. installer : sudo avec le TERMINAL, sinon le mot de passe n'a nulle part
	#    où être saisi et la commande échoue sans explication.
	#    « sudo sh -c '…' » et pas « sudo <cmd1> && <cmd2> » : sudo ne prend
	#    qu'UNE commande, et prepare-nas.sh refuse de tourner hors de root —
	#    la chaîne entière doit donc s'exécuter dans le même shell root.
	if [[ ! -t 0 ]]; then
		die "${EX_USAGE}" "installing on the server needs a terminal for the sudo password: run 'backupsystem server-setup --apply' from a shell."
	fi
	dest_ssh_opts
	local -a opts=("${DEST_SSH_OPTS[@]}")
	# AUCUN filtre sur la sortie : la demande de mot de passe de sudo
	# (« [sudo] password for <user>: ») n'a pas de retour à la ligne, et un
	# `sed`/`grep` posé derrière ssh la garde dans son tampon — l'invite
	# n'apparaît jamais, et la commande reste figée à attendre une saisie que
	# personne ne voit. Constaté en vrai. La bannière du serveur s'affiche donc
	# aussi : c'est le prix d'une invite visible.
	log_info "the server may print its banner, then asks for the sudo password: type it here."
	# Un SEUL niveau de quoting : install_cmd est déjà protégée mot par mot par
	# `printf %q`, et on la protège une fois de plus pour le shell distant. Des
	# apostrophes manuelles autour d'elle se refermaient sur une apostrophe du
	# chemin (« /srv/a'b ») : le serveur répondait « unexpected EOF » au lieu du
	# refus de prepare-nas.sh.
	local remote_cmd
	printf -v remote_cmd '%q' "${install_cmd}"
	ssh -t -o BatchMode=no "${opts[@]}" "${CFG[SSH_HOST]}" -- "sudo sh -c ${remote_cmd}" || rc=$?
	if ((rc != 0)); then
		die "${EX_PREFLIGHT}" "installation failed on ${CFG[SSH_HOST]} (code ${rc}). The script explains what it refused."
	fi

	# 3. constater, pas supposer : le sudoers doit maintenant répondre SANS mot
	#    de passe, sinon les sauvegardes échoueront la nuit, sans personne.
	for name in verify rmtree lock; do
		if _cs_check "${name}"; then
			log_info "${name}: installed and usable without a password"
		else
			log_warn_row "helper ${name}" "still not usable — either sudo -n refuses it, or its copy / /etc/bsng-rmtree.root differs from SSH_PATH (${CFG[SSH_PATH]}); see ${remote_dir}/prepare-nas.sh output"
			rc=1
		fi
	done
	((rc == 0)) || die "${EX_PREFLIGHT}" "server helpers incomplete: fix the sudoers rule before the first backup."
	if [[ -n ${log_group} ]]; then
		if _cs_group_remote "${log_group}"; then
			log_info "group ${log_group}: present on ${CFG[SSH_HOST]}"
		else
			log_warn_row "group ${log_group}" "group ${log_group} still unknown on ${CFG[SSH_HOST]}: its rsync will keep the original group on the repository files"
			die "${EX_PREFLIGHT}" "log group missing on ${CFG[SSH_HOST]}: fix it before the first backup."
		fi
	fi
	log_info "server ready: CHECKSUMS can now be computed on the server disk"
}
