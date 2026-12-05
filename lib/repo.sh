# shellcheck enable=all
# shellcheck shell=bash
#
# Accès au dépôt : la destination cesse d'être un chemin pour devenir un
# service. Une primitive, deux moteurs :
#   - local / mountpoint : appel système direct, c'est déjà un chemin local ;
#   - ssh : commande sur le serveur, ou rsync quand il faut transporter des
#           octets. AUCUN accès par un montage — c'est la condition pour qu'un
#           point de montage ne soit jamais nécessaire.
#
# Toutes les fonctions prennent des chemins RELATIFS à la racine du dépôt de cet
# hôte (<destination>/<hôte>/). La traduction vers la vue du serveur est faite
# ici une fois pour toutes par repo_rel et dest_target.
#
# Règle : un module ne doit jamais lire ou écrire le dépôt avec un chemin local
# en transport ssh. Passer par ces primitives, sinon le montage redevient une
# dépendance silencieuse.

# Chemin absolu (vue locale) d'un élément du dépôt.
# Deux formes acceptées : un chemin relatif au dépôt de l'hôte (cas courant),
# ou un chemin absolu déjà situé sous DESTINATION (méta, journaux, verrou).
# Sans la seconde, « repo_put "${DEST_META}/identity.json" » atterrirait dans
# <dépôt>/<hôte>/home/… — le chemin absolu recollé au dépôt.
repo_rel() {
	local p=$1
	case ${p} in
	"${DEST_RAW}"/*) printf '%s\n' "${p}" ;;
	/*)
		# Un absolu hors de la destination est une erreur d'appel, pas un
		# chemin relatif : le recoller au dépôt écrirait ailleurs en silence.
		die "${EX_USAGE}" "path outside the destination: ${p} (expected: relative to the repository, or under ${DEST_RAW})"
		;;
	*) printf '%s/%s\n' "${DEST_REPO}" "${p#/}" ;;
	esac
}

# Listing d'un dossier du dépôt, une entrée par ligne : « type<TAB>nom », où
# type vaut d (dossier), f (fichier) ou l (lien). Trié par nom.
# Un dossier absent n'est pas une erreur : le dépôt peut être vide.
# Codes de sortie rsync d'un listing. 23/24 veulent dire « entrée absente ou
# disparue en route » : pour un listing, c'est un dépôt vide ou un dossier qui
# n'existe pas encore. Tout le reste — 255 en tête, c'est ssh — signifie que le
# serveur n'a pas répondu : le transformer en « dépôt vide » ferait prendre une
# panne de réseau pour une destination neuve, et un run écraserait un dépôt
# qu'il n'a pas vu.
_repo_rsync_rc() {
	local rc=$1 what=$2
	case ${rc} in
	0 | 23 | 24) return 0 ;;
	*)
		die "${EX_PREFLIGHT}" "${what}: repository unreachable (rsync code ${rc}, ${CFG[SSH_HOST]:-unknown host}). Check the network and ssh access before retrying."
		;;
	esac
}

repo_list() {
	local rel=$1
	if ! dest_is_remote; then
		local path
		path=$(repo_rel "${rel}")
		[[ -d ${path} ]] || return 0
		find "${path}" -mindepth 1 -maxdepth 1 -printf '%y\t%f\n' 2>/dev/null | sort -k2
		return 0
	fi
	# rsync --list-only traverse le canal rsync root : rien à monter, et les
	# dossiers fermés du dépôt restent listables même pour un utilisateur non
	# root — le listing est fait par le rsync du serveur, qui tourne en root.
	local out rc=0
	out=$(rsync --list-only --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "$(repo_rel "${rel}")")/" 2>/dev/null) || rc=$?
	_repo_rsync_rc "${rc}" "listing of ${rel}"
	printf '%s\n' "${out}" |
		awk 'NF >= 5 {
			name = $NF
			if (name == "." || name == "..") next
			kind = substr($1, 1, 1)
			if (kind == "-") kind = "f"
			else if (kind == "d") kind = "d"
			else kind = "l"
			printf "%s\t%s\n", kind, name
		}' | sort -k2
}

# Identifiants des snapshots VALIDES de l'arbre courant (SNAP_FAMILY) : un
# dossier n'est un snapshot que si son manifeste a été écrit — un run interrompu
# laisse un dossier nu, qui ne doit apparaître ni dans « list », ni dans
# « restore », ni dans la rétention.
#
# L'arbre fait partie du chemin relatif (snapshots/system, snapshots/data) :
# deux snapshots de même identifiant, un par arbre, ne se mélangent jamais.
#
# Une seule requête dans les deux modes. En ssh, le filtre rsync descend
# l'arbre et ne rapporte que les manifestes : un appel, pas un par snapshot.
# (Un motif « snapshots/*/manifest.env » ne servirait à rien : le shell distant
# le développe, mais rsync n'affiche alors que le nom de base, sans le dossier.)
# La liste des snapshots d'un arbre est demandée plusieurs fois par run
# (nettoyage des restes, références) : une seule requête au dépôt suffit.
declare -gA REPO_SNAP_CACHE=()

repo_list_snapshots() {
	local base
	base=$(repo_rel "snapshots/${SNAP_FAMILY}")
	if ! dest_is_remote; then
		[[ -d ${base} ]] || return 0
		shopt -s nullglob
		local f
		for f in "${base}"/*/manifest.env; do
			[[ -f ${f} ]] || continue
			# Le lien `latest` vit DANS l'arbre et mène à un dossier de
			# snapshot : son manifeste répond « oui » au glob. Un snapshot ne
			# s'atteint jamais par un lien.
			if [[ -L ${f%/*} ]]; then
				continue
			fi
			f=${f#"${base}"/}
			printf '%s\n' "${f%%/*}"
		done
		shopt -u nullglob
		return 0
	fi
	# Une seule requête par arbre et par run : la liste est demandée pour le
	# nettoyage des restes, puis pour les références.
	if [[ -n ${REPO_SNAP_CACHE[${SNAP_FAMILY}]+set} ]]; then
		printf '%s\n' "${REPO_SNAP_CACHE[${SNAP_FAMILY}]}"
		return 0
	fi
	local out rc=0
	# Deux niveaux, pas plus : `--include='*/'` faisait descendre rsync dans TOUT
	# l'arbre des snapshots pour y chercher des manifestes — soit, à chaque
	# appel, les 600 000 répertoires d'un snapshot complet à parcourir. Les
	# manifestes sont à la profondeur 2 (`<id>/manifest.env`) : on inclut un
	# seul niveau de dossiers et on coupe tout le reste.
	out=$(rsync --list-only -r --include='/*/' --include='/*/manifest.env' --exclude='*' \
		--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "${base}")/" 2>/dev/null) || rc=$?
	_repo_rsync_rc "${rc}" "listing of snapshots/${SNAP_FAMILY}"
	local names
	names=$(printf '%s\n' "${out}" |
		awk '$NF ~ /\/manifest\.env$/ { sub(/\/manifest\.env$/, "", $NF); print $NF }')
	REPO_SNAP_CACHE[${SNAP_FAMILY}]=${names}
	printf '%s\n' "${names}"
}

repo_dir_exists() {
	local rel=$1
	if ! dest_is_remote; then
		[[ -d $(repo_rel "${rel}") ]]
		return $?
	fi
	rsync --list-only --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "$(repo_rel "${rel}")")/" >/dev/null 2>&1
}

repo_file_exists() {
	local rel=$1
	if ! dest_is_remote; then
		[[ -f $(repo_rel "${rel}") ]]
		return
	fi
	rsync --list-only --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "$(repo_rel "${rel}")")" >/dev/null 2>&1
}

# Dépose un fichier local dans le dépôt. $3 = mode final (600 par défaut).
# Le groupe de logs est appliqué quand LOG_GROUP est défini : les journaux et
# manifestes sont lisibles par ce groupe, jamais les données.
# Liste récursive d'un sous-arbre du dépôt : une ligne par entrée,
# « <taille>\t<chemin relatif au sous-arbre>» pour les fichiers, « - » pour les
# répertoires. Un seul aller-retour en ssh (rsync --list-only), un seul find en
# local — et JAMAIS un parcours du montage.
# Analyse d'une sortie « rsync --list-only -r » : « <taille ou ->\t<chemin> ».
# Partagée par le listing complet et le listing borné, pour qu'ils ne divergent
# pas d'un jour à l'autre.
_repo_parse_listing() {
	awk '
		NF >= 5 {
			name = $5
			if (NF > 5) {
				if (match($0, /[^ ]+ +[^ ]+ +[^ ]+ +[^ ]+ +/)) {
					name = substr($0, RLENGTH + 1)
				}
			}
			if (name == "." || name == "./") next
			if (substr($1, 1, 1) == "d") printf "-\t%s\n", name
			else {
				s = $2
				gsub(/,/, "", s)
				printf "%s\t%s\n", s, name
			}
		}'
}

repo_list_files() {
	local rel=$1
	local target
	target=$(repo_rel "${rel}") || return 1
	if ! dest_is_remote; then
		[[ -d ${target} ]] || return 1
		(
			cd -- "${target}" || exit 1
			find . -mindepth 1 \( -type d -printf '-\t%P\n' \) -o \
				\( -type f -printf '%s\t%P\n' \)
		)
		return
	fi
	local out rc=0
	# LC_ALL=C : sans lui, rsync groupe les tailles (« 1,234 ») et l'arithmétique
	# du plafond d'échantillon casse en silence.
	out=$(LC_ALL=C rsync --list-only -r --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "${target}")/" 2>/dev/null) || rc=$?
	if ((rc != 0)); then
		# 23/24 = chemin absent ; tout le reste est une vraie panne (ssh, droits)
		case ${rc} in
		23 | 24) return 1 ;;
		*) die "${EX_BACKUP}" "cannot read the repository (code ${rc}): $(dest_path "${target}")" ;;
		esac
	fi
	# « drwxr-xr-x 4096 2026/11/21 12:00:00 . » puis « -rw-r--r-- 120 … chemin »
	# Colonnes : perms, taille, date, heure, puis le NOM — qui peut contenir des
	# espaces, donc on reprend la ligne après la quatrième colonne.
	# La taille est rendue SANS séparateur de milliers : rsync groupe les nombres
	# (« 2,081 ») même sous LC_ALL=C, et tout appelant qui additionne ce champ
	# mourrait sur la virgule (verify le faisait).
	_repo_parse_listing <<<"${out}"
}

# Même contrat que repo_list_files, mais borné à une LISTE de chemins : rsync ne
# parcourt que ceux-là. Un arbre système compte 600 000 entrées ; les empreintes
# en couvrent deux mille, et lister tout l'arbre pour en mesurer deux mille
# coûtait plusieurs secondes par snapshot.
repo_list_files_sel() { # $1=rel $2=fichier de chemins (un par ligne)
	local rel=$1 from=$2
	local target
	target=$(repo_rel "${rel}") || return 1
	if ! dest_is_remote; then
		[[ -d ${target} ]] || return 1
		(
			cd -- "${target}" || exit 1
			while IFS= read -r p; do
				[[ -f ${p} ]] || continue
				printf '%s\t%s\n' "$(stat -c %s -- "${p}")" "${p#./}"
			done <"${from}"
		)
		return
	fi
	local out rc=0
	out=$(LC_ALL=C rsync --list-only -r --files-from="${from}" \
		--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "${target}")/" 2>/dev/null) || rc=$?
	if ((rc != 0)); then
		case ${rc} in
		23 | 24) return 1 ;;
		*) die "${EX_BACKUP}" "cannot read the repository (code ${rc}): $(dest_path "${target}")" ;;
		esac
	fi
	_repo_parse_listing <<<"${out}"
}

# rsync sur le canal ssh, bannière du serveur RETENUE.
#
# pam_motd écrit la bannière du serveur sur la sortie d'erreur de CHAQUE
# connexion ; un rsync qui la relaie la fait apparaître en plein milieu de la
# sortie du run — constaté juste après la création de meta/system, c'est-à-dire
# au dépôt du staging. Le texte d'erreur, lui, est conservé : la bannière
# commence par « # », donc elle se trie.
_repo_rsync_quiet() {
	local errf rc=0
	errf=$(mktemp)
	rsync "$@" 2>"${errf}" || rc=$?
	if ((rc != 0)) && [[ -s ${errf} ]]; then
		grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 >&2 || true
	fi
	rm -f -- "${errf}"
	return "${rc}"
}

# Récupère un sous-arbre du dépôt dans un répertoire local (restauration,
# archive) : rsync depuis le serveur, ou copie locale. Les attributs sont
# conservés — c'est la même exigence que pour la sauvegarde.
repo_fetch_tree() {
	local rel=$1 to=$2
	local target
	target=$(repo_rel "${rel}") || return 1
	mkdir -p -- "${to}" || return 1
	if ! dest_is_remote; then
		[[ -d ${target} ]] || return 1
		rsync -aHAX --numeric-ids -- "${target}/" "${to}/" || return $?
		return 0
	fi
	_repo_rsync_quiet -aHAX --numeric-ids --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "${target}")/" "${to}/" || return $?
	return 0
}

# Dépose un ARBRE local dans le dépôt (le dossier meta/, staging d'un snapshot).
# Même contrat que repo_put : copie locale ou rsync root côté serveur.
repo_put_tree() {
	local src=$1 rel=$2
	[[ -d ${src} ]] || return 1
	local target
	target=$(repo_rel "${rel}") || return 1
	if ! dest_is_remote; then
		mkdir -p -- "${target}" || return 1
		cp -a -- "${src}/." "${target}/" || return 1
		if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
			log_share "${target}"
		fi
		return 0
	fi
	local -a args=(-aHAX --numeric-ids --mkpath)
	if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
		args+=(--chown=":${CFG[LOG_GROUP]}")
	fi
	_repo_rsync_quiet "${args[@]}" --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "${src}/" "$(dest_target "${target}")/" || return $?
	return 0
}

# Crée un répertoire DU DÉPÔT (chemin relatif, ou absolu sous la destination).
# Local : mkdir + mode. SSH : le serveur n'a pas à recevoir une nouvelle règle
# sudo — rsync crée les parents manquants (--mkpath) et pose le mode demandé,
# exactement comme pour un fichier.
# $3 = politique de groupe : « share » (défaut) applique LOG_GROUP au dossier —
# c'est ce que fait log_share en local ; « closed » le ferme pour de bon :
# 700 root:root, setgid retiré, IDENTIQUE en local et en ssh.
#
# Pourquoi root:root et pas le groupe des journaux : sous un `closed`, le groupe
# n'a aucun droit (700), donc le setgid ne servirait qu'à donner un groupe aux
# fichiers créés ensuite — des fichiers que personne d'autre que root ne lira.
# Et le laisser implicite produisait deux propriétaires selon le transport : en
# local `mkdir -p` sous un parent setgid héritait du groupe ; en ssh le rsync
# recopiait celui du répertoire temporaire (`root`). Mesuré sur le NAS : le
# `meta/` d'un snapshot sortait en `root:root` et ses enfants en `root:logbkp`.
repo_mkdir() {
	local rel=$1 mode=${2:-700} policy=${3:-share}
	local target
	target=$(repo_rel "${rel}") || return 1
	local -a share=()
	if [[ ${policy} == closed ]]; then
		mode=700
		# root:root n'est demandé QUE si l'on est root : en ssh, `--chown`
		# échouerait sous un autre compte et ferait sortir le rsync en erreur
		# (les cas de test tournent en utilisateur). Hors root, le dépôt
		# appartient de toute façon à qui l'écrit.
		((EUID == 0)) && share=(--chown=root:root)
	elif [[ ${policy} == share && -n ${CFG[LOG_GROUP]:-} ]]; then
		# 2750 et pas 2700 : sans r-x le groupe ne peut pas TRAVERSER le
		# dossier, et un journal livré en 640 root:<groupe> reste hors
		# d'atteinte. Le setgid fait hériter le groupe aux fichiers créés
		# ensuite. En local c'est log_share qui pose ces trois bits ; en ssh le
		# chgrp n'existe pas, c'est le rsync du serveur qui les pose.
		mode=2750
		share=(--chown=":${CFG[LOG_GROUP]}")
	fi
	if ! dest_is_remote; then
		mkdir -p -- "${target}" || return 1
		chmod_exact "${mode}" "${target}" || true
		if [[ ${policy} == closed ]]; then
			# Le pendant du --chown du transport ssh : root:root, si l'on est
			# root. Sans root (cas de test lancé en utilisateur), on garde au
			# moins le mode.
			((EUID == 0)) && chown root:root -- "${target}" 2>/dev/null || true
		elif ((${#share[@]})); then
			log_share "${target}"
		fi
		return 0
	fi
	local tmp rc=0 errf
	local -a attrs=()
	# En transport ssh système le rsync distant est root : il peut poser
	# propriétaire, groupe et dates. En --user le compte n'est pas forcément
	# propriétaire de la RACINE du dépôt (elle peut appartenir à root, cas
	# mesuré) : réclamer ces attributs sur ce seul dossier fait sortir rsync en
	# 23 (« chgrp … Operation not permitted », « failed to set times ») et le run
	# s'arrête alors que les dossiers, eux, sont créés. Les MODES, eux, restent
	# posés par --chmod.
	if user_mode_on; then
		attrs=(--no-owner --no-group --no-times)
	fi
	tmp=$(mktemp -d) || return 1
	errf=$(mktemp) || {
		rm -rf -- "${tmp}"
		return 1
	}
	chmod "${mode}" -- "${tmp}" 2>/dev/null || true
	rsync -a "${attrs[@]}" --mkpath "--chmod=D${mode}" "${share[@]}" \
		--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "${tmp}/" "$(dest_target "${target}")/" 2>"${errf}" || rc=$?
	# La cause est rendue : « cannot create the repository directory » ne dit
	# pas si c'est un droit, un montage absent ou un nom trop long.
	if ((rc != 0)) && [[ -s ${errf} ]]; then
		grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 >&2 || true
	fi
	rm -rf -- "${tmp}" "${errf}"
	return "${rc}"
}

# repo_mkdir_many MODE POLITIQUE CHEMIN... — plusieurs dossiers du dépôt en
# UNE connexion (ssh). Chaque argument est un chemin côté POSTE (DEST_*, dont
# la racine commune DEST_RAW) ; ils sont reproduits dans une arborescence
# miroir locale, poussée par un seul rsync.
#
# Pourquoi : six `repo_mkdir` faisaient six connexions avant la première ligne
# du run — mesuré sur le NAS, plusieurs secondes de console vide. Même capacité
# sudo, même binaire, un aller-retour.
#
# Deux appels restent nécessaires : `--chmod` s'applique à TOUS les dossiers
# d'un transfert, or la charpente partagée (2750, groupe des journaux) et le
# contenu (700) n'ont pas les mêmes droits. En local, la boucle simple suffit.
repo_mkdir_many() {
	local mode=$1 policy=${2:-share}
	shift 2
	local -a paths=("$@")
	local p
	if ! dest_is_remote; then
		for p in "${paths[@]}"; do
			repo_mkdir "${p}" "${mode}" "${policy}" || return 1
		done
		return 0
	fi
	local -a extra=(--chmod="D${mode}") attrs=()
	if [[ ${policy} == closed ]]; then
		# Même règle que repo_mkdir : fermé = 700, root:root si l'on est root.
		extra=(--chmod=D700)
		((EUID == 0)) && extra+=(--chown=root:root)
	elif [[ ${policy} == share && -n ${CFG[LOG_GROUP]:-} ]] && ! user_mode_on; then
		extra=(--chmod=D2750 --chown=":${CFG[LOG_GROUP]}")
	fi
	# Même règle qu'ici au-dessus : en --user, propriétaire, groupe et dates ne
	# sont pas à notre portée sur la racine du dépôt, et un seul refus fait
	# sortir rsync en 23 alors que les dossiers sont créés. Le mode --user ne
	# porte pas de LOG_GROUP (un compte ne crée pas de groupe) : le chgrp tombe
	# donc avec les autres attributs.
	if user_mode_on; then
		attrs=(--no-owner --no-group --no-times)
	fi
	local base=${DEST_RAW%/} tmp rel t
	local -a tops=()
	# Le miroir est construit depuis la racine de la destination : les dossiers
	# ont un ancêtre commun (DEST_META est un frère de DEST_REPO).
	tmp=$(mktemp -d) || return 1
	for p in "${paths[@]}"; do
		rel=${p#"${base}"/}
		if [[ ${rel} == "${p}" ]]; then
			rm -rf -- "${tmp}"
			return 1
		fi
		mkdir -p -- "${tmp}/${rel}"
		# Un rsync par PREMIER composant, jamais sur la racine elle-même :
		# --chmod s'applique aussi au dossier de destination, et la racine du
		# dépôt peut appartenir à un autre compte (créée par l'administrateur du
		# serveur). Le refus y faisait sortir rsync en 23 — « failed to set
		# permissions on "…/." » — alors que nos dossiers, eux, étaient créés, et
		# le run s'arrêtait sur « cannot create the repository skeleton ».
		t=${rel%%/*}
		case " ${tops[*]} " in
		*" ${t} "*) ;;
		*) tops+=("${t}") ;;
		esac
	done
	# Le miroir porte lui-même les droits voulus : `-a` recopie les modes de la
	# source, et `--chmod` ne fait que les corriger ensuite. Sans ce chmod,
	# c'est l'umask du poste qui s'appliquait (mesuré : 700 alice au lieu de
	# 2750 sur la racine du dépôt, dans un cas de test à umask 077).
	find "${tmp}" -type d -exec chmod "${mode}" {} + 2>/dev/null || true
	local rc=0 errf
	errf=$(mktemp) || {
		rm -rf -- "${tmp}"
		return 1
	}
	for t in "${tops[@]}"; do
		rsync -a "${attrs[@]}" "${extra[@]}" --mkpath \
			--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
			-- "${tmp}/${t}/" "$(dest_target "${base}/${t}")/" 2>"${errf}" || rc=$?
		# Même raison que dans repo_mkdir : sans la cause, l'appelant ne peut
		# annoncer que « cannot create the repository skeleton ».
		if ((rc != 0)); then
			if [[ -s ${errf} ]]; then
				grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 >&2 || true
			fi
			break
		fi
	done
	rm -rf -- "${tmp}" "${errf}"
	return "${rc}"
}

repo_put() {
	local src=$1 rel=$2 mode=${3:-600}
	[[ -f ${src} ]] || return 1
	# Avec LOG_GROUP, un fichier du dépôt se lit AUSSI par le groupe : 640, la
	# même règle que la copie locale (log_share) — sans quoi le groupe est posé
	# sans le droit de lecture, et le réglage ne sert à rien.
	if [[ -n ${CFG[LOG_GROUP]:-} && ${mode} == 600 ]]; then
		mode=640
	fi
	local -a args=(-a "--chmod=F${mode}")
	if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
		args+=(--chown=":${CFG[LOG_GROUP]}")
	fi
	if ! dest_is_remote; then
		# Copie locale par « install », pas par rsync : les manifestes et les
		# journaux ne doivent pas dépendre du rsync qui vient d'échouer, ni d'un
		# rsync simulé. C'est la même raison qui fait écrire les journaux en local.
		local dst
		dst=$(repo_rel "${rel}")
		mkdir -p -- "$(dirname -- "${dst}")" || return 1
		install -m "${mode}" -- "${src}" "${dst}" || return 1
		if [[ -n ${CFG[LOG_GROUP]:-} ]]; then
			log_share "${dst}"
		fi
		return 0
	fi
	local errf rc=0
	errf=$(mktemp)
	# --mkpath : le serveur crée les parents manquants. Sans lui, l'ordre des
	# écritures devenait une contrainte (créer le dossier AVANT d'y déposer un
	# fichier) — et une contrainte que le code n'imposait pas.
	rsync "${args[@]}" --mkpath --rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "${src}" "$(dest_target "$(repo_rel "${rel}")")" 2>"${errf}" || rc=$?
	if ((rc != 0)) && [[ -s ${errf} ]]; then
		# la bannière du serveur commence par « # » : trier avant de crier
		grep -v '^#' "${errf}" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -3 >&2 || true
	fi
	rm -f -- "${errf}"
	return "${rc}"
}

# Récupère un élément du dépôt dans un fichier local.
# Rapatrie en UNE session tout ce que les commandes en LECTURE regardent : le
# bordereau du dépôt (identité), un manifeste par snapshot et le lien `latest`
# de chaque arbre. Rien n'est écrit sur le dépôt ; en transport local, la
# fonction ne copie rien et l'appelant lit sur place.
#
# Les filtres sont bornés en profondeur : `--include='*/'` descendrait dans les
# 600 000 répertoires des snapshots (une minute par appel, mesuré).
repo_prefetch_meta() { # $1=répertoire recevant la copie
	local dest=$1
	mkdir -p -- "${dest}" || return 1
	dest_is_remote || return 0
	rsync -a --prune-empty-dirs \
		--include='/.backupsystem/' --include='/.backupsystem/identity.json' \
		--include='/*/' \
		--include='/*/snapshots/' --include='/*/snapshots/*/' \
		--include='/*/snapshots/*/*/' --include='/*/snapshots/*/*/manifest.env' \
		--include='/*/snapshots/*/latest' \
		--exclude='*' \
		--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "${DEST_RAW}/")" "${dest}/" 2>/dev/null
}

repo_get() {
	local rel=$1 dst=$2
	if ! dest_is_remote; then
		[[ -f $(repo_rel "${rel}") ]] || return 1
		cp -f -- "$(repo_rel "${rel}")" "${dst}"
		return
	fi
	rsync -a --no-perms --no-owner --no-group --no-times \
		--rsync-path="$(dest_rsync_path)" -e "$(dest_ssh_cmd)" \
		-- "$(dest_target "$(repo_rel "${rel}")")" "${dst}" 2>/dev/null
}

# Contenu d'un petit fichier du dépôt (manifeste, identité, « latest »).
repo_cat() {
	local rel=$1 tmp rc=0
	tmp=$(mktemp)
	repo_get "${rel}" "${tmp}" || rc=$?
	if ((rc == 0)); then
		cat -- "${tmp}"
	fi
	rm -f -- "${tmp}"
	return "${rc}"
}

# Identifiant du dernier snapshot réussi DE L'ARBRE COURANT (SNAP_FAMILY).
#
# En local, le pointeur « latest » est un lien symbolique relatif à l'arbre :
# il se voit des deux côtés (montage et serveur) et reste navigable à la main.
# En transport ssh, personne ne peut le lire sans monter le dépôt, et le lire
# coûterait une capacité de plus en sudo.
#
# La vérité n'est donc pas le lien : « latest » est PAR DÉFINITION le dernier
# snapshot valide de l'arbre, et snap_latest retombe sur la liste quand le lien
# manque ou ne mène nulle part. Un lien cassé cesse d'être un piège : il n'est
# plus qu'un raccourci d'affichage, réparé au prochain run.
repo_get_latest() {
	local link="${DEST_REPO}/snapshots/${SNAP_FAMILY}/latest"
	if ! dest_is_remote; then
		[[ -L ${link} ]] || return 1
		local target id
		# « readlink -f » résout aussi un lien MORT et sort 0 : sans vérifier
		# que la cible existe, on rendrait un identifiant de snapshot disparu,
		# exactement le bug que « latest = dernier snapshot valide » supprime.
		target=$(readlink -f -- "${link}") || return 1
		[[ -n ${target} ]] || return 1
		id=$(basename -- "${target}")
		repo_dir_exists "snapshots/${SNAP_FAMILY}/${id}" || return 1
		printf '%s\n' "${id}"
		return 0
	fi
	# ssh : pas de lien lisible, pas d'écriture distante inutile.
	return 1
}

# Écrit le raccourci « latest » de l'arbre courant. Silencieux et sans effet en
# ssh : il n'y a rien à raccourcir quand personne ne parcourt le dépôt à la main.
repo_set_latest() {
	local id=$1
	dest_is_remote && return 0
	local tree="${DEST_REPO}/snapshots/${SNAP_FAMILY}"
	mkdir -p -- "${tree}" 2>/dev/null || true
	local tmp="${tree}/.latest.$$"
	# Cible RELATIVE à l'arbre (« <id> », pas « snapshots/system/<id> ») : le
	# dépôt se voit par deux chemins selon la machine (montage /media/NAS/... sur
	# le poste, /srv/backups/data/... sur le serveur). Un lien absolu ne
	# résoudrait que d'un côté et laisserait un lien mort de l'autre.
	ln -sfn -- "${id}" "${tmp}" &&
		mv -Tf -- "${tmp}" "${tree}/latest"
}

# --- verrou du dépôt -------------------------------------------------------
#
# En local, le verrou est un flock : il tombe tout seul avec le processus, ce
# qu'aucun fichier ne sait faire. En ssh, personne ne garde de descripteur
# ouvert d'un bout à l'autre : le verrou est un RÉPERTOIRE créé par mkdir, seule
# opération atomique disponible, et c'est le serveur qui la fait (bsng-lock).

# Prend le verrou distant. 0 pris, 3 déjà tenu, autre : erreur.
repo_lock_take() {
	dest_is_remote || return 0
	if user_mode_on; then
		dest_helpers_ensure
		dest_rsh_quiet "$(dest_helper_cmd bsng-lock acquire "$(dest_path "${DEST_RAW}")")"
		return $?
	fi
	dest_rsh_quiet_q sudo /usr/local/sbin/bsng-lock acquire "$(dest_path "${DEST_RAW}")"
}

# Lève le verrou distant, quel qu'en soit le détenteur. Passe par l'assistant de
# suppression déjà autorisé : inutile d'ouvrir une capacité de plus.
repo_lock_drop() {
	dest_is_remote || return 0
	dest_rm_tree "${DEST_META}/lock"
}

# Fiche du détenteur (pid, hôte, date), ou rien si le verrou n'en a pas.
repo_lock_owner() {
	local rel=${DEST_META}/lock/owner
	if dest_is_remote; then
		repo_cat "${rel}" 2>/dev/null || return 1
		return 0
	fi
	[[ -f ${rel} ]] || return 1
	cat -- "${rel}"
}
