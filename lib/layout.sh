#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# layout — restaurer DANS la disposition d'origine, ou savoir qu'on l'aplatit.
#
# La sauvegarde est une image FICHIER : rsync traverse chaque point de montage et
# fusionne tout dans un seul arbre (RSYNC_ARGS_FULL="-HXS", aucun -x). Une
# restauration dans un dossier rend donc un arbre PLAT : /boot/efi devient un
# simple dossier sur la racine, /home se fond dans /, les sous-volumes btrfs
# s'aplatissent, et l'fstab restauré pointe des UUID absents de la cible.
#
# Ce module lit l'fstab du snapshot, résout chaque entrée vers un périphérique
# présent sur cette machine, et — si l'opérateur le valide — monte ces
# partitions sous la cible avant la restauration : rsync écrit alors dans la
# bonne partition et le système restauré garde sa disposition.
#
# Le silence n'est pas une option : soit on restaure dans la disposition, soit
# on dit explicitement qu'on l'aplatit.

# Points montés par nous, dans l'ordre de montage.
_LAYOUT_MOUNTS=()
# Résultat du dernier layout_scan.
_LAYOUT_MPS=()
_LAYOUT_SPECS=()
_LAYOUT_FSS=()
_LAYOUT_DEVS=()

# layout_entries FSTAB — entrées utiles, « point<TAB>spec<TAB>fs ».
# Écartés : swap, pseudo-systèmes, réseaux, bind, et la racine (c'est la cible
# elle-même : la monter n'aurait aucun sens).
layout_entries() {
	local fstab=$1
	[[ -r ${fstab} ]] || return 0
	awk '
		/^[[:space:]]*#/ { next }
		NF < 3 { next }
		{
			mp = $2; spec = $1; fs = $3
			if (mp == "/" || mp == "none" || mp == "swap") next
			if (fs == "swap" || fs == "tmpfs" || fs == "devtmpfs" || fs == "proc" ||
				fs == "sysfs" || fs == "devpts" || fs == "ramfs" || fs == "overlay" ||
				fs == "squashfs" || fs == "autofs" || fs == "nfs" || fs == "nfs4" ||
				fs == "cifs" || fs ~ /^cgroup/) next
			if (spec ~ /^(nfs|nfs4|cifs|smb3|sshfs|fuse|server:|\/\/)/) next
			if ($4 ~ /(^|,)bind(,|$)/) next
			print mp "\t" spec "\t" fs
		}' "${fstab}"
}

# layout_device SPEC — périphérique correspondant, ou vide.
layout_device() {
	local spec=$1 dev=""
	case ${spec} in
	UUID=*)
		have_cmd blkid && dev=$(blkid -U "${spec#UUID=}" 2>/dev/null) || dev=""
		;;
	LABEL=*)
		have_cmd blkid && dev=$(blkid -L "${spec#LABEL=}" 2>/dev/null) || dev=""
		;;
	PARTUUID=*)
		have_cmd blkid && dev=$(blkid -t "PARTUUID=${spec#PARTUUID=}" -o device 2>/dev/null | head -1) || dev=""
		;;
	/dev/*)
		[[ -b ${spec} ]] && dev=${spec}
		;;
	esac
	printf '%s\n' "${dev}"
}

# layout_scan FSTAB — remplit les tableaux ; code 0 tout résolu, 1 partiel,
# 2 aucune entrée (restauration aplatie sans objet).
layout_scan() {
	local fstab=$1
	_LAYOUT_MPS=()
	_LAYOUT_SPECS=()
	_LAYOUT_FSS=()
	_LAYOUT_DEVS=()
	local mp spec fs dev
	while IFS=$'\t' read -r mp spec fs; do
		[[ -n ${mp} ]] || continue
		dev=$(layout_device "${spec}")
		_LAYOUT_MPS+=("${mp}")
		_LAYOUT_SPECS+=("${spec}")
		_LAYOUT_FSS+=("${fs}")
		_LAYOUT_DEVS+=("${dev}")
	done < <(layout_entries "${fstab}")

	((${#_LAYOUT_MPS[@]})) || return 2
	local -i i missing=0
	for ((i = 0; i < ${#_LAYOUT_MPS[@]}; i++)); do
		[[ -n ${_LAYOUT_DEVS[i]} ]] || missing+=1
	done
	((missing)) && return 1
	return 0
}

# layout_report — la disposition, en une grille : point, type, périphérique.
layout_report() {
	local -i i
	for ((i = 0; i < ${#_LAYOUT_MPS[@]}; i++)); do
		local dev=${_LAYOUT_DEVS[i]:-absent}
		if [[ -n ${_LAYOUT_DEVS[i]} && -n $(findmnt -n -o TARGET --source "${_LAYOUT_DEVS[i]}" 2>/dev/null) ]]; then
			dev="${dev} (déjà monté sur $(findmnt -n -o TARGET --source "${_LAYOUT_DEVS[i]}" | head -1))"
		fi
		ui_kv "${_LAYOUT_MPS[i]} (${_LAYOUT_FSS[i]})" "${dev}"
	done
}

# layout_mount TARGET — monte les entrées résolues sous TARGET.
# Refuse (code 1) si une entrée présente est DÉJÀ montée ailleurs : écrire dans
# la mauvaise partition serait pire que d'aplatir.
layout_mount() {
	local target=$1
	local -i i n=${#_LAYOUT_MPS[@]}
	# Ordre de profondeur : /boot avant /boot/efi.
	local -a order=()
	local line
	while IFS= read -r line; do
		order+=("${line}")
	done < <(
		for ((i = 0; i < n; i++)); do
			[[ -n ${_LAYOUT_DEVS[i]} ]] || continue
			local depth=${_LAYOUT_MPS[i]//[!\/]/}
			printf '%s\t%s\t%s\t%s\n' "${#depth}" "${_LAYOUT_MPS[i]}" "${_LAYOUT_DEVS[i]}" "${_LAYOUT_FSS[i]}"
		done | sort -n -k1,1 -k2,2
	)
	local depth mp dev fs dest busy
	while IFS=$'\t' read -r depth mp dev fs; do
		[[ -n ${mp} ]] || continue
		busy=$(findmnt -n -o TARGET --source "${dev}" 2>/dev/null | head -1) || busy=""
		if [[ -n ${busy} ]]; then
			log_error "${mp} : ${dev} est déjà monté sur ${busy}"
			log_info "démonter ${busy}, ou accepter une restauration aplatie (--layout=flat)"
			return 1
		fi
		dest="${target%/}${mp}"
		mkdir -p -- "${dest}" || return 1
		if mount -t "${fs}" -- "${dev}" "${dest}" 2>/dev/null; then
			_LAYOUT_MOUNTS+=("${dest}")
			log_info "monté ${dev} sur ${dest} (${fs})"
		else
			log_error "montage impossible : ${dev} sur ${dest} (${fs})"
			return 1
		fi
	done < <(printf '%s\n' "${order[@]}")
	return 0
}

# layout_umount — défait ce qu'on a monté, en ordre inverse.
layout_umount() {
	((${#_LAYOUT_MOUNTS[@]})) || return 0
	local -i i
	for ((i = ${#_LAYOUT_MOUNTS[@]} - 1; i >= 0; i--)); do
		local mp=${_LAYOUT_MOUNTS[i]}
		if mountpoint -q -- "${mp}" 2>/dev/null; then
			umount -- "${mp}" 2>/dev/null || umount -l -- "${mp}" 2>/dev/null || true
		fi
	done
	_LAYOUT_MOUNTS=()
}

# restore_layout FSTAB TARGET — décide, annonce, et monte si validé.
# MODE (OPT_LAYOUT) : auto | smart | flat.
#   0 = aplatie (assumée), 1 = disposition d'origine en place.
restore_layout() {
	local fstab=$1 target=$2
	local mode=${OPT_LAYOUT:-auto}

	local scan=0
	layout_scan "${fstab}" || scan=$?

	if ((scan == 2)); then
		# Aucun système de fichiers séparé : rien à dire, l'arbre est fidèle.
		log_info "aucun système de fichiers séparé dans l'fstab du snapshot : restauration aplatie sans objet"
		return 0
	fi

	log_info "le snapshot a ${#_LAYOUT_MPS[@]} système(s) de fichiers séparé(s) — la sauvegarde est une image FICHIER, l'arbre restauré serait plat"
	layout_report

	if [[ ${mode} == flat ]]; then
		log_warn "restauration APLATIE demandée (--layout=flat) : les contenus de ${_LAYOUT_MPS[*]} seront écrits dans le dossier cible, pas sur leurs partitions"
		return 0
	fi

	if ((scan != 0)); then
		# Un périphérique manque : monter les autres produirait un système
		# mi-fidèle, pire qu'un arbre franchement plat et dit.
		local -i i
		for ((i = 0; i < ${#_LAYOUT_MPS[@]}; i++)); do
			[[ -n ${_LAYOUT_DEVS[i]} ]] || log_warn "${_LAYOUT_MPS[i]} : ${_LAYOUT_SPECS[i]} introuvable sur cette machine"
		done
		if [[ ${mode} == smart ]]; then
			die "${EX_PREFLIGHT}" "--layout=smart impossible : périphérique(s) absent(s). Restaurer la disposition d'abord (partitions créées), ou --layout=flat."
		fi
		log_warn "restauration aplatie : les périphériques absents ne peuvent pas recevoir leurs fichiers"
		return 0
	fi

	if [[ ${mode} == auto ]]; then
		if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
			log_warn "exécution non interactive : restauration aplatie. Utiliser --layout=smart pour restaurer dans la disposition d'origine"
			return 0
		fi
		if ! ui_confirm "Monter ces systèmes de fichiers sous ${target} et restaurer dans la disposition d'origine ?"; then
			log_warn "restauration aplatie acceptée : ${target} contiendra tout dans un seul système de fichiers"
			return 0
		fi
	fi

	log_info "restauration dans la disposition d'origine"
	layout_mount "${target}" || die "${EX_PREFLIGHT}" "montage de la disposition impossible (voir ci-dessus) ; --layout=flat pour aplatir sciemment"
	return 1
}
