#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# cmd_chroot — entrer dans un système restauré.
#
# Réparer un système restauré (réinstaller un amorceur, remettre un mot de passe)
# demande un shell DANS cet arbre, avec /proc, /sys, /dev et /dev/pts en place :
# sans eux, presque rien ne fonctionne. Ce module monte ces pseudo-systèmes,
# entre, et les démonte à la sortie — en ne défaisant que ce qu'il a monté
# lui-même.
#
# Deux façons : `chroot --to DIR` (pour un arbre déjà restauré) et
# `restore … --chroot` (restaurer puis entrer tout de suite).

# Ce qui a été monté par nous : « cible-du-point-de-montage » par ligne.
_CHROOT_MOUNTS=()

_chroot_note() { printf '%s\n' "$*" >>"${_CHROOT_LOG:-/dev/null}"; }

_chroot_umount_all() {
	local target
	if ((${#_CHROOT_MOUNTS[@]} == 0)); then
		return 0
	fi
	# Ordre inverse de montage : /dev/pts est sous /dev, donc défait en premier.
	local -i i
	for ((i = ${#_CHROOT_MOUNTS[@]} - 1; i >= 0; i--)); do
		target=${_CHROOT_MOUNTS[i]}
		if mountpoint -q -- "${target}" 2>/dev/null; then
			umount -- "${target}" 2>/dev/null || umount -l -- "${target}" 2>/dev/null || true
		fi
	done
	_CHROOT_MOUNTS=()
}

cmd_chroot() {
	require_root
	need_cmd chroot
	need_cmd mountpoint

	local dir=${OPT_TO_DIR:-${OPT_TO:-}}
	if [[ -z ${dir} ]]; then
		die "${EX_USAGE}" "chroot: --to DIR is required (the restored system to open)."
	fi
	[[ -d ${dir} ]] || die "${EX_PREFLIGHT}" "directory missing: ${dir}"
	dir=$(cd -- "${dir}" && pwd -P) || die "${EX_PREFLIGHT}" "directory unreadable: ${dir}"

	if [[ ${dir} == "/" ]]; then
		die "${EX_USAGE}" "chroot: refused on / — that is already the running system."
	fi

	# Un répertoire n'est pas un système : il faut au moins un shell. Sans cette
	# garde, un --to mal saisi ouvre un chroot stérile et l'utilisateur croit à
	# un problème de restauration.
	if [[ ! -x ${dir}/bin/sh ]]; then
		die "${EX_PREFLIGHT}" "${dir} does not contain a system: /bin/sh is missing. Point to the restored root, not a subdirectory."
	fi

	# Ce qui est déjà monté dessous n'est pas à nous : on ne le démontera pas.
	local existing
	existing=$(findmnt -rno TARGET --submounts "${dir}" 2>/dev/null | grep -vx -- "${dir}" | head -5) || existing=""
	if [[ -n ${existing} && ${OPT_FORCE:-0} -eq 0 ]]; then
		die "${EX_PREFLIGHT}" "filesystems are already mounted under ${dir} (${existing//$'\n'/, }): --force to enter anyway."
	fi

	# Architecture : un binaire d'une autre architecture ne démarrera pas. Le
	# dire avant d'entrer vaut mieux que laisser un « exec format error ».
	if have_cmd file; then
		local arch
		arch=$(file -b -- "${dir}/bin/sh" 2>/dev/null) || arch=""
		case ${arch} in
		*ARM\ aarch64* | *ARM*)
			[[ $(uname -m) == aarch64 ]] ||
				log_warn_row "chroot" "the restored system looks like aarch64, this machine is $(uname -m): the chroot will not work without emulation"
			;;
		*x86-64*)
			[[ $(uname -m) == x86_64 ]] ||
				log_warn_row "chroot" "the restored system looks like x86-64, this machine is $(uname -m): the chroot will not work without emulation"
			;;
			*) ;;
		esac
	fi

	local shell_path=${OPT_SHELL:-}
	if [[ -z ${shell_path} ]]; then
		if [[ -x ${dir}/bin/bash ]]; then
			shell_path=/bin/bash
		else
			shell_path=/bin/sh
		fi
	fi
	[[ -x ${dir}${shell_path} ]] || die "${EX_PREFLIGHT}" "interpreter missing in ${dir}: ${shell_path}"

	_CHROOT_LOG=$(mktemp) || _CHROOT_LOG=""
	# Le démontage doit se produire dans TOUS les cas : sortie normale, Ctrl-C,
	# terminaison. Un montage laissé derrière soi pollue la machine.
	# shellcheck disable=SC2064 # expansion voulue à la définition du piège
	trap '_chroot_umount_all; [[ -n ${_CHROOT_LOG:-} ]] && rm -f -- "${_CHROOT_LOG}"' EXIT INT TERM

	local -a pairs=("${dir}/dev:/dev" "${dir}/dev/pts:/dev/pts" "${dir}/proc:/proc" "${dir}/sys:/sys" "${dir}/run:/run")
	local pair src dst
	for pair in "${pairs[@]}"; do
		src=${pair%%:*}
		dst=${pair##*:}
		[[ -d ${dst} ]] || continue
		# Le point de montage est créé s'il manque : une restauration partielle
		# n'a pas forcément /proc ou /run, et un chroot sans /proc est inutilisable
		# (le premier « read </proc/self/mounts » échoue).
		[[ -d ${src} ]] || mkdir -p -- "${src}" 2>/dev/null || continue
		local do_bind=1
		# /dev/pts sous /dev déjà lié : le lier aussi, sinon pas de terminal.
		if [[ ${dst} == "/dev/pts" && ! -d ${src} ]]; then
			do_bind=0
		fi
		if ((do_bind)); then
			if mount --bind -- "${dst}" "${src}" 2>/dev/null; then
				_CHROOT_MOUNTS+=("${src}")
				_chroot_note "mounted ${dst} → ${src}"
			else
				log_warn_row "chroot mount" "failed: ${dst} → ${src} (the chroot will continue without it)"
			fi
		fi
	done

	log_info "entering ${dir} (${shell_path}) — exit the shell to leave"
	ui_kv "system" "${dir}"
	ui_kv "interpreter" "${shell_path}"

	local rc=0
	chroot -- "${dir}" "${shell_path}" || rc=$?
	case ${rc} in
	0) ;;
	# 125, 126 et 127 viennent de chroot(1) lui-même : chroot refusé,
	# interpréteur non exécutable ou introuvable. C'est une panne de l'outil.
	125 | 126 | 127)
		die "${EX_FAIL}" "chroot failed (code ${rc}): ${dir}"
		;;
	*)
		# Sinon le code est celui du shell qu'on vient de quitter — un « exit 2 »
		# tapé dans la session, par exemple. Ce n'est pas une panne, et un retour
		# non nul ici déclencherait le piège ERR du dispatch, qui annonçait
		# « unexpected failure (code 2) » en sortant du chroot.
		log_warn_row "chroot" "session ended with code ${rc}"
		;;
	esac
	# `exit` et non `return` : le code rendu doit être celui de l'outil, pas
	# celui de la session qu'on vient de quitter.
	exit "${EX_OK}"
}
