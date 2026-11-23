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
_cs_check() {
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
	dest_rsh sudo -n -l "${path}" >/dev/null 2>&1
}

cmd_server_setup() {
	ctx_load
	if [[ $(dest_transport) != ssh ]]; then
		die "${EX_USAGE}" "server-setup only applies to the ssh transport (DEST_TRANSPORT=ssh)."
	fi
	if ! have_cmd ssh; then
		die "${EX_PREFLIGHT}" "ssh command missing: nothing could be installed."
	fi
	local dir
	if ! dir=$(_cs_share_dir); then
		die "${EX_PREFLIGHT}" "prepare-nas.sh not found (looked in ${SHARE_DIR:-?}/nas, ${BSNG_SHARE_DIR:-?}/nas, ${BSNG_ROOT:-?}/share/nas)."
	fi

	local missing=() name
	for name in verify rmtree lock; do
		_cs_check "${name}" || missing+=("${name}")
	done

	if ((${#missing[@]} == 0)); then
		log_info "nothing to do: bsng-verify, bsng-rmtree and bsng-lock are already installed on ${CFG[SSH_HOST]}"
		return 0
	fi
	log_info "missing on ${CFG[SSH_HOST]}: ${missing[*]}"
	log_info "files: ${_CS_FILES[*]} (from ${dir})"

	# Le transfert ne demande aucun droit : il dépose l'archive dans /tmp.
	local remote_tgz=/tmp/bsng-nas.tgz remote_dir=/tmp/bsng-nas
	local install_cmd
	install_cmd="rm -rf ${remote_dir} && mkdir -p ${remote_dir} && tar -xzf ${remote_tgz} -C ${remote_dir} && bash ${remote_dir}/prepare-nas.sh --apply"

	if ((OPT_DRY_RUN)); then
		ui_dry "send ${#_CS_FILES[@]} files to ${CFG[SSH_HOST]}:${remote_tgz}"
		ui_dry "then: sudo ${install_cmd}"
		return 0
	fi

	log_info "this writes to ${CFG[SSH_HOST]} (root): a sudoers rule for the three helpers, and the helpers themselves."
	log_info "it asks for the sudo password on the server ONCE; nothing else changes."
	ui_confirm "Install the server helpers on ${CFG[SSH_HOST]}?" || die "${EX_CANCELLED}" "cancelled"

	# 1. déposer l'archive : tar côté client, cat côté serveur, aucune écriture root.
	local rc=0
	tar -C "${dir}" -czf - "${_CS_FILES[@]}" |
		dest_rsh "cat > ${remote_tgz}" || rc=$?
	if ((rc != 0)); then
		die "${EX_PREFLIGHT}" "could not send the helpers to ${CFG[SSH_HOST]} (code ${rc})."
	fi
	log_info "helpers sent to ${CFG[SSH_HOST]}:${remote_tgz}"

	# 2. installer : sudo avec le TERMINAL, sinon le mot de passe n'a nulle part
	#    où être saisi et la commande échoue sans explication.
	if [[ ! -t 0 ]]; then
		die "${EX_USAGE}" "installing on the server needs a terminal for the sudo password: run 'backupsystem server-setup --apply' from a shell."
	fi
	local -a opts=()
	if [[ -n ${CFG[SSH_OPTS]:-} ]]; then
		read -r -a opts <<<"${CFG[SSH_OPTS]}"
	fi
	ssh -t -o BatchMode=no "${opts[@]}" "${CFG[SSH_HOST]}" -- "sudo ${install_cmd}" || rc=$?
	if ((rc != 0)); then
		die "${EX_PREFLIGHT}" "installation failed on ${CFG[SSH_HOST]} (code ${rc}). The script explains what it refused."
	fi

	# 3. constater, pas supposer : le sudoers doit maintenant répondre SANS mot
	#    de passe, sinon les sauvegardes échoueront la nuit, sans personne.
	for name in verify rmtree lock; do
		if _cs_check "${name}"; then
			log_info "${name}: installed and usable without a password"
		else
			log_warn "${name}: installed but not usable with sudo -n (check ${remote_dir}/prepare-nas.sh output)"
			rc=1
		fi
	done
	((rc == 0)) || die "${EX_PREFLIGHT}" "server helpers incomplete: fix the sudoers rule before the first backup."
	log_info "server ready: CHECKSUMS can now be computed on the server disk"
}
