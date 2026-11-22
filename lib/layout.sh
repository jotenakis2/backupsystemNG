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
# Sources de vérité, dans cet ordre :
#   meta/mounts.txt      ce qui était RÉELLEMENT monté, options comprises (dont
#                        subvol= pour btrfs) : l'fstab dit l'intention, findmnt
#                        dit la réalité, et les deux divergent ;
#   meta/fstab.txt       ce qui était PRÉVU ;
#   meta/disks-size.txt  la taille de chaque partition, par point de montage :
#                        elle seule permet de reconnaître une partition recréée.
#
# Une partition recréée (UUID neuf) n'est acceptée qu'à deux conditions : même
# type de système de fichiers, et taille comparable. L'fstab de la destination
# est alors réécrit — sinon le système restauré ne redémarrerait pas — et
# l'original est conservé.
#
# Le silence n'est pas une option : soit on restaure dans la disposition, soit on
# dit explicitement qu'on l'aplatit.

# Points montés par nous, dans l'ordre de montage.
_LAYOUT_MOUNTS=()
# Réécritures d'fstab à appliquer : « ancienne-spec<TAB>nouvelle-spec ».
_LAYOUT_REWRITE=()
# Résultat du dernier layout_scan.
_LAYOUT_MPS=()
_LAYOUT_SPECS=()
_LAYOUT_FSS=()
_LAYOUT_DEVS=()
_LAYOUT_OPTS=()
_LAYOUT_STATES=()
_LAYOUT_TABLE=""
_LAYOUT_MOUNTS_TXT=""

# Tolérance de taille pour reconnaître une partition remplacée : 5 % (plancher
# 64 Mio). Une réinstallation à l'identique retombe dans la marge ; une
# partition de 40 Gio à la place d'une de 900 Gio n'y tombe pas.
LAYOUT_SIZE_TOL=${LAYOUT_SIZE_TOL:-5}
LAYOUT_SIZE_FLOOR_MB=${LAYOUT_SIZE_FLOOR_MB:-64}

# _layout_real POINT — ligne de meta/mounts.txt pour ce point de montage.
_layout_real() {
	local mp=$1
	[[ -r ${_LAYOUT_MOUNTS_TXT} ]] || return 0
	awk -F'\t' -v want="${mp}" '$1 == want { print; exit }' "${_LAYOUT_MOUNTS_TXT}"
}

# _layout_subvol OPTIONS — valeur de subvol= (ou subvolid=), ou vide.
_layout_subvol() {
	local opts=$1 part sub=""
	local IFS=,
	for part in ${opts}; do
		case ${part} in
		subvol=*) sub=${part#subvol=} ;;
		subvolid=*) sub=${part} ;;
		esac
	done
	printf '%s\n' "${sub}"
}

# layout_entries FSTAB — entrées utiles : « point<TAB>spec<TAB>fs<TAB>options ».
# La racine est conservée quand c'est btrfs (le sous-volume monté sur / doit
# l'être aussi) ; elle est écartée sinon, c'est la cible elle-même.
# Écartés : swap, pseudo-systèmes, réseau, bind.
layout_entries() {
	local fstab=$1 real r_mp r_src r_fs r_opts
	[[ -r ${fstab} ]] || return 0
	while IFS=$'\t' read -r mp spec fs opts; do
		[[ -n ${mp} ]] || continue
		# Les options réelles priment : un fstab peut ne pas porter subvol=,
		# alors que le montage réel le portait.
		real=$(_layout_real "${mp}")
		if [[ -n ${real} ]]; then
			IFS=$'\t' read -r r_mp r_src r_fs r_opts <<<"${real}"
			[[ -n ${r_opts} ]] && opts=${r_opts}
			[[ -z ${fs} || ${fs} == "auto" ]] && fs=${r_fs}
		fi
		printf '%s\t%s\t%s\t%s\n' "${mp}" "${spec}" "${fs}" "${opts}"
	done < <(awk '
		/^[[:space:]]*#/ { next }
		NF < 3 { next }
		{
			mp = $2; spec = $1; fs = $3; opts = $4
			if (mp == "none" || mp == "swap") next
			if (fs == "swap" || fs == "tmpfs" || fs == "devtmpfs" || fs == "proc" ||
				fs == "sysfs" || fs == "devpts" || fs == "ramfs" || fs == "overlay" ||
				fs == "squashfs" || fs == "autofs" || fs == "nfs" || fs == "nfs4" ||
				fs == "cifs" || fs ~ /^cgroup/) next
			if (spec ~ /^(nfs|nfs4|cifs|smb3|sshfs|fuse|server:|\/\/)/) next
			if (opts ~ /(^|,)bind(,|$)/) next
			print mp "\t" spec "\t" fs "\t" opts
		}' "${fstab}")
}

# layout_device SPEC — périphérique correspondant, ou vide.
# Un /dev/mapper/… absent signifie le plus souvent un conteneur non ouvert :
# le message de refus le dira, plutôt que « introuvable ».
layout_device() {
	local spec=$1 dev=""
	if ! have_cmd blkid; then
		printf '\n'
		return 0
	fi
	case ${spec} in
	UUID=*) dev=$(blkid -U "${spec#UUID=}" 2>/dev/null) || dev="" ;;
	LABEL=*) dev=$(blkid -L "${spec#LABEL=}" 2>/dev/null) || dev="" ;;
	PARTUUID=*) dev=$(blkid -t "PARTUUID=${spec#PARTUUID=}" -o device 2>/dev/null | head -1) || dev="" ;;
	/dev/*) [[ -b ${spec} || -e ${spec} ]] && dev=${spec} ;;
	esac
	printf '%s\n' "${dev:-}"
}

# layout_recorded_size POINT — taille en octets relevée à la sauvegarde.
layout_recorded_size() {
	local mp=$1
	[[ -r ${_LAYOUT_TABLE} ]] || return 0
	awk -v want="${mp}" '$5 == want { print $3; exit }' "${_LAYOUT_TABLE}"
}

# layout_candidates FS SIZE — périphériques de même type, taille comparable,
# actuellement non montés (un périphérique monté appartient au système en cours).
layout_candidates() {
	local fs=$1 size=$2
	have_cmd lsblk || return 0
	local -i tol=$((size * LAYOUT_SIZE_TOL / 100))
	((tol < LAYOUT_SIZE_FLOOR_MB * 1024 * 1024)) && tol=$((LAYOUT_SIZE_FLOOR_MB * 1024 * 1024))
	local -i lo=$((size - tol)) hi=$((size + tol))
	lsblk -bno NAME,FSTYPE,SIZE,UUID,MOUNTPOINT 2>/dev/null |
		awk -v want="${fs}" -v lo="${lo}" -v hi="${hi}" '
			$2 != want { next }
			$3 + 0 < lo || $3 + 0 > hi { next }
			$5 != "" { next }
			{ print "/dev/" $1 "\t" $3 "\t" $4 }'
}

# layout_scan FSTAB — remplit les tableaux.
# 0 : tout reconnu. 1 : une entrée manque, est ambiguë, ou n'est pas comparable.
# 2 : aucune entrée (aplatissement sans objet).
layout_scan() {
	local fstab=$1
	_LAYOUT_MPS=()
	_LAYOUT_SPECS=()
	_LAYOUT_FSS=()
	_LAYOUT_DEVS=()
	_LAYOUT_OPTS=()
	_LAYOUT_STATES=()

	local mp spec fs opts dev size cand n_cand
	local -i problems=0
	while IFS=$'\t' read -r mp spec fs opts; do
		[[ -n ${mp} ]] || continue
		# La racine n'est montable qu'en btrfs (sous-volume) : ailleurs elle EST
		# la cible, la monter n'aurait pas de sens.
		if [[ ${mp} == "/" && ${fs} != btrfs ]]; then
			continue
		fi

		dev=$(layout_device "${spec}")
		_LAYOUT_MPS+=("${mp}")
		_LAYOUT_SPECS+=("${spec}")
		_LAYOUT_FSS+=("${fs}")
		_LAYOUT_OPTS+=("${opts}")
		if [[ -n ${dev} ]]; then
			_LAYOUT_DEVS+=("${dev}")
			_LAYOUT_STATES+=("uuid")
			continue
		fi

		# UUID inconnu : la partition a-t-elle été recréée ? Même type, taille
		# comparable, UN SEUL candidat — deux candidats, on ne devine pas.
		size=$(layout_recorded_size "${mp}")
		if [[ -z ${size} ]]; then
			_LAYOUT_DEVS+=("")
			_LAYOUT_STATES+=("taille-inconnue")
			problems+=1
			continue
		fi
		cand=$(layout_candidates "${fs}" "${size}")
		n_cand=$(printf '%s' "${cand}" | grep -c . || true)
		if ((n_cand == 1)); then
			_LAYOUT_DEVS+=("$(printf '%s' "${cand}" | cut -f1)")
			_LAYOUT_STATES+=("taille")
		elif ((n_cand == 0)); then
			_LAYOUT_DEVS+=("")
			_LAYOUT_STATES+=("absent")
			problems+=1
		else
			_LAYOUT_DEVS+=("")
			_LAYOUT_STATES+=("ambigu")
			problems+=1
		fi
	done < <(layout_entries "${fstab}")

	((${#_LAYOUT_MPS[@]})) || return 2
	((problems)) && return 1
	return 0
}

# layout_report — la disposition, en une grille : point, type, périphérique.
layout_report() {
	local -i i
	for ((i = 0; i < ${#_LAYOUT_MPS[@]}; i++)); do
		local dev sub busy
		sub=$(_layout_subvol "${_LAYOUT_OPTS[i]}")
		case ${_LAYOUT_STATES[i]} in
		uuid)
			dev=${_LAYOUT_DEVS[i]}
			busy=$(findmnt -n -o TARGET --source "${dev}" 2>/dev/null | head -1) || busy=""
			[[ -n ${busy} ]] && dev="${dev} (déjà monté sur ${busy})"
			[[ -n ${sub} ]] && dev="${dev}, sous-volume ${sub}"
			;;
		taille) dev="${_LAYOUT_DEVS[i]} — UUID différent, reconnu par la taille" ;;
		absent) dev="introuvable (ni UUID, ni partition de même taille et type)" ;;
		ambigu) dev="ambigu : plusieurs partitions de même taille et type" ;;
		taille-inconnue) dev="introuvable, et aucune taille relevée dans ce snapshot : comparaison impossible" ;;
		esac
		ui_kv "${_LAYOUT_MPS[i]} (${_LAYOUT_FSS[i]})" "${dev}"
	done
}

# layout_mount TARGET — monte les entrées reconnues sous TARGET.
# Refuse (code 1) si un couple (périphérique, sous-volume) est DÉJÀ monté
# ailleurs : écrire dans la mauvaise partition serait pire que d'aplatir.
layout_mount() {
	local target=$1
	local -i i n=${#_LAYOUT_MPS[@]}
	local -a order=()
	local slashes
	for ((i = 0; i < n; i++)); do
		[[ -n ${_LAYOUT_DEVS[i]} ]] || continue
		# Profondeur = nombre de « / » : « /boot » avant « /boot/efi ».
		slashes=${_LAYOUT_MPS[i]//[!\/]/}
		order+=("${#slashes}"$'\t'"${i}")
	done

	local idx mp dev fs dest busy sub opt_args sub_seen=""
	while IFS=$'\t' read -r _ idx; do
		[[ -n ${idx} ]] || continue
		mp=${_LAYOUT_MPS[idx]}
		dev=${_LAYOUT_DEVS[idx]}
		fs=${_LAYOUT_FSS[idx]}
		sub=$(_layout_subvol "${_LAYOUT_OPTS[idx]}")

		# Seules les options qui décident QUEL sous-volume sont reprises : la
		# compression, le noatime ou le ssd appartiennent au système restauré,
		# pas à la restauration.
		opt_args=()
		[[ -n ${sub} ]] && opt_args=(-o "${sub}")

		if [[ -n ${sub} ]]; then
			case ${sub_seen} in
			*"|${dev}|${sub}|"*)
				log_error "${mp} : ${dev} sous-volume ${sub} monté deux fois dans cette restauration"
				return 1
				;;
			esac
			sub_seen="${sub_seen}|${dev}|${sub}|"
		fi

		busy=$(findmnt -n -o TARGET,OPTIONS --source "${dev}" 2>/dev/null |
			awk -v want="${sub}" 'want == "" || $2 ~ ("subvol=" want "(,|$)") { print $1; exit }') || busy=""
		if [[ -n ${busy} ]]; then
			log_error "${mp} : ${dev}${sub:+ (sous-volume ${sub})} est déjà monté sur ${busy}"
			log_info "démonter ${busy}, ou accepter une restauration aplatie (--layout=flat)"
			return 1
		fi

		dest="${target%/}${mp}"
		mkdir -p -- "${dest}" || return 1
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "montage de ${dev}${sub:+ (${sub})} sur ${dest} (${fs})"
		elif mount -t "${fs}" "${opt_args[@]}" -- "${dev}" "${dest}" 2>/dev/null; then
			_LAYOUT_MOUNTS+=("${dest}")
			log_info "monté ${dev}${sub:+ (${sub})} sur ${dest}"
		else
			log_error "montage impossible : ${dev}${sub:+ (${sub})} sur ${dest} (${fs})"
			return 1
		fi

		# Partition recréée : l'fstab restauré doit porter le nouveau UUID, sinon
		# le système restauré ne redémarrera pas.
		if [[ ${_LAYOUT_STATES[idx]} == taille ]]; then
			local new_spec uuid
			uuid=$(blkid -s UUID -o value -- "${dev}" 2>/dev/null) || uuid=""
			if [[ -n ${uuid} ]]; then
				new_spec="UUID=${uuid}"
			else
				new_spec=${dev}
			fi
			_LAYOUT_REWRITE+=("${_LAYOUT_SPECS[idx]}"$'\t'"${new_spec}")
		fi
	done < <(printf '%s\n' "${order[@]}" | sort -n -k1,1)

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

# layout_rewrite_fstab ETC_DIR — applique les réécritures à l'fstab restauré.
# L'original est conservé en fstab.avant-restauration, et chaque changement est
# annoncé : un fstab modifié en silence serait pire qu'un fstab faux.
layout_rewrite_fstab() {
	local etc=$1
	((${#_LAYOUT_REWRITE[@]})) || return 0
	local fstab="${etc}/fstab"
	local map out old new
	map=$(mktemp "${BSNG_RUN_DIR:-/tmp}/fstabmap.XXXXXX" 2>/dev/null) || return 0
	printf '%s\n' "${_LAYOUT_REWRITE[@]}" >"${map}"

	# En simulation, la réécriture est une intention : on l'annonce même si le
	# fichier n'existe pas encore (rien n'a été restauré).
	if ((${OPT_DRY_RUN:-0} != 0)); then
		while IFS=$'\t' read -r old new; do
			ui_dry "fstab : ${old} → ${new}"
		done <"${map}"
		rm -f -- "${map}"
		return 0
	fi

	if [[ ! -f ${fstab} ]]; then
		log_warn "fstab absent de la cible (${fstab}) : réécriture ignorée"
		rm -f -- "${map}"
		return 0
	fi

	out=$(mktemp "${BSNG_RUN_DIR:-/tmp}/fstabnew.XXXXXX" 2>/dev/null) || {
		rm -f -- "${map}"
		return 0
	}
	# Remplacement du PREMIER champ uniquement : commentaires, options et mise en
	# page de l'fstab restent intacts.
	if ! awk -v mapfile="${map}" '
		BEGIN {
			while ((getline l < mapfile) > 0) {
				split(l, a, "\t")
				new[a[1]] = a[2]
			}
		}
		/^[ \t]*#/ { print; next }
		NF < 1 { print; next }
		{
			match($0, /^[ \t]*[^ \t]+/)
			tok = substr($0, RSTART, RLENGTH)
			rest = substr($0, RSTART + RLENGTH)
			lead = tok
			sub(/[^ \t].*$/, "", lead)
			key = tok
			sub(/^[ \t]+/, "", key)
			if (key in new) printf "%s%s%s\n", lead, new[key], rest
			else print
		}' "${fstab}" >"${out}"; then
		rm -f -- "${out}" "${map}"
		return 1
	fi

	cp -p -- "${fstab}" "${fstab}.avant-restauration" || true
	install -m 0644 -- "${out}" "${fstab}"
	while IFS=$'\t' read -r old new; do
		log_info "fstab réécrit : ${old} → ${new}"
	done <"${map}"
	rm -f -- "${out}" "${map}"
	log_ok "fstab de la destination réécrit (original : fstab.avant-restauration)"
}

# restore_layout FSTAB TARGET [TABLE] [MOUNTS] — décide, annonce, monte si validé.
# MODE (OPT_LAYOUT) : auto | smart | flat.
#   0 = aplatie (assumée), 1 = disposition d'origine en place.
restore_layout() {
	local fstab=$1 target=$2
	local mode=${OPT_LAYOUT:-auto}
	_LAYOUT_TABLE=${3:-}
	_LAYOUT_MOUNTS_TXT=${4:-}

	local scan=0
	layout_scan "${fstab}" || scan=$?

	if ((scan == 2)); then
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
		# Une entrée manquante ou ambiguë : monter les autres produirait un
		# système mi-fidèle, pire qu'un arbre franchement plat et dit.
		local -i i
		local hint
		for ((i = 0; i < ${#_LAYOUT_MPS[@]}; i++)); do
			# Un /dev/mapper/… absent n'est presque jamais « introuvable » : c'est
			# un conteneur qui n'a pas été ouvert.
			hint=""
			case ${_LAYOUT_SPECS[i]} in
			/dev/mapper/*) hint=" — conteneur LUKS/LVM non ouvert ? (cryptsetup open / vgchange -ay)" ;;
			esac
			case ${_LAYOUT_STATES[i]} in
			absent) log_warn "${_LAYOUT_MPS[i]} : ${_LAYOUT_SPECS[i]} introuvable, et aucune partition de même type et taille comparable${hint}" ;;
			ambigu) log_warn "${_LAYOUT_MPS[i]} : plusieurs partitions correspondent — l'outil ne devine pas" ;;
			taille-inconnue) log_warn "${_LAYOUT_MPS[i]} : ${_LAYOUT_SPECS[i]} introuvable, et aucune taille relevée dans ce snapshot${hint}" ;;
			esac
		done
		if [[ ${mode} == smart ]]; then
			die "${EX_PREFLIGHT}" "--layout=smart impossible : voir ci-dessus. Créer la disposition d'abord, ou --layout=flat pour aplatir sciemment."
		fi
		log_warn "restauration aplatie : la disposition d'origine n'est pas reconstituable en l'état"
		return 0
	fi

	if [[ ${mode} == auto ]]; then
		if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
			log_warn "exécution non interactive : restauration aplatie. Utiliser --layout=smart pour restaurer dans la disposition d'origine"
			return 0
		fi
		local q="Monter ces systèmes de fichiers sous ${target} et restaurer dans la disposition d'origine ?"
		local -i i n_rewrite=0
		for ((i = 0; i < ${#_LAYOUT_STATES[@]}; i++)); do
			[[ ${_LAYOUT_STATES[i]} == taille ]] && n_rewrite+=1
		done
		((n_rewrite)) && q+=" ${n_rewrite} partition(s) recréée(s) : leur UUID sera réécrit dans l'fstab de la destination (original conservé)."
		if ! ui_confirm "${q}"; then
			log_warn "restauration aplatie acceptée : ${target} contiendra tout dans un seul système de fichiers"
			return 0
		fi
	fi

	log_info "restauration dans la disposition d'origine"
	layout_mount "${target}" || die "${EX_PREFLIGHT}" "montage de la disposition impossible (voir ci-dessus) ; --layout=flat pour aplatir sciemment"
	return 1
}
