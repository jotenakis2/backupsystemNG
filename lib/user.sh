#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# user.sh — le mode `--user` : sauvegarder un home sans root.
#
# Un compte sans sudo doit pouvoir sauvegarder son home dans un dépôt qui lui
# appartient. Le mode est EXPLICITE (`--user`), jamais déduit de l'uid : un root
# qui le passe obtient le mode utilisateur, et un utilisateur qui ne le passe pas
# obtient le comportement d'avant (refus).
#
# Cinq conditions, toutes vérifiées avant la première écriture, et chacune
# refusée avec son propre message :
#
#   1. l'appelant n'est pas root ;
#   2. la configuration vient du centre utilisateur
#      (${XDG_CONFIG_HOME:-$HOME/.config}/backupsystemNG), sans repli sur /etc ;
#   3. la seule famille écrite est data ;
#   4. DATA_ROOT est le home de l'appelant, et chaque entrée de DATA_PATHS y
#      résout — aucun chemin absolu, aucune remontée ;
#   5. le dépôt porte la marque `mode=user` dans son identity.json, et il la
#      garde à vie : ni promotion vers root, ni conversion.
#
# Ce que le mode ouvre : init, config, backup, list, verify, archive, delete,
# prune, restore, doctor, update. Ce qu'il n'ouvre pas : schedule (unités
# système), chroot, server-setup, push, tui — et le transport ssh tant que la
# poussée des assistants n'est pas livrée.

# Le centre de configuration du compte. XDG d'abord : c'est la convention, et
# un `XDG_CONFIG_HOME` posé ailleurs est une décision de l'utilisateur.
user_config_dir() {
	printf '%s/backupsystemNG\n' "${XDG_CONFIG_HOME:-${HOME}/.config}"
}

# Home du compte, tel que le système le connaît — jamais $HOME : le mode doit
# valider DATA_ROOT contre le compte qui lance le run, pas contre une variable
# qu'on peut poser à la main.
user_home() {
	# Échappatoire strictement réservée aux tests automatisés : sans elle, un cas
	# ne pourrait valider le mode qu'en sauvegardant le vrai home de la personne
	# qui fait tourner la suite.
	if [[ ${BSNG_TESTING:-0} == 1 && -n ${BSNG_TEST_HOME:-} ]]; then
		printf '%s\n' "${BSNG_TEST_HOME}"
		return 0
	fi
	local h=''
	h=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6) || h=''
	[[ -n ${h} ]] || h=${HOME:-}
	printf '%s\n' "${h}"
}

user_mode_on() {
	((${OPT_USER:-0} != 0))
}

# Commandes ouvertes au mode. La liste est FERMÉE : une commande absente est
# refusée, pas laissée passer « au cas où ». `restore` est ouverte parce qu'une
# restauration de chemins data dans une cible inscriptible n'a besoin d'aucun
# privilège ; chroot, schedule, push, server-setup et tui en ont besoin par
# nature, et le disent.
user_mode_command_allowed() {
	case ${1:-} in
	init | backup | restore | list | verify | archive | delete | prune | config | doctor | update | help | version)
		return 0
		;;
	*) return 1 ;;
	esac
}

# Mise en place, APRÈS l'analyse des options et AVANT la commande : c'est ici
# que la configuration prend sa source, et que les refus tombent tôt — un refus
# qui arrive après trois minutes de rsync ne vaut rien.
user_mode_bootstrap() {
	user_mode_on || return 0

	if ((EUID == 0)); then
		die "${EX_CONFIG}" "--user is the account's mode: it cannot run as root (drop --user, or run it as the account that owns the home)."
	fi

	if ! user_mode_command_allowed "${CMD:-}"; then
		die "${EX_USAGE}" "'${CMD}' is not available in --user mode: it needs root (commands it opens: init, config, backup, list, verify, archive, delete, prune, restore, doctor, update)."
	fi

	local center
	center=$(user_config_dir)
	# Une configuration donnée explicitement doit venir du centre : c'est le
	# mélange d'identités qu'on interdit, pas la souplesse de --config.
	local chosen=${OPT_CONFIG:-${BSNG_CONFIG_FILE:-}}
	if [[ -n ${OPT_CONFIG:-} || ${OPT_CONFIG_DIR_SET:-0} != 0 ]]; then
		local real_center real_chosen
		real_center=$(realpath -m -- "${center}" 2>/dev/null) || real_center=${center}
		real_chosen=$(realpath -m -- "${chosen}" 2>/dev/null) || real_chosen=${chosen}
		case ${real_chosen} in
		"${real_center}" | "${real_center}"/*) ;;
		*)
			die "${EX_CONFIG}" "--user reads its configuration from ${center}: ${chosen} is outside it (copy the file there, or drop --user)."
			;;
		esac
	fi
	BSNG_CONFIG_DIR=${center}
	BSNG_CONFIG_FILE=${center}/backupsystemNG.conf
	return 0
}

# Garde des commandes qui écrivent dans le dépôt : root, ou le mode --user.
# `require_root` reste pour ce qui ne peut PAS s'en passer (chroot, schedule,
# server-setup) — la frontière est le privilège de l'opération, pas son nom.
require_admin_or_user() {
	((EUID == 0)) && return 0
	[[ ${BSNG_TESTING:-0} == 1 ]] && return 0
	user_mode_on && return 0
	die "${EX_CONFIG}" "this command must run as root (or as --user, for the account's own home)."
}

# --- validation des chemins ------------------------------------------------

# Un chemin réellement sous le home. `realpath -m` résout .. et les liens
# existants ; -m tolère un chemin qui n'existe pas encore (une restauration
# vers une cible vide), et c'est le parent qui compte.
user_path_within_home() {
	local path=$1 home=$2 real_path real_home
	real_home=$(realpath -m -- "${home}" 2>/dev/null) || return 1
	real_path=$(realpath -m -- "${path}" 2>/dev/null) || return 1
	case ${real_path} in
	"${real_home}" | "${real_home}"/*) return 0 ;;
	*) return 1 ;;
	esac
}

# DATA_ROOT = home du compte, et chaque entrée de DATA_PATHS y résout. Les
# entrées sont relatives par construction (design v3) : ce contrôle attrape ce
# qu'une configuration recopiée d'une machine à l'autre peut porter.
user_validate_sources() {
	local home root entry
	home=$(user_home)
	[[ -n ${home} ]] || die "${EX_CONFIG}" "--user: cannot determine the home of $(id -un)."
	root=${CFG[DATA_ROOT]:-}
	[[ -n ${root} ]] || die "${EX_CONFIG}" "--user: DATA_ROOT is empty (set it to ${home})."
	if ! user_path_within_home "${root}" "${home}" ||
		[[ $(realpath -m -- "${root}" 2>/dev/null) != "$(realpath -m -- "${home}" 2>/dev/null)" ]]; then
		die "${EX_CONFIG}" "--user saves the home of the calling account: DATA_ROOT must be ${home} (it is ${root})."
	fi
	local -a entries=()
	# Même découpage que la configuration (sur les blancs), mais sans globbing.
	read -r -a entries <<<"${CFG[DATA_PATHS]:-}"
	((${#entries[@]} > 0)) || die "${EX_CONFIG}" "--user: DATA_PATHS is empty."
	for entry in "${entries[@]}"; do
		case ${entry} in
		/*)
			die "${EX_CONFIG}" "--user: DATA_PATHS entries are relative to DATA_ROOT: ${entry} is absolute."
			;;
		*) ;; # relatif : le confinement est vérifié juste après, sur le chemin réel
		esac
		if ! user_path_within_home "${home}/${entry}" "${home}"; then
			die "${EX_CONFIG}" "--user: ${entry} resolves outside ${home}."
		fi
	done
	return 0
}

# Le transport ssh reste fermé au mode tant que la poussée des assistants
# (bsng-verify, bsng-rmtree, bsng-lock) n'est pas livrée : les trois sont
# appelés aujourd'hui via sudo sur le serveur, et un refus explicite vaut mieux
# qu'un run qui casse à la première empreinte.
user_refuse_ssh_transport() {
	[[ ${CFG[DEST_TRANSPORT]:-} == ssh ]] || return 0
	die "${EX_CONFIG}" "--user does not support the ssh transport yet: use --transport local or mountpoint (the server helpers are still called through sudo)."
}

# --- marque du dépôt -------------------------------------------------------

# La marque vit dans identity.json, à côté de host_label : `mode` et
# `owner_uid`. Une clé absente vaut system, donc les dépôts existants sont lus
# comme avant et aucun DEST_SCHEMA ne bouge.
user_mark_check() {
	local dir=$1 mode owner
	mode=$(dest_identity_value mode 2>/dev/null) || mode=''
	owner=$(dest_identity_value owner_uid 2>/dev/null) || owner=''
	[[ -n ${mode} ]] || mode=system
	if [[ ${mode} == user ]]; then
		if [[ -n ${owner} && ${owner} != "$(id -u)" ]]; then
			die "${EX_CONFIG}" "this repository belongs to uid ${owner} (--user): it is not yours to write."
		fi
		return 0
	fi
	die "${EX_CONFIG}" "this repository was created for the whole machine (mode=system): a --user run cannot write it, and it cannot be converted. Create a new one with 'backupsystem --user init'."
}

# À appeler avant d'ouvrir un dépôt en mode système : un dépôt `--user` ne
# redevient jamais un dépôt root.
user_mark_assert_system() {
	local mode
	mode=$(dest_identity_value mode 2>/dev/null) || mode=''
	[[ ${mode:-system} == user ]] || return 0
	die "${EX_CONFIG}" "this repository was created in --user mode: it stays the account's, and root does not write it (run without sudo, as its owner)."
}
