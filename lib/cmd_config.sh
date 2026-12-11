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
		local key value
		while IFS= read -r key; do
			[[ -n ${key} ]] || continue
			value=${CFG[${key}]:-}
			[[ -n ${value} ]] || value="(default)"
			ui_kv "${key}" "${value}"
		done < <(config_listed_keys | sort)
		UI_LABELW=${saved_labelw}
		return "${EX_OK}"
		;;
	help | describe)
		# Les NOMS et les TYPES ne demandent aucune lecture du fichier : il est en
		# 600 root, et exiger sudo pour découvrir que DATA_PATHS existe était un
		# péché — la documentation d'une clé ne doit pas être un privilège. Seule la
		# VALEUR COURANTE exige un fichier lisible, et son absence se dit au lieu de
		# tuer la commande.
		local -i saved_detail=${UI_LABELW}
		UI_LABELW=35
		local want=${ARGS[1]:-} file readable=0
		file=$(config_file_path)
		if [[ -r ${file} ]]; then
			readable=1
			config_load
		fi
		if [[ -n ${want} ]]; then
			if ! grep -qx -- "${want}" < <(config_known_keys); then
				die "${EX_USAGE}" "unknown key: ${want}"
			fi
			ui_kv "key" "${want}"
			ui_kv "type" "$(config_key_type "${want}")"
			if ((readable != 0)); then
				ui_kv "value" "${CFG[${want}]:-(default)}"
			else
				ui_kv "value" "(not read: ${file} is not readable — sudo for the value)"
			fi
			local desc
			desc=$(config_key_help "${want}" 2>/dev/null) || desc=""
			if [[ -n ${desc} ]]; then
				printf '\n%s\n' "${desc}"
			fi
			UI_LABELW=${saved_detail}
			return "${EX_OK}"
		fi
		local key
		while IFS= read -r key; do
			ui_row "" "      " "${key}" "$(config_key_type "${key}")"
		done < <(config_listed_keys | sort)
		if ((readable == 0)); then
			printf '\n'
			ui_info "values not shown: ${file} is not readable (sudo shows the current ones)"
		fi
		UI_LABELW=${saved_detail}
		return "${EX_OK}"
		;;
	check)
		config_load
		# Deux colonnes plutôt qu'une phrase : le verdict occupe la colonne des
		# valeurs, comme le statut d'un snapshot, et le chemin suit sur sa ligne.
		if config_validate relaxed >/dev/null; then
			log_info "configuration"
			ui_kv "status" "valid"
			ui_kv "file" "$(config_file_path)"
			return "${EX_OK}"
		fi
		log_error "configuration"
		ui_kv "status" "invalid"
		ui_kv "file" "$(config_file_path)"
		config_validate relaxed || true
		# sortie directe : un 'return' non nul déclencherait le piège ERR
		exit "${EX_CONFIG}"
		;;
	get)
		local key=${ARGS[1]:-}
		[[ -n ${key} ]] || die "${EX_USAGE}" "missing key (config get KEY)"
		config_load
		config_key_refuse_alias "${key}"
		config_is_known "${key}" || die "${EX_USAGE}" "unknown key: ${key}"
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
		[[ -n ${key} ]] || die "${EX_USAGE}" "missing key (config set KEY VALUE)"
		require_admin_or_user
		config_key_refuse_alias "${key}"
		config_is_known "${key}" || die "${EX_USAGE}" "unknown key: ${key}"
		if ((${OPT_DRY_RUN:-0} != 0)); then
			ui_dry "${key}=\"${value}\" in $(config_file_path)"
			return "${EX_OK}"
		fi
		config_set "${key}" "${value}"
		ui_ok "${key} updated in $(config_file_path)"
		return "${EX_OK}"
		;;
	edit)
		require_admin_or_user
		# EDITOR peut contenir des ARGUMENTS : Omarchy livre
		# « omarchy-launch-editor --inline ». Tester la valeur entière comme un nom
		# de commande répondait « editor not found: omarchy-launch-editor --inline »
		# alors que l'éditeur était installé, et l'exécuter entre guillemets aurait
		# cherché un binaire portant ce nom avec son espace. On sépare donc le
		# programme de ses arguments, une fois, et c'est le premier mot qui se teste.
		local -a editor=()
		read -r -a editor <<<"${EDITOR:-vi}" || true
		((${#editor[@]} > 0)) || editor=(vi)
		have_cmd "${editor[0]}" || die "${EX_CONFIG}" "editor not found: ${editor[0]}"
		local file
		file=$(config_file_path)
		# `make install` ne dépose rien dans /etc : c'est `init` qui écrit la
		# configuration. Sans lui, l'éditeur ouvrait un tampon VIDE — un premier
		# utilisateur ne trouve rien à régler. On part du gabarit livré, avec les
		# modes de `init` : répertoire 750, fichier 600 (il nomme un hôte, un
		# utilisateur, un courriel). Un fichier existant n'est jamais touché.
		#
		# Le gabarit suit le MODE, comme dans `init` : semé depuis le gabarit
		# système en `--user`, le fichier porte DATA_ROOT="/home", LOG_GROUP et
		# la famille système — il passe `config check` et n'échoue qu'au premier
		# `backup` (« DATA_ROOT must be <home> »), c'est-à-dire trop tard.
		if [[ ! -e ${file} ]]; then
			local tpl_name=backupsystemNG.conf
			user_mode_on && tpl_name=backupsystemNG-user.conf
			local tpl=${BSNG_SHARE_DIR:-}/${tpl_name}
			if [[ -z ${BSNG_SHARE_DIR:-} || ! -r ${tpl} ]]; then
				die "${EX_CONFIG}" \
					"configuration template not found (share/backupsystemNG/templates/${tpl_name})"
			fi
			install -d -m 750 -- "$(dirname -- "${file}")"
			install -m 600 -- "${tpl}" "${file}"
			ui_ok "created ${file} from the shipped template"
		fi
		"${editor[@]}" "${file}"
		return "${EX_OK}"
		;;
	*)
		die "${EX_USAGE}" "unknown action: ${action} (path, show, check, get, set, edit)"
		;;
	esac
}
