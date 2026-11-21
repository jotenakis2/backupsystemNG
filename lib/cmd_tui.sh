# shellcheck enable=all
# shellcheck shell=bash
#
# TUI Gum : menus et actions interactifs. Aucune logique métier ici : chaque
# action appelle la CLI (même processus binaire, mêmes options globales), ce
# qui garantit un comportement identique en ligne de commande et en TUI.
#
# Glyphes Nerd Font activés par défaut ; --ascii ou BSNG_TUI_PLAIN=1 pour un
# terminal sans police patchée.

# --- icônes ---------------------------------------------------------------
_tui_icons() {
	if ((${OPT_ASCII:-0} != 0)) || [[ ${BSNG_TUI_PLAIN:-0} == 1 ]]; then
		TUI_BACKUP="[B]"
		TUI_RESTORE="[R]"
		TUI_SNAPS="[S]"
		TUI_VERIFY="[V]"
		TUI_PRUNE="[X]"
		TUI_ARCHIVE="[A]"
		TUI_CLOUD="[C]"
		TUI_CLOCK="[T]"
		TUI_GEAR="[G]"
		TUI_DOCTOR="[D]"
		TUI_EXIT="[Q]"
		TUI_FULL="[F]"
		TUI_HOME="[H]"
		TUI_META="[M]"
		TUI_ALL="[*]"
		TUI_CHECK="[+]"
		TUI_ERR="[!]"
		TUI_INFO="[i]"
		TUI_ARROW=">"
		TUI_SHIELD="[*]"
	else
		# Font Awesome (plage PUA stable des Nerd Fonts)
		TUI_BACKUP=$'\uf0c7'  # floppy-o
		TUI_RESTORE=$'\uf019' # download
		TUI_SNAPS=$'\uf0a0'   # hdd-o
		TUI_VERIFY=$'\uf058'  # check-circle
		TUI_PRUNE=$'\uf014'   # trash-o
		TUI_ARCHIVE=$'\uf187' # archive
		TUI_CLOUD=$'\uf0ee'   # cloud-upload
		TUI_CLOCK=$'\uf017'   # clock-o
		TUI_GEAR=$'\uf013'    # gear
		TUI_DOCTOR=$'\uf0fa'  # medkit
		TUI_EXIT=$'\uf08b'    # sign-out
		TUI_FULL=$'\uf0a0'    # hdd-o
		TUI_HOME=$'\uf015'    # home
		TUI_META=$'\uf05a'    # info-circle
		TUI_ALL=$'\uf00c'     # check
		TUI_CHECK=$'\uf058'   # check-circle
		TUI_ERR=$'\uf071'     # exclamation-triangle
		TUI_INFO=$'\uf05a'    # info-circle
		TUI_ARROW=$'\uf054'   # chevron-right
		TUI_SHIELD=$'\uf132'  # shield
	fi
}

# --- primitives -----------------------------------------------------------
_tui_header() {
	local title=$1
	gum style --border double --border-foreground 212 --foreground 212 \
		--padding "0 2" --margin "1 0" --bold " ${TUI_SHIELD}  ${title} "
}

_tui_choose() {
	local header=$1
	shift
	gum choose --header "${header}" --height 14 \
		--cursor "${TUI_ARROW} " --cursor.foreground 212 --selected.foreground 212 "$@"
}

_tui_confirm() {
	local question=$1
	local -i default=${2:-0}
	if ((default != 0)); then
		gum confirm --affirmative "Oui" --negative "Non" --default "${question}"
	else
		gum confirm --affirmative "Oui" --negative "Non" "${question}"
	fi
}

_tui_input() {
	local prompt=$1
	local default=${2:-}
	gum input --prompt "${prompt}" --value "${default}" --width 50
}

_tui_pause() {
	printf '\n'
	read -r -p "  ${TUI_INFO}  Entrée pour revenir au menu… " _ || true
	printf '\n'
}

_tui_say() {
	gum style --foreground 245 --padding "0 1" "$@"
}

_tui_ok() {
	gum style --foreground 2 --padding "0 1" "${TUI_CHECK}  $*"
}

_tui_fail() {
	gum style --foreground 1 --padding "0 1" "${TUI_ERR}  $*"
}

# Lance la CLI avec les options globales héritées.
_tui_run() {
	local description=$1
	shift
	local -i rc=0
	"${TUI_BIN}" "${TUI_ARGS[@]}" "$@" || rc=$?
	if ((rc == 0)); then
		printf '\n'
		_tui_ok "${description} : terminé"
	else
		printf '\n'
		_tui_fail "${description} : échec (code ${rc})"
	fi
	return "${rc}"
}

# Lance la CLI et affiche sa sortie dans le pager de gum.
_tui_paged() {
	local tmp
	tmp=$(mktemp)
	local -i rc=0
	"${TUI_BIN}" "${TUI_ARGS[@]}" "$@" >"${tmp}" 2>&1 || rc=$?
	gum pager <"${tmp}"
	rm -f -- "${tmp}"
	if ((rc != 0)); then
		_tui_fail "commande en échec (code ${rc})"
	fi
	return "${rc}"
}

# --- actions --------------------------------------------------------------

_tui_backup() {
	local choice parts tag
	choice=$(_tui_choose "Que faut-il sauvegarder ?" \
		"${TUI_ALL}  Tout (complet + spécifique + métadonnées)" \
		"${TUI_FULL}  Complet + métadonnées" \
		"${TUI_HOME}  Spécifique + métadonnées" \
		"${TUI_FULL}  Complet seul" \
		"${TUI_HOME}  Spécifique seul" \
		"${TUI_META}  Métadonnées seules") || return 0

	case ${choice#*  } in
	"Tout (complet + spécifique + métadonnées)") parts="all" ;;
	"Complet + métadonnées") parts="full,meta" ;;
	"Spécifique + métadonnées") parts="specific,meta" ;;
	"Complet seul") parts="full" ;;
	"Spécifique seul") parts="specific" ;;
	"Métadonnées seules") parts="meta" ;;
	*) return 0 ;;
	esac

	tag=$(_tui_input "Tag (optionnel) : " "") || return 0

	local -a args=(backup --only "${parts}")
	if [[ -n ${tag} ]]; then
		args+=(--tag "${tag}")
	fi
	# CHECKSUMS a trois états : le libellé dit ce que « selon la configuration »
	# veut dire, pour que le choix reste lisible sans ouvrir le fichier.
	local ck
	ck=$(_tui_choose "Empreintes SHA-256 ?" \
		"${TUI_INFO}  Selon la configuration (${CFG[CHECKSUMS]:-false})" \
		"${TUI_VERIFY}  Toutes, pour ce run (--checksums)") || return 0
	case ${ck#*  } in
	"Toutes, pour ce run (--checksums)") args+=(--checksums) ;;
	esac
	if _tui_confirm "Simulation seulement (--dry-run) ?"; then
		args+=(--dry-run)
	fi

	_tui_say "Commande : backupsystem ${args[*]}"
	if ! _tui_confirm "Lancer la sauvegarde ?" 1; then
		return 0
	fi
	_tui_run "sauvegarde" "${args[@]}"
	_tui_pause
}

_tui_restore() {
	local -a ids=()
	mapfile -t ids < <(snap_list | sort -r)
	if ((${#ids[@]} == 0)); then
		_tui_fail "aucun snapshot à restaurer"
		_tui_pause
		return 0
	fi

	local latest=""
	latest=$(snap_latest) || latest=""
	local -a items=()
	local id label
	for id in "${ids[@]}"; do
		label="${TUI_SNAPS}  ${id}"
		if [[ ${id} == "${latest}" ]]; then
			label+=" (latest)"
		fi
		items+=("${label}")
	done

	local choice
	choice=$(_tui_choose "Quel snapshot restaurer ?" "${items[@]}") || return 0
	id=${choice#*  }
	id=${id% (latest)}

	local part_choice part
	part_choice=$(_tui_choose "Quelle partie restaurer ?" \
		"${TUI_ALL}  Tout (complet + métadonnées + spécifique)" \
		"${TUI_FULL}  Complète" \
		"${TUI_HOME}  Spécifique" \
		"${TUI_META}  Additionnelle (métadonnées)") || return 0
	case ${part_choice#*  } in
	"Tout (complet + métadonnées + spécifique)") part="all" ;;
	"Complète") part="full" ;;
	"Spécifique") part="specific" ;;
	"Additionnelle (métadonnées)") part="meta" ;;
	*) return 0 ;;
	esac

	local -a args=(restore --snapshot "${id}" --part "${part}")
	local target=""

	if [[ ${part} == "specific" ]]; then
		local -a srcs=()
		mapfile -t srcs < <(config_sources)
		if ((${#srcs[@]} == 0)); then
			_tui_fail "aucune source spécifique configurée"
			_tui_pause
			return 0
		fi
		if ((${#srcs[@]} > 1)); then
			local src_choice
			src_choice=$(_tui_choose "Quelle source ?" "${srcs[@]}") || return 0
			args+=(--source "${src_choice}")
		fi
	fi

	if [[ ${part} == "all" ]]; then
		_tui_say "Restauration vers les dossiers configurés (${CFG[RESTORE_DIR_ROOT]}, ${CFG[RESTORE_DIR_SPECIFIC]})"
	else
		case ${part} in
		full) target=${CFG[RESTORE_DIR_ROOT]} ;;
		specific) target=${CFG[RESTORE_DIR_SPECIFIC]} ;;
		meta) target=${CFG[RESTORE_DIR_ROOT]}/root ;;
		esac
		target=$(_tui_input "Dossier de restauration : " "${target}") || return 0
		args+=(--to "${target}")
	fi

	if _tui_confirm "Créer le dossier de restauration s'il manque ?"; then
		args+=(--mkdir)
	fi

	_tui_say "Commande : backupsystem ${args[*]}"
	if ! _tui_confirm "Restaurer maintenant ?"; then
		return 0
	fi
	_tui_run "restauration" "${args[@]}"
	_tui_pause
}

_tui_snapshots() {
	local -a rows=()
	local id status size files mark latest
	latest=$(snap_latest) || latest=""
	while IFS= read -r id; do
		status=$(snap_manifest_get "${id}" STATUS) || status="?"
		size=$(snap_size_bytes "${id}") || size=0
		files=$(snap_manifest_get "${id}" FILES) || files="?"
		mark=""
		if [[ ${id} == "${latest}" ]]; then
			mark="oui"
		fi
		rows+=("${id},${status},$(fmt_bytes "${size}"),${files},${mark}")
	done < <(snap_list | sort -r)

	if ((${#rows[@]} == 0)); then
		_tui_say "Aucun snapshot dans ${SNAP_ROOT}"
		_tui_pause
		return 0
	fi

	printf '%s\n' "SNAPSHOT,STATUT,TAILLE,FICHIERS,LATEST" "${rows[@]}" |
		gum table --separator , || true
	_tui_pause
}

_tui_verify() {
	local -a ids=()
	mapfile -t ids < <(snap_list | sort -r)
	if ((${#ids[@]} == 0)); then
		_tui_fail "aucun snapshot à vérifier"
		_tui_pause
		return 0
	fi

	local -a items=()
	local id
	for id in "${ids[@]}"; do
		items+=("${TUI_SNAPS}  ${id}")
	done

	local choice
	choice=$(_tui_choose "Quel snapshot vérifier ?" "${items[@]}") || return 0
	id=${choice#*  }

	# Le contrat de verify : l'intégrité est le DÉFAUT, --health est le contrôle
	# léger. Le menu suit cet ordre, et ne propose plus --checksums qui n'existe
	# plus côté verify (il faisait doublon avec le défaut).
	local mode
	mode=$(_tui_choose "Quel niveau de contrôle ?" \
		"${TUI_VERIFY}  Intégrité : empreintes SHA-256" \
		"${TUI_VERIFY}  Intégrité, 200 empreintes" \
		"${TUI_INFO}  Structure + lisibilité (--health)") || return 0

	local -a args=(verify --snapshot "${id}")
	case ${mode#*  } in
	"Intégrité, 200 empreintes") args+=(--sample 200) ;;
	"Structure + lisibilité (--health)") args+=(--health) ;;
	esac

	_tui_run "vérification" "${args[@]}"
	_tui_pause
}

_tui_prune() {
	local last daily weekly monthly
	last=$(_tui_input "Garder les N derniers : " "${CFG[KEEP_LAST]}") || return 0
	daily=$(_tui_input "Garder un par jour sur N jours : " "${CFG[KEEP_DAILY]}") || return 0
	weekly=$(_tui_input "Garder un par semaine sur N semaines : " "${CFG[KEEP_WEEKLY]}") || return 0
	monthly=$(_tui_input "Garder un par mois sur N mois : " "${CFG[KEEP_MONTHLY]}") || return 0

	local -a policy=(
		--keep-last "${last}"
		--keep-daily "${daily}"
		--keep-weekly "${weekly}"
		--keep-monthly "${monthly}"
	)

	_tui_say "Aperçu des suppressions :"
	_tui_paged prune "${policy[@]}" --dry-run --yes
	if ! _tui_confirm "Appliquer ces suppressions ?"; then
		return 0
	fi
	_tui_run "élagage" prune "${policy[@]}" --yes
	_tui_pause
}

_tui_archive() {
	local -a ids=()
	mapfile -t ids < <(snap_list | sort -r)
	if ((${#ids[@]} == 0)); then
		_tui_fail "aucun snapshot à archiver"
		_tui_pause
		return 0
	fi

	local -a items=()
	local id
	for id in "${ids[@]}"; do
		items+=("${TUI_SNAPS}  ${id}")
	done
	local choice
	choice=$(_tui_choose "Quel snapshot archiver ?" "${items[@]}") || return 0
	id=${choice#*  }

	local out
	out=$(_tui_input "Dossier de sortie : " "${CFG[ARCHIVE_DIR]:-${DEST_RAW}}") || return 0

	_tui_say "Archive : ${out}/${HOST_SAFE}-${id}.tar.zst"
	if ! _tui_confirm "Créer l'archive ?"; then
		return 0
	fi
	_tui_run "archive" archive --snapshot "${id}" --output "${out}"
	_tui_pause
}

_tui_push() {
	local remote
	remote=$(_tui_input "Remote rclone : " "${CFG[RCLONE_REMOTE]:-}") || return 0
	if [[ -z ${remote} ]]; then
		_tui_fail "aucun remote rclone configuré"
		_tui_pause
		return 0
	fi

	local dir
	dir=${CFG[ARCHIVE_DIR]:-${DEST_RAW}}
	local -a archives=()
	mapfile -t archives < <(find "${dir}" -maxdepth 1 -type f -name '*.tar.zst' -printf '%f\n' 2>/dev/null | sort)
	if ((${#archives[@]} == 0)); then
		_tui_fail "aucune archive dans ${dir} (utiliser Archiver d'abord)"
		_tui_pause
		return 0
	fi

	local -a items=()
	local archive
	for archive in "${archives[@]}"; do
		items+=("${TUI_ARCHIVE}  ${archive}")
	done
	local choice
	choice=$(_tui_choose "Quelle archive envoyer ?" "${items[@]}") || return 0
	archive=${choice#*  }

	_tui_say "Envoi de ${archive} vers ${remote}"
	if ! _tui_confirm "Lancer le transfert ?"; then
		return 0
	fi
	_tui_run "transfert" push --archive "${dir}/${archive}" --remote "${remote}"
	_tui_pause
}

_tui_schedule() {
	local action
	action=$(_tui_choose "Planification systemd" \
		"${TUI_CLOCK}  État des timers" \
		"${TUI_INFO}  Aperçu des unités" \
		"${TUI_CLOCK}  Installer / mettre à jour" \
		"${TUI_PRUNE}  Supprimer la planification") || return 0

	case ${action#*  } in
	"État des timers")
		_tui_paged schedule status
		;;
	"Aperçu des unités")
		_tui_paged schedule show
		;;
	"Installer / mettre à jour")
		local time
		time=$(_tui_input "Heure quotidienne (HH:MM) : " "02:00") || return 0
		local prune
		prune=$(_tui_input "Élagage (OnCalendar) : " "Sun *-*-* 04:00:00") || return 0
		local -a args=(schedule install --daily "${time}" --prune-calendar "${prune}")
		if _tui_confirm "Sans élagage planifié ?"; then
			args+=(--no-prune)
		fi
		_tui_say "Commande : backupsystem ${args[*]}"
		if ! _tui_confirm "Installer la planification ?"; then
			return 0
		fi
		_tui_run "planification" "${args[@]}"
		;;
	"Supprimer la planification")
		if ! _tui_confirm "Désactiver et supprimer les timers backupsystemNG ?"; then
			return 0
		fi
		_tui_run "suppression de la planification" schedule remove
		;;
	esac
	_tui_pause
}

_tui_config() {
	local action
	action=$(_tui_choose "Configuration" \
		"${TUI_INFO}  Afficher" \
		"${TUI_VERIFY}  Vérifier" \
		"${TUI_GEAR}  Éditer") || return 0

	case ${action#*  } in
	"Afficher")
		_tui_paged config show
		;;
	"Vérifier")
		_tui_run "vérification de la configuration" config check
		;;
	"Éditer")
		_tui_run "édition de la configuration" config edit
		;;
	esac
	_tui_pause
}

_tui_doctor() {
	_tui_paged doctor
	_tui_pause
}

# --- boucle principale ----------------------------------------------------
_tui_menu() {
	local -a items=(
		"${TUI_BACKUP}  Sauvegarder"
		"${TUI_RESTORE}  Restaurer"
		"${TUI_SNAPS}  Snapshots"
		"${TUI_VERIFY}  Vérifier"
		"${TUI_PRUNE}  Élaguer"
		"${TUI_ARCHIVE}  Archiver"
		"${TUI_CLOUD}  Envoyer vers le cloud"
		"${TUI_CLOCK}  Planification"
		"${TUI_GEAR}  Configuration"
		"${TUI_DOCTOR}  Diagnostic"
		"${TUI_EXIT}  Quitter"
	)
	while true; do
		_tui_header "${BSNG_APP} ${BSNG_VERSION} — ${HOST_SAFE}"
		local choice
		choice=$(_tui_choose "Que faire ?" "${items[@]}") || break
		case ${choice#*  } in
		"Sauvegarder") _tui_backup ;;
		"Restaurer") _tui_restore ;;
		"Snapshots") _tui_snapshots ;;
		"Vérifier") _tui_verify ;;
		"Élaguer") _tui_prune ;;
		"Archiver") _tui_archive ;;
		"Envoyer vers le cloud") _tui_push ;;
		"Planification") _tui_schedule ;;
		"Configuration") _tui_config ;;
		"Diagnostic") _tui_doctor ;;
		"Quitter") break ;;
		*) ;;
		esac
	done
	_tui_say "À bientôt."
}

# --- point d'entrée -------------------------------------------------------
cmd_tui() {
	if [[ ! -t 0 || ! -t 1 ]]; then
		die "${EX_USAGE}" "la TUI nécessite un terminal interactif (stdin et stdout)."
	fi
	need_cmd gum

	if ((EUID != 0)) && [[ ${BSNG_TESTING:-0} != 1 ]]; then
		local -a re=("${BSNG_BIN_DIR}/backupsystem")
		if [[ -n ${OPT_CONFIG:-} ]]; then
			re+=(--config "$(realpath -m -- "${OPT_CONFIG}")")
		fi
		if ((${OPT_CONFIG_DIR_SET:-0} != 0)); then
			re+=(--config-dir "${BSNG_CONFIG_DIR}")
		fi
		if ((${OPT_NO_COLOR:-0} != 0)); then
			re+=(--no-color)
		fi
		if ((${OPT_ASCII:-0} != 0)); then
			re+=(--ascii)
		fi
		re+=(tui)
		if ! have_cmd pkexec; then
			die "${EX_CONFIG}" "la TUI doit tourner en root (pkexec introuvable)."
		fi
		exec pkexec "${re[@]}"
	fi

	ctx_load
	TUI_BIN=$(schedule_binary)
	TUI_ARGS=()
	if [[ -n ${OPT_CONFIG:-} ]]; then
		TUI_ARGS+=(--config "${OPT_CONFIG}")
	fi
	if ((${OPT_CONFIG_DIR_SET:-0} != 0)); then
		TUI_ARGS+=(--config-dir "${BSNG_CONFIG_DIR}")
	fi

	_tui_icons
	_tui_menu
	return "${EX_OK}"
}
