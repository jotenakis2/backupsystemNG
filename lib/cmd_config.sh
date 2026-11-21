# shellcheck enable=all
# shellcheck shell=bash
#
# config : consultation, vérification et modification de la configuration.

cmd_config() {
	local action=${ARGS[0]:-show}

	case ${action} in
	path)
		printf '%s\n' "$(config_file_path)"
		return "${EX_OK}"
		;;
	show)
		config_load
		# La liste vient de config_known_keys : une clé ajoutée au code apparaît
		# ici sans qu'on pense à l'ajouter deux fois (l'oubli de CAP_ROOTS a déjà
		# coûté 24 tests rouges).
		# Colonne resserrée de 5 : les noms de clés tiennent en 30 caractères,
		# une grille de 40 laissait un vide inutile dans un tableau de 90 lignes.
		local -i saved_labelw=${UI_LABELW}
		UI_LABELW=35
		local key value def
		while IFS= read -r key; do
			[[ -n ${key} ]] || continue
			value=${CFG[${key}]:-}
			[[ -n ${value} ]] || value="(défaut)"
			ui_kv "${key}" "${value}"
		done < <(config_listed_keys | sort)
		UI_LABELW=${saved_labelw}
		return "${EX_OK}"
		;;
	help | describe)
		config_load
		# même grille que `config show`
		local -i saved_detail=${UI_LABELW}
		UI_LABELW=35
		local want=${ARGS[1]:-}
		if [[ -n ${want} ]]; then
			if ! config_known_keys | grep -qx -- "${want}"; then
				die "${EX_USAGE}" "clé inconnue : ${want}"
			fi
			ui_kv "clé" "${want}"
			ui_kv "type" "$(config_key_type "${want}")"
			ui_kv "valeur" "${CFG[${want}]:-(défaut)}"
			local desc
			desc=$(config_key_help "${want}" 2>/dev/null) || desc=""
			if [[ -n ${desc} ]]; then
				printf '\n%s\n' "${desc}"
			fi
			return "${EX_OK}"
		fi
		local key
		while IFS= read -r key; do
			ui_row "" "      " "${key}" "$(config_key_type "${key}")"
		done < <(config_listed_keys | sort)
		UI_LABELW=${saved_detail}
		return "${EX_OK}"
		;;
	check)
		config_load
		if config_validate relaxed >/dev/null; then
			ui_ok "configuration valide : $(config_file_path)"
			return "${EX_OK}"
		fi
		ui_err "configuration invalide : $(config_file_path)"
		config_validate relaxed || true
		# sortie directe : un 'return' non nul déclencherait le piège ERR
		exit "${EX_CONFIG}"
		;;
	get)
		local key=${ARGS[1]:-}
		[[ -n ${key} ]] || die "${EX_USAGE}" "clé manquante (config get CLE)"
		config_load
		config_is_known "${key}" || die "${EX_USAGE}" "clé inconnue : ${key}"
		printf '%s\n' "${CFG[${key}]:-}"
		return "${EX_OK}"
		;;
	set)
		# « config set » écrit : c'est une commande qui peut convertir une fois un
		# ancien DEST_TRANSPORT=local (config_migrate_transport).
		export BSNG_CONFIG_MIGRATE=1
		# À ce stade la configuration n'est pas encore chargée : c'est le
		# chargement qui déclenche la migration (drapeau ci-dessus). L'appeler
		# avant aurait lu un CFG vide et n'aurait rien converti.
		config_load "$(config_file_path)"
		local key=${ARGS[1]:-}
		local value=${ARGS[2]:-}
		[[ -n ${key} ]] || die "${EX_USAGE}" "clé manquante (config set CLE VALEUR)"
		require_root
		config_is_known "${key}" || die "${EX_USAGE}" "clé inconnue : ${key}"
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "${key}=\"${value}\" dans $(config_file_path)"
			return "${EX_OK}"
		fi
		config_set "${key}" "${value}"
		ui_ok "${key} mis à jour dans $(config_file_path)"
		return "${EX_OK}"
		;;
	edit)
		require_root
		local editor=${EDITOR:-vi}
		have_cmd "${editor}" || die "${EX_CONFIG}" "éditeur introuvable : ${editor}"
		"${editor}" "$(config_file_path)"
		return "${EX_OK}"
		;;
	*)
		die "${EX_USAGE}" "action inconnue : ${action} (path, show, check, get, set, edit)"
		;;
	esac
}
