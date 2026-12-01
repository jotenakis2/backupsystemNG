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
#   meta/disks-size.txt  la taille de chaque partition d'origine — informative :
#                        ce n'est PAS elle qui décide, mais le volume de données.
#
# Une partition recréée (UUID neuf) n'est acceptée qu'à deux conditions : même
# type de système de fichiers, et assez de place pour les DONNÉES à écrire (pas
# pour la taille qu'avait la partition d'origine). L'fstab de la destination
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
_LAYOUT_MOUNTS_TXT=""
_LAYOUT_STACK_TXT=""
# Vrai quand la RACINE change de support (UUID neuf, ou correspondance imposée) :
# l'fstab est réécrit, mais la chaîne d'amorçage ne l'est pas — et c'est elle qui
# décide si la machine démarre.
_LAYOUT_ROOT_REWRITTEN=0
# Pile de stockage d'origine, lue dans meta/storage.txt : LVM, LUKS, RAID. Sans
# les volumes, la disposition ne peut pas être reconstituée — le dire avant la
# restauration évite une nuit perdue.
_LAYOUT_STACK=""
_LAYOUT_HAS_LVM=0
_LAYOUT_HAS_LUKS=0
_LAYOUT_HAS_RAID=0

# Ce qui compte n'est PAS la taille de la partition d'origine mais le VOLUME DE
# DONNÉES à écrire : restaurer une racine de 100 Gio qui ne contient que 10 Gio
# dans une partition neuve de 20 Gio est parfaitement légitime. Une partition
# candidate doit donc simplement avoir la place, avec une marge.
LAYOUT_HEADROOM_PCT=${LAYOUT_HEADROOM_PCT:-10}
LAYOUT_MIN_HEADROOM_MB=${LAYOUT_MIN_HEADROOM_MB:-64}
# Planchers par point de montage. Le contenu réel est trompeur : un /boot de
# 30 Mio peut recevoir trois noyaux au premier mkinitcpio venu, et un ESP doit
# absorber un chargeur complet. Les distributions diffèrent d'ailleurs : /boot
# et /boot/efi séparés, ESP seule, ou /boot seule — on ne suppose rien, on
# applique le plancher du point tel que l'fstab le nomme. Un ESP monté sur /boot
# retombe donc sur le plancher de /boot, ce qui est voulu.
LAYOUT_MIN_BOOT_MB=${LAYOUT_MIN_BOOT_MB:-2048}
LAYOUT_MIN_ESP_MB=${LAYOUT_MIN_ESP_MB:-250}
# Type de l'ESP : FAT sous ses variantes.
LAYOUT_ESP_FSTYPES="vfat fat msdos fat32 exfat"
# Correspondance explicite point→périphérique (--layout-map), qui tranche
# toujours : « /boot=/dev/sdb1,/home=/dev/sdc1 ».
declare -gA _LAYOUT_MAP=()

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
		*) ;;
		esac
	done
	printf '%s\n' "${sub}"
}

# layout_entries FSTAB — entrées utiles : « point<TAB>spec<TAB>fs<TAB>options ».
# La racine est conservée quand c'est btrfs (le sous-volume monté sur / doit
# l'être aussi) ; elle est écartée sinon, c'est la cible elle-même.
# Écartés : swap, pseudo-systèmes, réseau, bind.
layout_entries() {
	local fstab=$1 real r_fs r_opts rows
	[[ -r ${fstab} ]] || return 0
	# La liste est lue d'un coup, statut testé : dans `< <(awk …)`, un awk qui
	# échoue en route rendait une liste TRONQUÉE que personne ne pouvait
	# remarquer — le cas est plus bas, et il valait une restauration annoncée
	# fidèle alors qu'elle ne l'était pas.
	rows=$(awk '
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
		}' "${fstab}") || return 1
	while IFS=$'\t' read -r mp spec fs opts; do
		[[ -n ${mp} ]] || continue
		# Les options réelles priment : un fstab peut ne pas porter subvol=,
		# alors que le montage réel le portait.
		real=$(_layout_real "${mp}")
		if [[ -n ${real} ]]; then
			IFS=$'\t' read -r _ _ r_fs r_opts <<<"${real}"
			[[ -n ${r_opts} ]] && opts=${r_opts}
			[[ -z ${fs} || ${fs} == "auto" ]] && fs=${r_fs}
		fi
		printf '%s\t%s\t%s\t%s\n' "${mp}" "${spec}" "${fs}" "${opts}"
	done <<<"${rows}"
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
	*) ;;
	esac
	printf '%s\n' "${dev:-}"
}

# layout_read_stack TABLE — résumé lisible de la pile, et drapeaux.
# lsblk -bno NAME,TYPE,FSTYPE,SIZE,MOUNTPOINT : TYPE vaut disk, part, lvm, crypt,
# raid0/1/…, et MOUNTPOINT dit quel point de montage repose dessus.
layout_read_stack() {
	local table=$1
	_LAYOUT_STACK=""
	_LAYOUT_HAS_LVM=0
	_LAYOUT_HAS_LUKS=0
	_LAYOUT_HAS_RAID=0
	[[ -r ${table} ]] || return 0

	local lvm luks raid
	lvm=$(awk '$2 == "lvm" { printf "%s%s", sep, $1; sep=" " }' "${table}")
	luks=$(awk '$2 == "crypt" { printf "%s%s", sep, $1; sep=" " }' "${table}")
	raid=$(awk '$2 ~ /^raid/ { printf "%s%s", sep, $1; sep=" " }' "${table}")
	[[ -n ${lvm} ]] && _LAYOUT_HAS_LVM=1
	[[ -n ${luks} ]] && _LAYOUT_HAS_LUKS=1
	[[ -n ${raid} ]] && _LAYOUT_HAS_RAID=1

	local -a parts=()
	[[ -n ${lvm} ]] && parts+=("LVM (${lvm})")
	[[ -n ${luks} ]] && parts+=("LUKS (${luks})")
	[[ -n ${raid} ]] && parts+=("RAID (${raid})")
	((${#parts[@]})) || parts+=("simple partitions")
	local IFS=' ; '
	_LAYOUT_STACK="${parts[*]}"
	unset IFS
	return 0
}

# layout_needed_bytes POINT — volume de données à écrire pour ce point de
# montage : la taille du sous-arbre correspondant DANS le snapshot. C'est cette
# valeur qui décide si une partition candidate est assez grande, pas la taille
# que la partition d'origine avait.
layout_needed_bytes() {
	local mp=$1
	[[ -n ${_LAYOUT_SNAPSHOT:-} ]] || return 0
	case ${mp} in
	/) dest_size_bytes "$(repo_rel "${_LAYOUT_SNAPSHOT}")" ;;
	*) dest_size_bytes "$(repo_rel "${_LAYOUT_SNAPSHOT}${mp}")" ;;
	esac
}

# layout_required_bytes POINT FS NEEDED — ce qu'il faut RÉELLEMENT à ce point :
# les données, la marge, et le plancher du point (fat32 pour l'ESP, noyaux pour
# /boot). C'est cette valeur qui filtre les partitions candidates.
layout_required_bytes() {
	local mp=$1 fs=$2 need=${3:-0}
	local -i margin=$((need * LAYOUT_HEADROOM_PCT / 100))
	(((margin) < LAYOUT_MIN_HEADROOM_MB * 1024 * 1024)) && margin=$((LAYOUT_MIN_HEADROOM_MB * 1024 * 1024))
	local -i total=$((need + margin))
	local -i boot_floor=$((LAYOUT_MIN_BOOT_MB * 1024 * 1024))
	local -i esp_floor=$((LAYOUT_MIN_ESP_MB * 1024 * 1024))
	local is_esp=0 t
	for t in ${LAYOUT_ESP_FSTYPES}; do
		[[ ${fs} == "${t}" ]] && is_esp=1
	done
	case ${mp} in
	/boot)
		# ESP monté sur /boot, ou /boot classique : même plancher.
		((total < boot_floor)) && total=${boot_floor}
		;;
	/boot/efi | /efi)
		local -i floor=${esp_floor}
		# Un /boot/efi qui n'est pas en FAT n'est pas un ESP : il porte
		# probablement des noyaux, donc plancher de /boot.
		((is_esp)) || floor=${boot_floor}
		((total < floor)) && total=${floor}
		;;
		*) ;;
	esac
	printf '%s\n' "${total}"
}

# layout_candidates FS REQUIRED — périphériques de même type, non montés, d'au
# moins REQUIRED octets. REQUIRED est déjà la valeur finale (données + marge +
# plancher du point) : ajouter une marge ici la compterait deux fois, et un ESP
# de 256 Mio se ferait refuser pour un plancher de 250.
layout_candidates() {
	local fs=$1 need=${2:-0}
	have_cmd lsblk || return 0
	lsblk -bno NAME,FSTYPE,SIZE,UUID,MOUNTPOINT 2>/dev/null |
		awk -v want="${fs}" -v need="${need}" '
			$2 != want { next }
			$3 + 0 < need { next }
			$5 != "" { next }
			{ print "/dev/" $1 "\t" $3 "\t" $4 }' | sort -n -k2,2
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
	_LAYOUT_REWRITE=()
	_LAYOUT_ROOT_REWRITTEN=0

	local mp spec fs opts dev need cand n_cand entries rc_entries=0
	local -i problems=0
	# Une lecture en échec n'est pas « aucune entrée » : la disposition est alors
	# INCONNUE. Rendre 1 fait conclure « je ne sais pas », là où une liste
	# tronquée aurait fait monter moins de systèmes de fichiers que l'original
	# sans que rien ne le dise.
	entries=$(layout_entries "${fstab}") || rc_entries=$?
	((rc_entries == 0)) || return 1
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

		# UUID inconnu : la partition a-t-elle été recréée ? Même type, assez de
		# place pour les données, UN SEUL candidat — sinon on ne devine pas.
		if [[ -n ${_LAYOUT_MAP[${mp}]:-} ]]; then
			_LAYOUT_DEVS+=("${_LAYOUT_MAP[${mp}]}")
			_LAYOUT_STATES+=("impose")
			continue
		fi
		# Un chemin /dev/… explicite est une DÉSIGNATION, pas une identité : s'il
		# manque, c'est le conteneur qui n'est pas ouvert, et substituer une autre
		# partition serait trahir l'intention. Seuls UUID/LABEL/PARTUUID ouvrent
		# droit à la recherche par capacité.
		if [[ ${spec} == /dev/* ]]; then
			_LAYOUT_DEVS+=("")
			_LAYOUT_STATES+=("absent")
			problems+=1
			continue
		fi
		need=$(layout_needed_bytes "${mp}")
		need=$(layout_required_bytes "${mp}" "${fs}" "${need:-0}")
		cand=$(layout_candidates "${fs}" "${need:-0}")
		n_cand=$(printf '%s' "${cand}" | grep -c . || true)
		if ((n_cand == 1)); then
			_LAYOUT_DEVS+=("$(printf '%s' "${cand}" | cut -f1)")
			_LAYOUT_STATES+=("capacite")
		elif ((n_cand == 0)); then
			_LAYOUT_DEVS+=("")
			_LAYOUT_STATES+=("trop-petit")
			problems+=1
		else
			_LAYOUT_DEVS+=("")
			_LAYOUT_STATES+=("ambigu")
			problems+=1
		fi
	done <<<"${entries}"

	((${#_LAYOUT_MPS[@]})) || return 2
	((problems)) && return 1
	return 0
}

# layout_report — la disposition, en une grille : point, type, périphérique.
# « déjà monté sur … » sortait dans CHAQUE valeur et décalait la colonne : on le
# rassemble dans une ligne d'avertissement, dite une seule fois.
declare -g _LAYOUT_BUSY=()

# Inscrit la réécriture d'fstab pour un point de montage dont la partition a été
# recréée (donc dont l'UUID change). Séparé du montage : un opérateur qui a monté
# la disposition lui-même a droit à la même réécriture, sinon le système restauré
# garde les anciens UUID et ne redémarre pas.
_layout_record_rewrite() { # $1=index
	local idx=$1
	[[ ${_LAYOUT_STATES[idx]} == capacite || ${_LAYOUT_STATES[idx]} == impose ]] || return 0
	local dev=${_LAYOUT_DEVS[idx]}
	local new_spec uuid
	uuid=$(blkid -s UUID -o value -- "${dev}" 2>/dev/null) || uuid=""
	if [[ -n ${uuid} ]]; then
		new_spec="UUID=${uuid}"
	else
		new_spec=${dev}
	fi
	_LAYOUT_REWRITE+=("${_LAYOUT_SPECS[idx]}"$'\t'"${new_spec}")
	[[ ${_LAYOUT_MPS[idx]} == "/" ]] && _LAYOUT_ROOT_REWRITTEN=1
	return 0
}

layout_report() {
	local -i i
	_LAYOUT_BUSY=()
	for ((i = 0; i < ${#_LAYOUT_MPS[@]}; i++)); do
		local dev sub busy
		sub=$(_layout_subvol "${_LAYOUT_OPTS[i]}")
		case ${_LAYOUT_STATES[i]} in
		uuid)
			dev=${_LAYOUT_DEVS[i]}
			busy=$(findmnt -n -o TARGET --source "${dev}" 2>/dev/null | head -1) || busy=""
			[[ -n ${busy} ]] && _LAYOUT_BUSY+=("${busy}")
			[[ -n ${sub} ]] && dev="${dev} · subvolume ${sub}"
			;;
		capacite) dev="${_LAYOUT_DEVS[i]} — different UUID, recognized by its capacity" ;;
		impose) dev="${_LAYOUT_DEVS[i]} (forced by --layout-map)" ;;
		absent) dev="not found: ${_LAYOUT_SPECS[i]} (explicit path, nothing to substitute)" ;;
		trop-petit) dev="no free ${_LAYOUT_FSS[i]} partition of at least $(fmt_bytes "$(layout_required_bytes "${_LAYOUT_MPS[i]}" "${_LAYOUT_FSS[i]}" "$(layout_needed_bytes "${_LAYOUT_MPS[i]}" || echo 0)")")" ;;
		ambigu) dev="several partitions match — --layout-map to decide" ;;
		*) ;;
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
		# La RACINE passe avant tout, avec une clé propre : « / » et « /boot »
		# comptent un seul « / », et à égalité l'ordre de l'fstab décidait — un
		# /boot monté d'abord était alors recouvert par la racine, puis démonté
		# vide. Les données allaient dans le mauvais système de fichiers.
		slashes=${_LAYOUT_MPS[i]//[!\/]/}
		if [[ ${_LAYOUT_MPS[i]} == "/" ]]; then
			order+=("0"$'\t'"${i}")
		else
			order+=("$(( ${#slashes} + 1 ))"$'\t'"${i}")
		fi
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
		# _layout_subvol rend la VALEUR (« /@ ») : l'option de montage est
		# « subvol=/@ », pas le chemin nu. « mount -o /@ » échoue, et le cas 52 ne
		# le voyait pas puisqu'il n'inspectait que le texte du --dry-run.
		[[ -n ${sub} ]] && opt_args=(-o "subvol=${sub}")

		if [[ -n ${sub} ]]; then
			case ${sub_seen} in
			*"|${dev}|${sub}|"*)
				log_error "${mp}: ${dev} subvolume ${sub} mounted twice in this restore"
				return 1
				;;
				*) ;;
			esac
			sub_seen="${sub_seen}|${dev}|${sub}|"
		fi

		busy=$(findmnt -n -o TARGET,OPTIONS --source "${dev}" 2>/dev/null |
			awk -v want="${sub}" 'want == "" || $2 ~ ("subvol=" want "(,|$)") { print $1; exit }') || busy=""
		dest="${target%/}${mp}"
		if [[ -n ${busy} ]]; then
			# Déjà monté LÀ OÙ ON LE VEUT : l'opérateur a préparé la disposition
			# lui-même. Ce n'est pas une erreur, c'est le travail déjà fait — et
			# on ne le démontera pas à la sortie, on ne l'a pas monté.
			if [[ ${busy} == "${dest}" ]]; then
				log_info_row "already mounted" "${dev}${sub:+ (${sub})} on ${dest}"
				_layout_record_rewrite "${idx}"
				continue
			fi
			log_error "${mp}: ${dev}${sub:+ (subvolume ${sub})} is already mounted on ${busy}"
			log_info_row "unmount it" "${busy} — or accept a flattened restore (--layout=flat)"
			return 1
		fi

		mkdir -p -- "${dest}" || return 1
		# Une cible non vide peut contenir « boot -> /boot » : écrire au travers
		# écrirait dans le vrai /boot de la machine, et setcap sur ses binaires.
		# Un lien symbolique DANS la cible détourne l'écriture : une cible non vide
		# contenant « boot -> /boot » ferait écrire dans le vrai /boot de la machine.
		# On inspecte chaque composant du chemin, pas le résultat : readlink -m
		# résout les liens des deux côtés et rendrait la comparaison toujours égale.
		local probe comp
		probe=$(readlink -m -- "${target}") || return 1
		local rel=${mp#/}
		local IFS=/
		for comp in ${rel}; do
			probe="${probe%/}/${comp}"
			if [[ -L ${probe} ]]; then
				log_error "${mp}: ${probe} is a symbolic link — refusing to write through it (symlink in the restore target)"
				unset IFS
				return 1
			fi
		done
		unset IFS
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "mounting ${dev}${sub:+ (subvol=${sub})} on ${dest} (${fs})"
		elif mount -t "${fs}" "${opt_args[@]}" -- "${dev}" "${dest}" 2>/dev/null; then
			_LAYOUT_MOUNTS+=("${dest}")
			log_info "mounted ${dev}${sub:+ (${sub})} on ${dest}"
		else
			log_error "mount failed: ${dev}${sub:+ (${sub})} on ${dest} (${fs})"
			return 1
		fi

		# Partition recréée : l'fstab restauré doit porter le nouveau UUID, sinon
		# le système restauré ne redémarrera pas.
		_layout_record_rewrite "${idx}"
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
		log_warn_row "fstab" "fstab missing from the target (${fstab}): rewrite skipped"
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
		log_info "fstab rewritten: ${old} → ${new}"
	done <"${map}"
	rm -f -- "${out}" "${map}"
	log_ok "destination fstab rewritten (original: fstab.avant-restauration)"
}

# restore_layout FSTAB TARGET [TABLE] [MOUNTS] — décide, annonce, monte si validé.
# MODE (OPT_LAYOUT) : auto | smart | flat.
#   0 = aplatie (assumée), 1 = disposition d'origine en place.
restore_layout() {
	local fstab=$1 target=$2
	local mode=${OPT_LAYOUT:-auto}
	_LAYOUT_SNAPSHOT=${3:-}
	_LAYOUT_MOUNTS_TXT=${4:-}
	_LAYOUT_STACK_TXT=${5:-}

	local scan=0
	layout_scan "${fstab}" || scan=$?

	if ((scan == 2)); then
		log_info "no separate filesystem in the snapshot's fstab: nothing to flatten"
		return 0
	fi

	# Le compte d'un côté, ce qu'il implique de l'autre : la ligne portait les
	# deux et ne se lisait donc ni comme un compte ni comme une conséquence.
	# L'unité est dans la valeur, comme « 4580 entries excluded » : « 6 » seul
	# sous un libellé « filesystems » laissait deviner ce que le 6 comptait.
	log_info_row "original layout" \
		"$(plural "${#_LAYOUT_MPS[@]}" "filesystem" "filesystems")"
	# Pas de ligne « backup format : FILE image » : c'est vrai de TOUS les
	# snapshots, donc ce n'est pas une information sur celui-ci. La conséquence
	# (arbre plat) est dite là où elle se décide : la question du montage, ou
	# l'avertissement quand aucun montage n'est possible.
	layout_read_stack "${_LAYOUT_STACK_TXT}"
	if ((_LAYOUT_HAS_LUKS)); then
		log_warn_row "original storage" "${_LAYOUT_STACK} — recreate the container (cryptsetup luksFormat) and open it BEFORE restoring: the LUKS header is not in the backup"
	elif ((_LAYOUT_HAS_LVM)); then
		log_warn_row "original storage" "${_LAYOUT_STACK} — recreate the volumes (vgcreate/lvcreate) and activate them BEFORE restoring"
		# Le relevé LVM n'existe que dans les snapshots qui le portent : le nommer
		# seulement quand il est là, et dire à quoi il sert — un fichier de plus
		# dont personne ne connaît l'usage ne vaut pas mieux que rien.
		local lvm_txt=""
		if declare -F restore_meta_file >/dev/null; then
			# _LAYOUT_SNAPSHOT désigne l'ARBRE (…/<id>/system) ; meta/ est à
			# côté, dans le dossier du snapshot.
			lvm_txt=$(restore_meta_file "$(dirname -- "${_LAYOUT_SNAPSHOT}")" "meta/lvm/vgs.txt")
		fi
		if [[ -n ${lvm_txt} ]]; then
			rm -f -- "${lvm_txt}"
			log_info_row "LVM metadata" "meta/lvm/ (vgs, pvs, lvs, VG file) — vgcfgrestore takes it; see RESTORE.md"
		fi
	elif ((_LAYOUT_HAS_RAID)); then
		log_warn_row "original storage" "${_LAYOUT_STACK} — recreate the array (mdadm --assemble) and activate it BEFORE restoring"
		local raid_txt=""
		if declare -F restore_meta_file >/dev/null; then
			raid_txt=$(restore_meta_file "$(dirname -- "${_LAYOUT_SNAPSHOT}")" "meta/raid/arrays.txt")
		fi
		if [[ -n ${raid_txt} ]]; then
			rm -f -- "${raid_txt}"
			log_info_row "RAID metadata" "meta/raid/arrays.txt — the exact mdadm --scan line; see RESTORE.md"
		fi
	else
		log_info_row "original storage" "${_LAYOUT_STACK}"
	fi
	layout_report
	# Cas partiel : quelques systèmes de fichiers sont déjà montés ailleurs. On
	# le dit une fois ici, plutôt que dans chaque ligne du tableau.
	if ((${#_LAYOUT_BUSY[@]} > 0)) && ((${#_LAYOUT_BUSY[@]} < ${#_LAYOUT_MPS[@]})); then
		local busy_list
		busy_list=$(printf '%s\n' "${_LAYOUT_BUSY[@]}" | sort -u | paste -sd ', ' -)
		log_warn_row "already mounted" "${busy_list} — unmount them to use the original layout"
	fi
	# Le tableau de la disposition est un bloc : une ligne vide le ferme, sinon
	# l'avertissement d'aplatissement et le premier transfert se collent à sa
	# dernière ligne et le run perd sa respiration.
	ui_blank

	if [[ ${mode} == flat ]]; then
		log_warn_row "layout" "FLATTENED restore requested (--layout=flat): the contents of ${_LAYOUT_MPS[*]} will be written into the target directory, not onto their own partitions"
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
			/dev/mapper/*) hint=" — LUKS/LVM container not open? (cryptsetup open / vgchange -ay)" ;;
			*) ;;
			esac
			case ${_LAYOUT_STATES[i]} in
			absent) log_warn_row "layout ${_LAYOUT_MPS[i]}" "${_LAYOUT_SPECS[i]} not found, and designated by its path — nothing to substitute${hint}" ;;
			trop-petit) log_warn_row "layout ${_LAYOUT_MPS[i]}" "${_LAYOUT_SPECS[i]} not found, and no free ${_LAYOUT_FSS[i]} partition of at least $(fmt_bytes "$(layout_required_bytes "${_LAYOUT_MPS[i]}" "${_LAYOUT_FSS[i]}" "$(layout_needed_bytes "${_LAYOUT_MPS[i]}" || echo 0)")")${hint}" ;;
			ambigu) log_warn_row "layout ${_LAYOUT_MPS[i]}" "several partitions match — the tool does not guess, decide with --layout-map '${_LAYOUT_MPS[i]}=/dev/…'" ;;
			*) ;;
			esac
		done
		if [[ ${mode} == smart ]]; then
			die "${EX_PREFLIGHT}" "--layout=smart impossible: see above. Create the layout first, or --layout=flat to flatten deliberately."
		fi
		log_warn_row "flattened restore" "the original layout cannot be rebuilt as things stand"
		return 0
	fi

	if [[ ${mode} == auto ]]; then
		if ((UI_TTY == 0)) || ! [[ -t 0 ]]; then
			log_warn_row "auto layout" "non-interactive run: flattening — use --layout=smart to restore the original layout"
			return 0
		fi
		# La question doit dire ce que chaque réponse FAIT : « oui » monte chaque
		# système de fichiers sous la cible et y verse les fichiers à leur place
		# d'origine, « non » aplatit tout dans un seul arbre. Et pas un mot sur
		# les UUID quand aucune partition n'est recréée.
		local q="Restore into the original layout (${#_LAYOUT_MPS[@]} filesystems)?"
		local -i i n_rewrite=0
		for ((i = 0; i < ${#_LAYOUT_STATES[@]}; i++)); do
			[[ ${_LAYOUT_STATES[i]} == capacite ]] && n_rewrite+=1
		done
		# Aucun de ces systèmes de fichiers n'est libre ? La question n'a pas
		# d'objet : « oui » échouerait sur « already mounted on / ». Autant le
		# dire avant, plutôt que de faire répondre oui pour rien.
		local -i n_busy=0
		for ((i = 0; i < ${#_LAYOUT_SPECS[@]}; i++)); do
			[[ -n $(findmnt -n -o TARGET --source "${_LAYOUT_SPECS[i]}" 2>/dev/null) ]] && n_busy+=1
		done
		if ((n_busy == ${#_LAYOUT_SPECS[@]})); then
			log_warn_row "flattened restore" \
				"${n_busy} filesystems, all mounted on this machine — unmount them, or use a live medium"
			# Le résultat est connu d'avance : un seul arbre, sans les points de
			# montage. Ce n'est pas la question « disposition d'origine ? », c'est
			# un avertissement à confirmer — et la réponse par défaut est non.
			if ((UI_TTY != 0)) && [[ -t 0 ]] && ((${OPT_YES:-0} == 0)); then
				# La question se détache du bloc au-dessus : une ligne avant, une
				# après. Sans elles, l'invite collait au tableau et la réponse au
				# premier transfert.
				ui_blank
				ui_confirm "Go on anyway? The restore will be FLAT: /home, /boot … become plain directories." no ||
					die "${EX_PREFLIGHT}" "restore cancelled before writing anything"
				ui_blank
			fi
			return 0
		fi
		log_info "yes: each filesystem is mounted under ${target} and filled at its own mount point"
		log_info "no: everything goes into one flat tree, where /home, /boot … become plain directories"
		if ((n_rewrite == 1)); then
			q+=" 1 partition is recreated, so its UUID is rewritten in the restored fstab (the original is kept)."
		elif ((n_rewrite > 1)); then
			q+=" ${n_rewrite} partitions are recreated, so their UUIDs are rewritten in the restored fstab (the original is kept)."
		fi
		if ! ui_confirm "${q}"; then
			log_warn_row "flattened restore accepted" "${target} will hold everything in a single filesystem"
			return 0
		fi
	fi

	log_info "restore into the original layout"
	layout_mount "${target}" || die "${EX_PREFLIGHT}" "cannot mount the layout (see above); --layout=flat to flatten deliberately"
	return 1
}
