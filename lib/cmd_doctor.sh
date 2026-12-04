# shellcheck enable=all
# shellcheck shell=bash
#
# doctor : diagnostic sans effet de bord. Sortie lisible ou JSON.
# Code 0 si tout est vert, EX_PREFLIGHT si au moins un contrôle échoue.

DOC_FAILS=0
DOC_WARNS=0
DOC_ROWS=()

_doc_row() {
	local level=$1 label=$2 detail=$3
	# Un niveau hors vocabulaire ajoutait une ligne que _doc_print ne savait pas
	# rendre : elle disparaissait sans un mot (un « email · test send skipped »
	# n'a jamais été affiché). Le vocabulaire est OK, WARN, FAIL, DEBUG — OK
	# s'écrit INFO à l'écran.
	case ${level} in
	OK | WARN | FAIL | DEBUG) ;;
	*) die "${EX_FAIL}" "_doc_row: unknown level '${level}' (OK, WARN, FAIL, DEBUG)" ;;
	esac
	DOC_ROWS+=("${level}"$'\x1f'"${label}"$'\x1f'"${detail}")
	case ${level} in
	FAIL) DOC_FAILS=$((DOC_FAILS + 1)) ;;
	WARN) DOC_WARNS=$((DOC_WARNS + 1)) ;;
	*) ;;
	esac
}

# Un chemin est-il couvert par une des entrées d'une liste d'exclusion rsync ?
# Les motifs sont évalués simplement : '*' ne traverse pas '/', '**' si. Un
# motif non convertible est considéré comme excluant (prudence : on ne veut pas
# alerter à tort sur un instantané que l'utilisateur a déjà écarté).
_excl_match() {
	local rel=$1 file=$2 line pat re
	# on compare des chemins relatifs homogènes : sans « / » initial
	rel=${rel#/}
	[[ -r ${file} ]] || return 1
	while IFS= read -r line; do
		line=${line%%#*}
		line=${line#"${line%%[![:space:]]*}"}
		line=${line%"${line##*[![:space:]]}"}
		[[ -n ${line} ]] || continue
		# motif ancré : on compare au chemin relatif à la racine du transfert
		pat=${line#/}
		pat=${pat%/}
		# « /.snapshots/* » écarte tout le contenu : le dossier lui-même n'est
		# pas copié. Sans cette règle, doctor signalerait un instantané déjà exclu.
		[[ ${pat} == "${rel}/*" || ${pat} == "${rel}/**" ]] && return 0
		if [[ ${pat} == *"*"* ]]; then
			re=${pat//./\\.}
			re=${re//\*\*/.*}
			re=${re//\*/[^/]*}
			[[ ${rel} =~ ^${re}(/|$) ]] && return 0
		else
			[[ ${rel} == "${pat}" || ${rel} == "${pat}"/* ]] && return 0
		fi
	done <"${file}"
	return 1
}

# Un chemin est-il l'un des arbres de données (partie data) ou sous l'un d'eux ?
_is_source_tree() {
	# Les entrées de DATA_PATHS sont relatives à DATA_ROOT : les comparer brutes
	# à un chemin absolu ne pouvait pas répondre.
	data_covers "$1"
}

# Sous-volumes btrfs sous la racine système : les instantanés (snapper,
# timeshift, création manuelle) sont des sous-volumes. Sauvegardés, ils coûtent
# des heures et de l'espace ; il faut les exclure explicitement, et le dire.
# La promesse du mode « mountpoint », telle que le préflight l'appliquera : un
# volume monté à la destination ou au-dessus, et pas le disque du système. La
# même fonction tranche (`dest_on_mounted_volume`), sinon doctor pourrait se
# déclarer d'accord et le run refuser — ce qui est arrivé.
_doctor_mount_row() {
	local path=$1
	# « || rc=$? » : sous set -e, un prédicat qui renvoie 1 tuerait doctor au
	# lieu de laisser décider la ligne. Le verdict est une donnée, pas une
	# erreur.
	local rc=0
	dest_on_mounted_volume "${path}" || rc=$?
	case ${rc} in
	0)
			# Valeur courte : « — not the system disk » répétait ce que dit déjà le
			# statut OK, et allongeait la ligne au point d'être coupée par un terminal
			# étroit (constaté : « /mnt/serverNFS (autofs » sans parenthèse fermante).
			_doc_row OK "destination · volume" "${DEST_MOUNT_TARGET} (${DEST_MOUNT_FSTYPE:-?})"
		;;
	2)
		_doc_row WARN "destination · volume" "mount table unreadable (findmnt): not checked"
		;;
	*)
		if ((DEST_MOUNT_SAME_ROOT != 0)); then
			_doc_row FAIL "destination · volume" \
				"no volume mounted at ${path} or above it: the destination would land on the system filesystem (DEST_TRANSPORT=mountpoint)"
		else
			_doc_row FAIL "destination · volume" "not on a mounted volume (DEST_TRANSPORT=mountpoint)"
		fi
		;;
	esac
}

# Un partage CIFS/SMB ne peut pas porter un dépôt, quels que soient les droits
# apparents (voir dest_fs_refuses_repository) : doctor doit le dire AVANT la
# première sauvegarde, pas après un restore aux droits faux. Tous transports
# confondus — en ssh, c'est le système de fichiers du SERVEUR qui compte.
_doc_dest_fs() {
	local fs=''
	if [[ $(dest_transport) == ssh ]]; then
		fs=$(dest_remote_fs_type 2>/dev/null) || fs=""
	else
		fs=$(dest_fs_type 2>/dev/null) || fs=""
	fi
	[[ -n ${fs} ]] || return 0
	if dest_fs_refuses_repository "${fs}"; then
		_doc_row FAIL "destination · filesystem" \
			"${fs} stores no owners and the server rewrites the modes (measured 0670 → 0766): every backup will be refused. Use ssh, a NFS mount, or archive --output."
	elif dest_fs_needs_probe "${fs}"; then
		# Le verdict dépend du montage : on mesure ici, comme le préflight.
		if dest_metadata_roundtrip "${DEST_RAW}/.bsng-meta-probe.$$"; then
			_doc_row WARN "destination · filesystem" \
				"${fs}: owners and modes survive (measured), but no xattrs, capabilities or ACLs — no -X, no setcap on restore."
		else
			_doc_row FAIL "destination · filesystem" \
				"${fs} does not keep owners and modes here (measured 0670 / 1234:1234): every backup will be refused. Mount with 'permissions' (ntfs-3g) or use a POSIX filesystem."
		fi
	else
		_doc_row OK "destination · filesystem" "${fs} · owners and ACLs storable"
	fi
}

# Chaîne ssh complète, testée étape par étape. Un run qui échoue à
# l'authentification, au sudo distant ou à la traduction de chemin ne doit pas
# se découvrir au moment de la sauvegarde.
# Annonce de bureau : elle n'existe que pour les runs qu'on ne regarde pas, donc
# un « rien ne partira » est une information, pas un détail. Trois états utiles :
# le mode choisi, le client trouvé et la session à qui parler. Un mode actif sans
# client ou sans session ne casse rien (le run se fait), mais l'annonce promise
# n'arrivera jamais : c'est un WARN, pas un FAIL.
_doc_notify() {
	local mode=${CFG[NOTIFY]:-failure}
	case ${mode} in
	off)
		_doc_row OK "notifications" "off — no desktop announcement"
		return 0
		;;
	failure | always) ;;
	*)
		_doc_row WARN "notifications" "unknown mode '${mode}' (expected failure, always or off)"
		return 0
		;;
	esac
	local client
	if ! client=$(notify_client); then
		_doc_row WARN "notifications" "${mode} — no D-Bus client (notify-send, busctl or gdbus)"
		return 0
	fi
	local -a sess=()
	read -r -a sess <<<"$(notify_session || true)"
	if ((${#sess[@]} < 2)); then
		_doc_row WARN "notifications" "${mode} via ${client} — no graphical session to talk to (nothing will be shown)"
		return 0
	fi
	# Un timer tourne en root : il lui faut en plus runuser et le bus de la
	# session pour traverser. Le dire ici évite de chercher pourquoi une
	# installation par timer se tait alors qu'un run manuel annonce.
	if [[ $(id -u) == 0 ]] && [[ ! -S /run/user/${sess[0]}/bus ]]; then
		_doc_row WARN "notifications" "${mode} via ${client} — no session bus for ${sess[1]} (nothing will be shown)"
		return 0
	fi
	_doc_row OK "notifications" "${mode} via ${client}, session of ${sess[1]}"
}

# Contrôles du canal ssh en mode --user : la seule permission nécessaire côté
# serveur est l'écriture dans le dépôt, et les trois assistants doivent être la
# bonne version dans ~/.local/bin du compte (le run les pousse, et cette ligne
# dit s'il y a quelque chose à pousser).
_doc_user_ssh_helpers() {
	if ! have_cmd ssh; then
		_doc_row FAIL "ssh transport" "ssh is missing on this machine"
		return 0
	fi
	local root=${CFG[SSH_PATH]:-}
	if dest_rsh "test -d $(printf '%q' "${root}") && test -w $(printf '%q' "${root}")" >/dev/null 2>&1; then
		_doc_row OK "ssh transport · repository" "${root} writable by the ssh account"
	else
		_doc_row FAIL "ssh transport · repository" "${root} is not a directory writable by the ssh account on ${CFG[SSH_HOST]}: every run will fail"
	fi
	local dir name src lsum rsum
	dir=$(_dest_helper_src_dir) || {
		_doc_row WARN "ssh transport · helpers" "local helpers not found (share/nas): nothing will be pushed"
		return 0
	}
	local -a missing=() stale=()
	for name in bsng-verify bsng-rmtree bsng-lock; do
		src=${dir}/${name}.sh
		[[ -f ${src} ]] || continue
		lsum=$(sha256sum -- "${src}" 2>/dev/null | awk '{print $1}') || lsum=""
		rsum=$(dest_rsh "sha256sum \"\$HOME/.local/bin/${name}\" 2>/dev/null" 2>/dev/null |
			awk '{print $1}') || rsum=""
		if [[ -z ${rsum} ]]; then
			missing+=("${name}")
		elif [[ ${rsum} != "${lsum}" ]]; then
			stale+=("${name}")
		fi
	done
	if ((${#missing[@]} > 0)) && ((${#stale[@]} > 0)); then
		_doc_row WARN "ssh transport · helpers" "absent (${missing[*]}) or outdated (${stale[*]}): the next run pushes them into ~/.local/bin"
	elif ((${#missing[@]} > 0)); then
		_doc_row WARN "ssh transport · helpers" "not pushed yet (${missing[*]}): the next run installs them in ~/.local/bin"
	elif ((${#stale[@]} > 0)); then
		_doc_row WARN "ssh transport · helpers" "outdated (${stale[*]}): the next run replaces them"
	else
		_doc_row OK "ssh transport · helpers" "bsng-verify, bsng-rmtree and bsng-lock match share/nas"
	fi
	return 0
}

# Un minuteur UTILISATEUR ne part que si le gestionnaire de session du compte
# tourne : soit le compte est ouvert, soit loginctl a autorisé le linger. Sans
# cette ligne, « mes timers n'ont jamais tourné » se découvre des semaines plus
# tard, et le run manuel qui marchait ne dit rien de la cause.
_doc_user_linger() {
	have_cmd loginctl || {
		_doc_row WARN "user timers · lingering" "loginctl missing: timers will only fire while the account is logged in"
		return 0
	}
	local linger=''
	linger=$(loginctl show-user "$(id -un)" -p Linger 2>/dev/null) || linger=""
	case ${linger} in
	Linger=yes)
		_doc_row OK "user timers · lingering" "enabled for $(id -un)"
		;;
	*)
		_doc_row WARN "user timers · lingering" "not enabled: 'schedule install' timers fire only while $(id -un) is logged in (an administrator can run 'loginctl enable-linger $(id -un)')"
		;;
	esac
	return 0
}

_doc_ssh_chain() {
	if [[ $(dest_transport) != ssh ]]; then
		# Nommer le MODE configuré, pas « local » : en `mountpoint` la
		# destination est un système de fichiers monté, souvent réseau. Dire
		# « local » alors que la ligne suivante annonce une lecture « OVER THE
		# NETWORK » se contredisait d'une ligne à l'autre.
		# Le mode, et rien d'autre : la valeur EST le nom du mode. Les lignes
		# ssh qui suivent (ou leur absence) disent déjà s'il y a un canal.
		_doc_row OK "transport" "$(dest_transport)"
		return 0
	fi
	if ! have_cmd ssh; then
		_doc_row FAIL "ssh transport" "ssh command missing"
		return 0
	fi
	local err out
	err=$(mktemp)
	if ! dest_rsh true 2>"${err}"; then
		_doc_row FAIL "ssh transport" "connection refused: $(ui_one_line "$(<"${err}")" | cut -c1-120)"
		rm -f -- "${err}"
		return 0
	fi
	_doc_row OK "ssh transport · connection" "${CFG[SSH_HOST]} reachable"

	local rver=''
	rver=$(dest_rsh "$(dest_rsync_path)" --version 2>/dev/null |
		awk '/^rsync/{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit }}') || rver=''
	if [[ -z ${rver} ]]; then
		_doc_row FAIL "ssh transport · rsync" "refused on ${CFG[SSH_HOST]} (sudo NOPASSWD rule?)"
	elif [[ $(printf '%s\n3.2.3\n' "${rver}" | sort -V | head -1) != "3.2.3" ]]; then
		# `--version` répond, mais --mkpath (3.2.3) échouerait au premier transfert.
		_doc_row FAIL "ssh transport · rsync" "${rver} on ${CFG[SSH_HOST]} is too old for --mkpath (3.2.3 required): every backup will fail"
	else
		if user_mode_on; then
			_doc_row OK "ssh transport · rsync" "${rver}, available to the ssh account (no sudo)"
		else
			_doc_row OK "ssh transport · rsync" "${rver}, available as root"
		fi
	fi

	local remote l r
	remote=$(dest_path "${DEST_REPO}")
	local rc=0
	out=$(dest_rsh_q stat -c %i -- "${remote}" 2>"${err}") || rc=$?
	if ((rc == 0)); then
		r=$(printf '%s\n' "${out}" | awk 'NF { v = $1 } END { print v }')
		l=$(stat -c %i -- "${DEST_REPO}" 2>/dev/null) || l=""
		if [[ -n ${r} && -n ${l} && ${r} != "${l}" ]]; then
			_doc_row FAIL "ssh transport · path" "${remote} (${r}) and ${DEST_REPO} (${l}): not the same tree"
		elif [[ -z ${r} ]]; then
			_doc_row FAIL "ssh transport · path" "${remote} not visible to ${CFG[SSH_HOST]}"
		else
			# L'inode a servi à DÉCIDER que les deux vues désignent le même
			# arbre ; il n'apprend rien à la lecture et n'a pas à être affiché.
			_doc_row OK "ssh transport · path" "${remote}"
		fi
	else
		# 255 : la connexion elle-même a échoué (clé, hôte, réseau).
		if ((rc == 255)); then
			_doc_row FAIL "remote path" "${remote} unreachable: $(ui_last_line "$(<"${err}")" | cut -c1-120)"
		else
			# Le chemin n'existe pas encore : état NORMAL avant la première
			# sauvegarde de cet hôte. Un ERROR ici faisait passer un dépôt
			# neuf pour un dépôt cassé.
			_doc_row WARN "remote path" "${remote} does not exist yet (created by the first backup)"
		fi
	fi
	rm -f -- "${err}"

	# En --user, il n'y a pas de /etc/bsng-rmtree.root à lire : la racine
	# autorisée EST le dépôt, passée par l'appelant, et les trois assistants
	# vivent dans ~/.local/bin du compte, poussés par le run. On contrôle donc
	# ce qui existe vraiment dans ce mode.
	if user_mode_on; then
		_doc_user_ssh_helpers
		return 0
	fi

	# La racine autorisée est un ÉTAT installé, pas un réglage : sans
	# /etc/bsng-rmtree.root, les trois aides refusent (code 4) et le verrou comme
	# les suppressions échouent. La règle sudoers, elle, existe toujours — d'où ce
	# contrôle séparé, sinon doctor donne un feu vert avant une panne certaine.
	if have_cmd ssh; then
		local rroot
		rroot=$(dest_rsh cat /etc/bsng-rmtree.root 2>/dev/null) || rroot=""
		rroot=${rroot//$'\r'/}
		local rel=''
		if [[ -n ${rroot} ]]; then
			rel=$(dest_root_relation "${rroot}" "${CFG[SSH_PATH]}")
		fi
		if [[ -z ${rroot} ]]; then
			# FAIL et non WARN : le message dit lui-même que tout échouera.
			# Un minuteur ou un contrôle automatique qui ne lit que le code
			# de sortie doit voir un échec, pas un feu vert.
			_doc_row FAIL "ssh transport · allowed root" \
				"/etc/bsng-rmtree.root missing on the server: every backup, verify and delete will fail (run 'backupsystem server-setup --apply')"
		else
			case ${rel} in
			same)
				_doc_row OK "ssh transport · allowed root" "${rroot}"
				;;
			wide)
				# Ça MARCHE : les aides acceptent leur racine et tout ce qui est
				# dessous. Seulement elles confinent plus large que le dépôt.
				_doc_row WARN "ssh transport · allowed root" \
					"${rroot} on the server, SSH_PATH is ${CFG[SSH_PATH]}: the helpers allow their whole root, so backups work — but they confine wider than the repository. Run 'backupsystem server-setup --apply' to tighten it to SSH_PATH."
				;;
			*)
				_doc_row FAIL "ssh transport · allowed root" \
					"${rroot} on the server, SSH_PATH is ${CFG[SSH_PATH]}: ${CFG[SSH_PATH]} is NOT under the allowed root, so every lock and deletion will be refused (run 'backupsystem server-setup --apply')"
				;;
			esac
		fi
	fi

	# L'assistant de suppression : sans lui, une suppression de snapshot repasse
	# par NFS et prend des heures. Il refuse un appel vide (code 2) : c'est la
	# réponse attendue, et la preuve que le sudo distant fonctionne.
	if have_cmd ssh; then
		# Deux conditions, et non une : le binaire doit EXISTER et la règle
		# sudoers doit l'autoriser SANS mot de passe. L'ancienne sonde
		# exécutait l'assistant sans argument — or bsng-verify et bsng-rmtree
		# refusent un appel vide, donc un assistant parfaitement installé
		# passait pour absent, et CHECKSUMS pour impossible.
		_doc_helper verify "ssh transport · checksums" "bsng-verify available" \
			"bsng-verify missing or not allowed: CHECKSUMS unavailable over ssh (run 'backupsystem server-setup')"
		_doc_helper lock "ssh transport · lock" "bsng-lock available" \
			"bsng-lock NOT usable without a password: every backup will fail at the lock (run 'backupsystem server-setup --apply')"
		_doc_helper rmtree "ssh transport · deletion" "bsng-rmtree available" \
			"bsng-rmtree missing or not allowed: deletions will go over NFS"
	fi
	return 0
}

_doc_btrfs_snapshots() {
	local src
	src=$(system_source)
	[[ -n ${src} ]] || return 0
	[[ $(stat -f -c %T -- "${src}" 2>/dev/null) == btrfs ]] || return 0
	if ! have_cmd btrfs; then
		_doc_row WARN "btrfs subvolumes" "btrfs-progs missing: snapshots cannot be listed"
		return 0
	fi
	local mnt list
	mnt=$(findmnt -n -o TARGET -T "${src}" 2>/dev/null) || mnt=""
	mnt=$(_last_line "${mnt}")
	[[ -n ${mnt} ]] || return 0
	if ! list=$(btrfs subvolume list -- "${mnt}" 2>/dev/null); then
		# En --user, l'arbre système n'est pas sauvegardé : l'absence de la liste
		# n'est pas un défaut à signaler, c'est une information hors sujet.
		user_mode_on || _doc_row WARN "btrfs subvolumes" "list unreadable (root required)"
		return 0
	fi
	local -a pending=()
	local path abs rel fsroot mntsrc
	fsroot=$(findmnt -n -o FSROOT -T "${src}" 2>/dev/null) || fsroot=""
	fsroot=$(_last_line "${fsroot}")
	fsroot=${fsroot%/}
	mntsrc=$(findmnt -n -o TARGET -T "${src}" 2>/dev/null) || mntsrc=""
	mntsrc=$(_last_line "${mntsrc}")
	while IFS= read -r path; do
		[[ -n ${path} ]] || continue
		# « btrfs subvolume list » donne des chemins depuis la RACINE du système
		# de fichiers (« @ », « @home »), pas depuis le montage. Sans la
		# traduction, /@home serait annoncé comme un instantané de /.
		# findmnt donne « /@ » (avec la barre), btrfs liste « @home » (sans) :
		# les deux formes doivent être ramenées à la même.
		local pre=${fsroot#/}
		if [[ -n ${pre} ]]; then
			[[ ${path} == "${pre}" || ${path} == "${pre}"/* ]] || continue
			rel=${path#"${pre}"}
		else
			rel="/${path#/}"
		fi
		[[ -z ${rel} || ${rel} == / ]] && continue
		[[ ${rel} == /* ]] || rel="/${rel}"
		abs="${src%/}${rel}"
		# un sous-volume monté ailleurs n'est pas dans ce parcours
		[[ -n ${mntsrc} && $(findmnt -n -o TARGET -T "${abs}" 2>/dev/null) == "${mntsrc}" ]] || continue
		# hors du périmètre sauvegardé : rien à dire
		[[ ${src} == / || ${abs} == "${src%/}"/* ]] || continue
		_is_source_tree "${abs}" && continue
		_excl_match "${abs#"${src%/}"}" "${CFG[EXCLUDE_SYSTEM]:-}" && continue
		pending+=("${abs}")
	done < <(printf '%s\n' "${list}" | sed -n 's/.* path //p')
	if ((${#pending[@]} == 0)); then
		_doc_row OK "btrfs snapshots" "subvolumes outside scope or already excluded"
	else
		_doc_row WARN "btrfs snapshots" "$(plural "${#pending[@]}" "unexcluded subvolume"): ${pending[*]} — add them to ${CFG[EXCLUDE_SYSTEM]:-the configuration list}, otherwise they are backed up in full"
	fi
}

# $4 = largeur de la colonne des libellés, calculée par l'appelant sur le
# CONTENU. Elle était figée à 28, et tout libellé plus long (« ssh transport ·
# allowed root » = 30, « dependencies · btrfs metadata » = 29) décalait sa
# valeur d'autant de colonnes : la grille à deux colonnes cessait d'en être une.
_doc_print() {
	local level=$1 label=$2 detail=$3 width=${4:-28}
	case ${level} in
	# même étiquette que le reste de l'outil : la couleur verte porte le verdict
	OK) printf '%s%s%s %s %s\n' "${C_GREEN}" "$(ui_tag_pad INFO)" "${C_RESET}" "$(ui_pad "${label}" "${width}")" "${detail}" ;;
	WARN) printf '%s%s%s %s %s\n' "${C_YELLOW}" "$(ui_tag_pad WARN)" "${C_RESET}" "$(ui_pad "${label}" "${width}")" "${detail}" ;;
	FAIL) printf '%s%s%s %s %s\n' "${C_RED}" "$(ui_tag_pad ERROR)" "${C_RESET}" "$(ui_pad "${label}" "${width}")" "${detail}" ;;
	# DEBUG passe par la MÊME grille : log_debug_row a la sienne (ui_row), donc
	# en --verbose le tableau se cassait en deux largeurs de colonne.
	DEBUG) printf '%s%s%s %s %s\n' "${C_BLUE}" "$(ui_tag_pad DEBUG)" "${C_RESET}" "$(ui_pad "${label}" "${width}")" "${detail}" ;;
	*) ;;
	esac
}

# Un assistant du serveur est utilisable si le fichier existe ET si sudoers
# l'autorise sans mot de passe. `sudo -n -l <chemin>` répond à la seconde
# question sans exécuter le binaire ; `test -x` répond à la première.
_doc_helper() {
	local name=$1 label=$2 ok_msg=$3 ko_msg=$4 path
	case ${name} in
	verify) path=/usr/local/sbin/bsng-verify ;;
	rmtree) path=/usr/local/sbin/bsng-rmtree ;;
	# lock manquait : le premier backup ssh échouait au verrou après un doctor
	# vert. Même règle sudoers, même contrôle.
	lock) path=/usr/local/sbin/bsng-lock ;;
	*) return 1 ;;
	esac
	# `test -x` est INUTILE ici : les assistants sont en 0700 root:root, donc
	# non exécutables par l'utilisateur ssh, et le test échouerait sur une
	# installation parfaite. La règle sudoers, elle, ne peut exister que si le
	# script d'installation l'a écrite — c'est la bonne question.
	if dest_rsh sudo -n -l "${path}" >/dev/null 2>&1; then
		_doc_row OK "${label}" "${ok_msg}"
	else
		_doc_row WARN "${label}" "${ko_msg}"
	fi
}

# Titre de fin, comme en sauvegarde, restauration, list et verify : un run qui
# annonce « start » dit où il s'arrête, y compris quand des contrôles échouent.
_doctor_end_title() {
	ui_blank
	log_title "${BSNG_APP} ${BSNG_VERSION} — end $(now_local)"
	return 0
}

# Une famille de dépendances, et son verdict.
#
# HARD : le socle. Sans l'une de ces commandes, backup/restore/list/prune/verify
#        ne peuvent pas travailler — c'est un échec.
# SOFT : une FONCTION, pas le produit. `zstd` manquant, c'est `archive` qui
#        refuse, pas la sauvegarde ; `rclone` manquant, c'est `push` ; `gum`
#        manquant, c'est `tui`. Les annoncer en échec faisait échouer doctor sur
#        une machine où tout le reste fonctionnait, et le message ne disait pas
#        quelle commande était en cause.
# $1 = libellé, $2 = hard|soft, $3 = conséquence (soft seulement), $4… = commandes.
_doc_deps() {
	local label=$1 kind=$2 consequence=$3
	shift 3 || :
	local -a missing=()
	local cmd path
	for cmd in "$@"; do
		if path=$(command -v -- "${cmd}" 2>/dev/null); then
			((${OPT_VERBOSE:-0} != 0)) && _doc_row DEBUG "${cmd}" "${path}"
		else
			missing+=("${cmd}")
		fi
	done
	if ((${#missing[@]} == 0)); then
		_doc_row OK "${label}" "$(plural "$#" command)" present
	elif [[ ${kind} == hard ]]; then
		_doc_row FAIL "${label}" "missing: ${missing[*]} — nothing works without them"
	else
		_doc_row WARN "${label}" "missing: ${missing[*]} — ${consequence}"
	fi
}

# Envoi d'un message de test, sur demande : `EMAIL` renseigné ne veut pas dire
# « ça marche ». Un MTA absent, un mot de passe refusé ou un `mail` sans
# sendmail ne se voient qu'au premier échec de sauvegarde — c'est-à-dire au
# moment où l'alerte compte. On propose donc UN envoi, jamais automatique :
#   - rien à faire si EMAIL est vide ;
#   - jamais de question sous --json / --quiet (une sortie machine ne s'arrête
#     pas sur un oui/non) ;
#   - hors terminal, `--yes` est la seule façon de déclencher l'essai, et sans
#     lui on l'annonce « skipped » au lieu de faire semblant ;
#   - même ordre que la sauvegarde : la commande configurée, puis bsng-mail.
# Un mailer qui remet à `sendmail` (mail, msmtp, sendmail…) tourne sous sudo avec
# HOME=/root : msmtp ne voit alors ni ~/.config/msmtp/config ni /etc/msmtprc, et
# répond « account default not found: no configuration file available ». Le
# remède tient en un lien, mais c'est un fichier SYSTÈME, et il rend le compte
# de l'utilisateur visible de tous : on le propose, on ne le fait pas.
# $1 = nom du mailer. BSNG_ETC_MSMTPRC existe pour les tests (comme
# BSNG_RMTREE_ROOT) : sans lui, un cas écrirait hors du bac à sable.
_doc_mail_etc() {
	local mailer=$1 etc=${BSNG_ETC_MSMTPRC:-${BSNG_ETC_DIR:-/etc}/msmtprc}
	case ${mailer} in
	mail | mailx | s-nail | sendmail | msmtp | msmtp-mta | ssmtp) ;;
	*) return 0 ;;
	esac
	# Hors root, un lien dans /etc est impossible ; BSNG_ETC_MSMTPRC (tests) leve
	# la garde pour exercer le reste du chemin dans un bac à sable.
	if ((EUID != 0)) && [[ -z ${BSNG_ETC_MSMTPRC:-} ]]; then
		return 0
	fi
	# `-e` est FAUX sur un lien mort : un fichier déjà en place, même cassé, ne se
	# recrée pas — mais un lien qui ne mène nulle part est une panne à dire.
	if [[ -L ${etc} || -e ${etc} ]]; then
		if [[ -L ${etc} && ! -e ${etc} ]]; then
			_doc_row WARN "email · ${etc}" "points to a missing file: $(readlink -- "${etc}")"
		fi
		return 0
	fi
	have_cmd bsng-mail || return 0
	local cfg
	cfg=$(bsng-mail --config-path 2>/dev/null) || cfg=""
	# Un fichier deja en place, ou une cible identique a la source, ne se lie pas.
	[[ -n ${cfg} && ${cfg} != "${etc}" ]] || return 0
	# Un lien ne change pas les droits de sa cible : « devient le compte de tous »
	# était faux, le fichier est en 0600. Ce qui est vrai : root le lit toujours,
	# son propriétaire aussi, les autres reçoivent « permission denied » — donc
	# plus d'envoi pour eux, mais un message qui dit pourquoi.
	local mode
	mode=$(stat -c '%a' -- "${cfg}" 2>/dev/null) || mode="?"
	if ! ui_confirm "Publish ${cfg} as ${etc} for ${mailer} run as root? Mode ${mode} is kept: root and its owner read it, other users get a permission error." no; then
		_doc_row OK "email · ${etc}" "not linked (declined); ${mailer} will fail as root"
		return 0
	fi
	if ln -sfn -- "${cfg}" "${etc}" 2>/dev/null; then
		_doc_row OK "email · ${etc}" "linked to ${cfg}"
	else
		_doc_row WARN "email · ${etc}" "could not create the link (root required, ${etc} writable?)"
	fi
}

_doc_mail_test() {
	local email=${CFG[EMAIL]:-}
	[[ -n ${email} ]] || return 0
	if ((${OPT_JSON:-0} != 0)) || ((${OPT_QUIET:-0} != 0)); then
		return 0
	fi
	if [[ ! -t 0 ]] && ((${OPT_YES:-0} == 0)); then
		_doc_row OK "email · test send" "skipped (no terminal; --yes sends one anyway)"
		return 0
	fi
	if ! ui_confirm "Send a test email to ${email} now?" no; then
		_doc_row OK "email · test send" "skipped (declined)"
		return 0
	fi
	local -a mailcmd=()
	read -r -a mailcmd <<<"${CFG[MAIL_COMMAND]:-mail}"
	# Avant d'envoyer : le mailer saura-t-il seulement lire son compte en root ?
	_doc_mail_etc "${mailcmd[0]##*/}"
	local body
	body=$(mktemp) || return 0
	printf '%s %s on %s: this is a test message sent by "doctor".\n\nNothing is wrong: it only proves the mailer works.\n' \
		"${BSNG_APP}" "${BSNG_VERSION}" "$(uname -n)" >"${body}"
	if _mail_try "backupsystemNG test message" "${body}" "${email}" "${mailcmd[@]}"; then
		_doc_row OK "email · test send" "${email} (via ${mailcmd[0]})"
		rm -f -- "${body}"
		return 0
	fi
	local first=${MAIL_REASON}
	_doc_row WARN "email · test send" "${email} via ${mailcmd[0]}: ${first:-failed}"
	if [[ ${mailcmd[0]} != bsng-mail ]] && have_cmd bsng-mail; then
		if _mail_try "backupsystemNG test message" "${body}" "${email}" bsng-mail; then
			local cfg_path
			cfg_path=$(bsng-mail --config-path 2>/dev/null) || cfg_path=""
			_doc_row OK "email · fallback" \
				"bsng-mail sent the test message${cfg_path:+, account ${cfg_path}}"
			rm -f -- "${body}"
			return 0
		fi
		_doc_row WARN "email · fallback" "bsng-mail also failed: ${MAIL_REASON:-no reason given}"
	fi
	rm -f -- "${body}"
	return 0
}

cmd_doctor() {
	log_title "${BSNG_APP} ${BSNG_VERSION} — start $(now_local)"
	ui_blank
	# Le relevé prend plusieurs secondes (sessions ssh, espace libre, dernier
	# snapshot) et ses lignes ne partent qu'à la fin, largeur alignée : sans ce
	# chrono, la commande restait muette puis tout apparaissait d'un coup.
	ui_ticker_start "checking"

	# Socle : sans l'une de ces commandes, AUCUNE commande ne travaille. Chaque
	# nom a été confronté au code (qui l'appelle, dans quelle fonction) : `nice`
	# est dans _run_prefix, donc chaque rsync ; `mountpoint` dès l'init ; `cksum`
	# nomme les journaux ; `comm` produit changes.txt ; `gzip` compresse ces
	# journaux ; `basename` sert sept fois dans les verbes. Rien n'entre ici sans
	# un appel réel — `nproc` et `touch` en sont sortis pour cette raison.
	_doc_deps "dependencies · core" hard "" \
		rsync findmnt flock sha256sum nice install bash basename mountpoint cksum \
		comm gzip xargs \
		awk sed grep find cat cut sort tr head tail wc stat dirname readlink \
		realpath mkdir rm rmdir cp mv chmod chgrp date df du id uname mktemp \
		ls tee sleep getent
	# Puis une ligne par FONCTION : ce qu'elle perd si la commande manque.
	_doc_deps "dependencies · archive" soft \
		"archive refuses (tar + zstd build the tarball; age encrypts it when AGE_KEY is set; snapshots are unaffected)" tar zstd age
	_doc_deps "dependencies · push" soft \
		"push refuses (rclone uploads; backup and archive unaffected) — https://rclone.org/install/" rclone
	_doc_deps "dependencies · sample" soft \
		"--sample refuses (a random draw needs shuf; normal runs unaffected)" shuf
	_doc_deps "dependencies · tui" soft \
		"'backupsystem tui' refuses (cli commands unaffected) — pacman -S gum, apt install gum, dnf install gum" gum
	_doc_deps "dependencies · schedule" soft \
		"'schedule install' refuses (systemd timers need systemctl)" systemctl
	_doc_deps "dependencies · restore layout" soft \
		"restore --layout, capability restore and the chroot mounts degrade; a flat restore still works" mount umount blkid lsblk setcap
	# `chroot` n'est appelé qu'en un point (cmd_chroot.sh, `chroot -- dir shell`),
	# par le verbe `chroot` et par `restore --chroot` : sa propre ligne, pas
	# mélangé à la restauration de disposition.
	_doc_deps "dependencies · chroot" soft \
		"the chroot subcommand (and restore --chroot) refuses; every other verb is unaffected" chroot
	_doc_deps "dependencies · system metadata" soft \
		"the system snapshot records fewer facts (process list)" ps
	# python3 n'est pas un outil de développement : lib/dest.sh s'en sert pour
	# reprendre le premier plan du terminal, et bsng-mail pour envoyer un
	# rapport. Deux fonctions distinctes, donc deux lignes qui nomment le VERBE
	# (`backup --go-snapshot`), pas un mot générique — « session » ne disait rien.
	# Les deux ont un repli : WARN, jamais FAIL, et hors de la sauvegarde.
	_doc_deps "dependencies · backup --go-snapshot" soft \
		"the session opens only when the descriptors are a terminal (no foreground reclaim); the backup itself ends normally" python3
	_doc_deps "dependencies · bsng-mail" soft \
		"a report cannot be sent with MAIL_COMMAND=bsng-mail (msmtp or mail are unaffected)" python3
	_doc_deps "dependencies · filesystem probe" soft \
		"a FAT/NTFS destination is refused: owners and modes cannot be probed" chown
	# Les lignes conditionnelles : on ne signale une dépendance que si la
	# fonction est RÉELLEMENT atteignable depuis cette configuration, sinon un
	# rapport sur une machine sans SELinux se remplit d'avertissements inutiles —
	# et un lecteur apprend à les ignorer.
	if [[ $(findmnt -n -o FSTYPE / 2>/dev/null) == btrfs ]]; then
		_doc_deps "dependencies · btrfs metadata" soft \
			"the system snapshot records fewer facts (subvolumes and their snapshots)" btrfs
	fi
	if selinux_enabled; then
		_doc_deps "dependencies · selinux restore" soft \
			"SELinux labels are not reapplied (restore says so)" semanage restorecon
	fi
	if [[ $(dest_transport) == ssh ]]; then
		_doc_deps "dependencies · ssh transport" soft \
			"the ssh transport refuses (mountpoint and local are unaffected)" ssh
	fi
	if [[ -n ${CFG[IONICE_ARGS]:-} ]]; then
		_doc_deps "dependencies · throttling" soft \
			"no I/O niceness: IONICE_ARGS is ignored (nice still applies)" ionice
	fi

	if ((BASH_VERSINFO[0] >= 5)); then
		_doc_row OK "bash" "${BASH_VERSION}"
	else
		_doc_row FAIL "bash" "${BASH_VERSION}: version 5 or newer required"
	fi

	if [[ -f $(config_file_path) ]]; then
		_doc_row OK "configuration file" "$(config_file_path)"
		local mode
		mode=$(stat -c '%a' -- "$(config_file_path)")
		# seuls les bits d'écriture groupe/autres sont dangereux
		local others=${mode: -1}
		local group=${mode: -2:1}
		if [[ ${others} =~ [2367] || ${group} =~ [2367] ]]; then
			_doc_row WARN "permissions" "$(config_file_path) is writable by group/others (${mode})"
		else
			_doc_row OK "permissions" "${mode}"
		fi
		CONFIG_SOFT=1
		local rc=0
		config_load "$(config_file_path)" || rc=$?
		CONFIG_SOFT=0
		if ((rc == 0)); then
			_doc_row OK "configuration readable" "${#CFG[@]} keys"
			if config_validate relaxed >/dev/null; then
				# Le verdict est une VALEUR : il occupe la colonne de droite, comme
				# le statut d'un snapshot. « configuration valid » dans l'étiquette
				# laissait la colonne vide sur une ligne qui dit justement oui.
				_doc_row OK "configuration" "valid"
			else
				_doc_row FAIL "configuration" "invalid (run 'backupsystem config check')"
			fi
		else
			_doc_row FAIL "configuration unreadable" "$(config_file_path)"
		fi
	else
		_doc_row FAIL "configuration" "missing: run 'backupsystem init'"
	fi

	if [[ -n ${CFG[DESTINATION]:-} ]] || dest_is_remote; then
		ctx_load soft
		local dest=${DEST_RAW}
		# Le libellé dit DE QUELLE VUE on parle. En ssh, la destination peut
		# n'exister que sur le serveur : une ligne « destination » nue
		# laissait croire à un chemin local, et faisait chercher un montage
		# qui n'a aucune raison d'exister.
		local dlabel="destination"
		if dest_is_remote; then
			if ((${DEST_NO_LOCAL:-0})); then
				dlabel="destination · server (ssh)"
			else
				dlabel="destination · local"
			fi
		fi
		if [[ -d ${dest} ]]; then
			_doc_row OK "${dlabel}" "${dest}"
			[[ $(dest_transport) == mountpoint ]] && _doctor_mount_row "${dest}"
			_doc_dest_fs
		elif dest_is_remote; then
			# Trois états, pas deux : le chemin existe, il n'existe pas, ou le
			# serveur ne répond pas. « missing » pour un serveur injoignable
			# envoie chercher un dossier qui existe peut-être.
			local rrc=0
			dest_rsh_q test -d "${dest}" >/dev/null 2>&1 || rrc=$?
			if ((rrc == 0)); then
				# En transport ssh la racine EST celle du serveur (SSH_PATH) :
				# il n'y a pas de seconde vue à confronter, donc rien à
				# recommander sur DESTINATION — il est ignoré.
				_doc_row OK "${dlabel}" "${dest}"
			elif ((rrc == 255)); then
				_doc_row WARN "${dlabel}" "${dest}: server unreachable, existence not checked"
			else
				_doc_row FAIL "${dlabel}" "missing on ${CFG[SSH_HOST]}: ${dest}"
			fi
		else
			_doc_row FAIL "${dlabel}" "missing: ${dest}"
		fi
		# Coût des empreintes : une information, pas un avertissement. Le nombre
		# n'est pas une promesse — c'est l'ordre de grandeur du calcul, et surtout
		# l'endroit où la lecture a lieu.
		if dest_is_remote; then
			_doc_row OK "checksum cost" "computed and checked on the server disk: nothing over the network"
		else
			case $(dest_transport) in
			mountpoint)
				_doc_row OK "checksum cost" "full read OVER THE NETWORK: takes as long as the snapshot"
				;;
		*)
				_doc_row OK "checksum cost" "full local read (~2 GiB/s; slow disk: less)"
				;;
			esac
		fi
		if dest_is_initialized; then
			# La vue de CETTE machine, pas celle du créateur du dépôt : en ssh on lit le
			# disque du serveur (/dev/sdb1 + UUID), en NFS un export sans UUID. Deux
			# transports, deux points de vue légitimes sur le même dépôt.
			local rec_uuid="" rec_dev="" rec_mount=""
			if dest_view_value fs_uuid >/dev/null 2>&1; then
				rec_uuid=$(dest_view_value fs_uuid) || rec_uuid=""
				rec_dev=$(dest_view_value device) || rec_dev=""
				rec_mount=$(dest_view_value mountpoint) || rec_mount=""
			elif dest_identity_fs && [[ $(dest_identity_value hostname 2>/dev/null || true) == "${HOST_RAW}" ]]; then
				# Dépôt d'avant les vues : son empreinte est celle de cette machine.
				rec_uuid=${ID_FS_UUID}
				rec_dev=${ID_FS_DEVICE}
				rec_mount=${ID_FS_MOUNT}
				_doc_row INFO "filesystem view" "taken from the repository identity (recorded for this host)"
			else
				# Première visite : rien d'enregistré pour cette machine, donc rien à
				# comparer. Le premier run qui écrit enregistrera sa vue.
				if dest_fs_read "${DEST_RAW}"; then
					rec_uuid=${DEST_FS_UUID}
					rec_dev=${DEST_FS_DEVICE}
					rec_mount=${DEST_FS_MOUNT}
					_doc_row WARN "filesystem view" "none recorded for '${HOST_SAFE}' yet: this run's view (${DEST_FS_TYPE} ${DEST_FS_DEVICE}) will be recorded by the first run that writes"
				fi
			fi
			# Le dépôt de CET hôte peut ne pas exister encore (première
			# sauvegarde) : lire le système de fichiers de la racine de la
			# destination, sinon findmnt remonte jusqu'à « / » et compare un
			# disque local à un export NFS — un faux ERROR sur un dépôt neuf.
			local fs_probe=${dest}
			[[ -e ${fs_probe} ]] || fs_probe=${DEST_RAW}
			if dest_fs_read "${fs_probe}"; then
				local cur_uuid=${DEST_FS_UUID} cur_dev=${DEST_FS_DEVICE} cur_mount=${DEST_FS_MOUNT}
				# Le TYPE est nommé partout où la ligne s'appelle « filesystem » :
				# sans lui, elle décrit un périphérique et un point de montage en
				# promettant autre chose.
				local cur_type=${DEST_FS_TYPE:-?}
				if [[ -n ${rec_uuid} ]]; then
					if [[ ${rec_uuid} == "${cur_uuid}" ]]; then
						_doc_row OK "filesystem" "uuid ${cur_uuid} (${cur_type} ${cur_dev} on ${cur_mount})"
					else
						_doc_row FAIL "filesystem" "recorded ${rec_uuid}, found ${cur_uuid:-none} (${cur_type} ${cur_dev} on ${cur_mount})"
					fi
				else
					if [[ ${rec_dev} == "${cur_dev}" ]] &&
						dest_mount_view_ok "${rec_dev}" "${rec_mount}" "${cur_mount}" "${cur_type}"; then
						# NFS, CIFS, tmpfs, exFAT : pas d'UUID de superbloc côté
						# client, l'identité repose sur l'export et son montage
						if [[ ${rec_mount} != "${cur_mount}" ]]; then
							_doc_row OK "filesystem" "${cur_type} ${cur_dev} on ${cur_mount} (same export as recorded on ${rec_mount}; a network export may be mounted anywhere)"
						else
							_doc_row OK "filesystem" "${cur_type} ${cur_dev} on ${cur_mount} (no UUID: checked by device + mount point)"
						fi
					else
						# Deux points de vue du même disque ne se comparent pas :
						# l'identité a été relevée depuis le montage local (NFS), et
						# le transport ssh lit le disque DU SERVEUR. Ce n'est pas une
						# panne, c'est une identité enregistrée sous un autre transport.
						local hint=""
						if [[ $(dest_transport) == ssh ]]; then
							hint=" (identity recorded from the local mount; ssh reads the server disk — re-run 'init --reinit' once)"
						fi
						_doc_row FAIL "filesystem" "recorded ${rec_dev} on ${rec_mount}, found ${cur_type} ${cur_dev} on ${cur_mount}${hint}"
					fi
				fi
				if [[ $(dest_transport) == local ]] && ! dest_is_remote; then
					# Le transport ne dit RIEN du disque : « local » signifie
					# seulement qu'on n'exige pas de volume monté. Une
					# destination sur un second disque déclarée « local » est
					# donc normale — et l'identité enregistrée par init, elle,
					# recopiait le transport dans un champ « kind », d'où un
					# avertissement sur le disque système alors que le disque
					# était un autre. La relation est recalculée ici, sur les
					# systèmes de fichiers réels.
					local root_uuid="" root_dev="" same_root=0
					root_uuid=$(findmnt -no UUID --target / 2>/dev/null) || root_uuid=""
					if [[ -n ${cur_uuid} && -n ${root_uuid} ]]; then
						[[ ${cur_uuid} == "${root_uuid}" ]] && same_root=1
					else
						root_dev=$(findmnt -no SOURCE --target / 2>/dev/null) || root_dev=""
						[[ -n ${cur_dev} && ${cur_dev} == "${root_dev}" ]] && same_root=1
					fi
					if ((same_root != 0)); then
						_doc_row WARN "local destination" "on the same filesystem as / (${cur_type} ${cur_dev} on ${cur_mount}): a system disk failure takes the backups with it"
					else
						_doc_row OK "local destination" "own filesystem (${cur_type} ${cur_dev} on ${cur_mount}), distinct from /: DEST_TRANSPORT=local suits it"
					fi
				fi
			else
				_doc_row FAIL "filesystem" "unreadable for ${dest}"
			fi
		fi
		if dest_is_initialized; then
			# Le schéma compte autant que la présence : `backup` refuse une
			# identité qu'il ne sait pas lire (schema 99), donc un doctor vert
			# serait un feu vert avant un refus certain. Le contrôle est refait
			# ICI, sans appeler dest_verify_identity : celle-ci `die`, et doctor
			# sortait alors en 4 après son seul titre, sans aucune ligne.
			local id_schema='' id_uuid=''
			id_schema=$(dest_identity_value schema 2>/dev/null) || id_schema=''
			id_uuid=$(dest_identity_value uuid 2>/dev/null) || id_uuid=''
			if [[ ${id_schema} != "${BSNG_DEST_SCHEMA}" || -z ${id_uuid} ]]; then
				_doc_row FAIL "identity" \
					"schema ${id_schema:-missing} (expected ${BSNG_DEST_SCHEMA}) or missing uuid: every backup will be refused. Run 'init --reinit'."
			else
				_doc_row OK "identity" "${id_uuid}"
			fi
		else
			_doc_row FAIL "identity" "destination not initialized"
		fi
		local free
		if free=$(dest_free_bytes "${dest}"); then
			_doc_row OK "free space" "$(fmt_bytes "${free}")"
		else
			_doc_row WARN "free space" "unreadable"
		fi
		# En --user il n'y a pas d'arbre système : pas de liste à vouloir.
		if user_mode_on; then
			:
		elif [[ -f ${CFG[EXCLUDE_SYSTEM]} ]]; then
			_doc_row OK "system exclusions" "${CFG[EXCLUDE_SYSTEM]}"
			# /.snapshots copié, c'est N copies du système (snapper) : coût et
			# durée multipliés sans le moindre avertissement.
			if [[ -d /.snapshots ]] && ! grep -qE '^/\.snapshots' "${CFG[EXCLUDE_SYSTEM]}"; then
				_doc_row WARN "system snapshots" "/.snapshots exists and is not excluded from EXCLUDE_SYSTEM: every snapshot would be copied"
			fi
		else
			_doc_row WARN "system exclusions" "missing: ${CFG[EXCLUDE_SYSTEM]}"
		fi
		if [[ -f ${CFG[EXCLUDE_DATA]} ]]; then
			_doc_row OK "data exclusions" "${CFG[EXCLUDE_DATA]}"
		else
			_doc_row WARN "data exclusions" "missing: ${CFG[EXCLUDE_DATA]}"
		fi

		local -a srcs=()
		mapfile -t srcs < <(config_sources)
		local src label
		# un seul arbre = « data path », plusieurs = « data paths »
		if ((${#srcs[@]} > 1)); then
			label="data paths"
		else
			label="data path"
		fi
		for src in "${srcs[@]}"; do
			if [[ -d ${src} ]]; then
				_doc_row OK "${label}" "${src}"
			else
				_doc_row FAIL "${label}" "missing: ${src}"
			fi
		done

		# cohérence : /home exclu du système mais couvert par aucune entrée de
		# DATA_PATHS. L'exclusion de /home ne se lit plus dans la liste
		# EXCLUDE_SYSTEM (le code la calcule) : on interroge la couverture.
		# Nommer ce qui n'est PAS couvert sous /home — compter « /home non couvert »
		# annonçait « rien ne sauvegarde /home » alors que le compte du seul
		# utilisateur l'était, et apprenait à ignorer la ligne.
		# En --user il n'y a pas de partie système : la question « /home est-il
		# couvert autrement » ne se pose pas pour un compte qui n'écrit que son
		# propre home.
		if ! user_mode_on && [[ $(system_source) == "/" ]] && is_true "${CFG[BACKUP_SYSTEM]}" && [[ -d /home ]]; then
			local -a uncovered=() ent
			while IFS= read -r ent; do
				[[ -n ${ent} ]] || continue
				data_covers "${ent}" && continue
				uncovered+=("${ent##*/}")
			done < <(find /home -mindepth 1 -maxdepth 1 ! -name 'lost+found' -print 2>/dev/null | sort)
			if ((${#uncovered[@]} > 0)); then
				_doc_row WARN "/home coverage" "/home stays out of the system part, and nothing covers: ${uncovered[*]}"
			fi
		fi

		if dest_is_initialized; then
			# Deux arbres, deux « latest » : le diagnostic les montre tous les
			# deux — dire « none » parce que l'un est vide serait faux.
			local fam id status display_status wcodes disabled_key
			for fam in "${SNAP_FAMILIES[@]}"; do
				# Un arbre DÉSACTIVÉ par la configuration n'a pas à peser dans le
				# diagnostic : « aucun snapshot système » n'est pas un manque
				# quand BACKUP_SYSTEM=false, c'est la configuration demandée.
				disabled_key=""
				case ${fam} in
				system) is_true "${CFG[BACKUP_SYSTEM]:-true}" || disabled_key=BACKUP_SYSTEM ;;
				data) is_true "${CFG[BACKUP_DATA]:-true}" || disabled_key=BACKUP_DATA ;;
				*) ;;
				esac
				if [[ -n ${disabled_key} ]]; then
					_doc_row OK "${fam} snapshots" "disabled (${disabled_key}=false)"
					continue
				fi
				# Pose explicite : le dernier snapshot de CET arbre.
				SNAP_FAMILY=${fam}
				id=$(snap_latest) || id=""
				if [[ -z ${id} ]]; then
					# Le mode --user n'écrit pas d'arbre système : « aucun snapshot
					# système » y est une absence voulue, pas un défaut à signaler.
					user_mode_on || _doc_row WARN "system latest snapshot" "none"
					continue
				fi
				_doc_row OK "${fam} latest snapshot" "${id}"
				status=$(snap_manifest_get "${id}" STATUS) || status="?"
				display_status=${status}
				if [[ ${status} == "success_warnings" ]]; then
					wcodes=$(snap_manifest_get "${id}" WARNING_CODES) || wcodes=""
					if [[ -n ${wcodes} ]]; then
						display_status="success_warnings (${wcodes})"
					fi
					_doc_row WARN "${fam} latest status" "${display_status}"
				elif [[ ${status} == "success" ]]; then
					_doc_row OK "${fam} latest status" "${display_status}"
				else
					_doc_row WARN "${fam} latest status" "${display_status}"
				fi
			done
		fi

		if [[ -n ${CFG[RCLONE_REMOTE]:-} ]]; then
			if have_cmd rclone; then
				_doc_row OK "rclone" "${CFG[RCLONE_REMOTE]}"
			else
				_doc_row WARN "rclone" "configured but missing"
			fi
		fi
		if [[ -n ${CFG[AGE_KEY]:-} ]]; then
			# Nombre de destinataires = lignes utiles du fichier (commentaires et
			# lignes vides écartés) : c'est la seule chose qui compte pour savoir
			# si une archive reste lisible par quelqu'un d'autre.
			local recipients=0
			recipients=$(grep -cvE '^[[:space:]]*(#|$)' -- "${CFG[AGE_KEY]}" 2>/dev/null) || recipients=0
			if have_cmd age; then
				_doc_row OK "archive · encryption" \
					"age, ${CFG[AGE_KEY]} ($(plural "${recipients}" recipient recipients))"
			else
				_doc_row WARN "archive · encryption" \
					"AGE_KEY is set but age is missing: 'archive' will refuse"
			fi
		fi
		if [[ -n ${CFG[EMAIL]:-} ]]; then
			# L'outil appelle TOUJOURS `$MAIL_COMMAND -s <sujet> <destinataire>`,
			# c'est-à-dire l'interface de mail(1). msmtp, ssmtp et sendmail ne
			# l'ont pas (le sujet va dans les en-têtes) : ils répondent « option
			# invalide -- 's' » au premier envoi, donc on le dit AVANT le run.
			case ${CFG[MAIL_COMMAND]:-mail} in
			msmtp* | ssmtp* | sendmail*)
				_doc_row WARN "email · interface" \
					"'${CFG[MAIL_COMMAND]:-mail}' does not take '-s <subject> <recipient>' (mail(1) interface): it needs a wrapper — 'bsng-mail' sends through the same msmtprc file without one"
				;;
				*) ;;
			esac
			# La commande peut porter ses arguments (« msmtp -a mailjet ») : on teste
			# le premier mot, sinon un outil present est annonce manquant.
			local mailer=${CFG[MAIL_COMMAND]:-mail}
			mailer=${mailer%% *}
			if have_cmd "${mailer}"; then
				_doc_row OK "email" "${CFG[EMAIL]}"
			else
				_doc_row WARN "email" "configured but ${mailer} missing"
			fi
		fi
	fi

	_doc_notify
	_doc_ssh_chain
	# Vivre hors session est une propriété du mode, pas du transport : le
	# contrôle vaut aussi en local et en mountpoint.
	if user_mode_on; then
		_doc_user_linger
	fi
	_doc_btrfs_snapshots

	# Le chrono « checking » tourne PENDANT les contrôles, et son dessinateur
	# redessine la dernière ligne chaque seconde : une question posée là-dessus
	# était effacée aussitôt, et le compteur continuait à tourner pendant que
	# l'utilisateur cherchait où répondre. On l'arrête donc AVANT de demander,
	# et l'essai vit tout à la fin — ses lignes se rangent en dernier dans le
	# tableau, juste avant le verdict.
	ui_ticker_stop
	_doc_mail_test
	if ((${OPT_JSON:-0} != 0)); then
		printf '{"fails":%s,"warns":%s,"checks":[' "${DOC_FAILS}" "${DOC_WARNS}"
		local first=1 row level label detail
		for row in "${DOC_ROWS[@]}"; do
			IFS=$'\x1f' read -r level label detail <<<"${row}"
			# Les lignes DEBUG n'entrent pas dans le JSON : leur nombre dépend
			# de --verbose, et un consommateur n'a pas à voir sa structure varier.
			[[ ${level} == DEBUG ]] && continue
			((first == 1)) || printf ','
			first=0
			printf '{"level":"%s","check":"%s","detail":"%s"}' \
				"$(_doc_json "${level}")" "$(_doc_json "${label}")" "$(_doc_json "${detail}")"
		done
		printf ']}\n'
	else
		# Largeur de la colonne : le maximum des libellés RÉELLEMENT présents,
		# avec un plancher de 28 (l'alignement d'origine) et un plafond à 40.
		local -i label_w=28
		local row lb
		for row in "${DOC_ROWS[@]}"; do
			IFS=$'\x1f' read -r _ lb _ <<<"${row}"
			((${#lb} > label_w)) && label_w=${#lb}
		done
		((label_w > 40)) && label_w=40
		for row in "${DOC_ROWS[@]}"; do
			IFS=$'\x1f' read -r level label detail <<<"${row}"
			_doc_print "${level}" "${label}" "${detail}" "${label_w}"
		done
		# Le verdict dans la MÊME grille que le tableau : une phrase sans
		# étiquette, collée sous des lignes alignées, se lisait comme une note
		# ajoutée après coup. L'étiquette porte la gravité du pire résultat.
		local level=OK
		if ((DOC_FAILS > 0)); then
			level=FAIL
		elif ((DOC_WARNS > 0)); then
			level=WARN
		fi
		printf '\n'
		local verdict
		if ((DOC_FAILS == 0 && DOC_WARNS == 0)); then
			verdict="all passed"
		else
			verdict="$(plural "${DOC_FAILS}" failure failures) · $(plural "${DOC_WARNS}" warning warnings)"
		fi
		_doc_print "${level}" checks "${verdict}" "${label_w}"
	fi
	_doctor_end_title

	if ((DOC_FAILS > 0)); then
		# sortie directe : un 'return' non nul déclencherait le piège ERR
		exit "${EX_PREFLIGHT}"
	fi
	if ((${OPT_STRICT:-0} != 0 && DOC_WARNS > 0)); then
		exit "${EX_PREFLIGHT}"
	fi
	return "${EX_OK}"
}

_doc_json() {
	json_escape "$1"
}
