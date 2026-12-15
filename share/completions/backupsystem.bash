# bash completion for backupsystemNG
# shellcheck shell=bash
# shellcheck disable=SC2207 # « COMPREPLY=($(compgen …)) » est l'idiome
# documenté de la complétion bash : compgen écrit un mot par ligne, et ce
# découpage EST ce qu'on veut (un candidat par élément). Le réécrire en
# mapfile changerait le comportement sur un candidat contenant une espace.
#
# Installation : Makefile installe ce fichier dans
#   $(PREFIX)/share/bash-completion/completions/backupsystem
# Ce qui suffit : bash-completion 2.x le charge à la première complétion.
#
# Aucun helper de bash-completion n'est requis (pas de _init_completion) : la
# complétion doit fonctionner même sur un système où le paquet n'est pas
# installé, sinon elle échoue au lieu de se taire.

_backupsystem() {
	local cur prev
	cur=${COMP_WORDS[COMP_CWORD]}
	prev=${COMP_WORDS[COMP_CWORD - 1]}

	# La commande est le premier mot qui n'est pas une option globale.
	local cmd="" i w
	for ((i = 1; i < COMP_CWORD; i++)); do
		w=${COMP_WORDS[i]}
		case ${w} in
		-c | --config | --config-dir | --unit-dir | --output | --archive | \
			--remote | --tag | --snapshot | --source | --to | --only | \
			--destination | --transport | --layout | --layout-map | --shell | \
			--daily | --calendar | --prune-calendar | --archive-calendar | --random-delay | --backend | \
			--backup-calendar-system | --backup-calendar-data | --prune-calendar-system | --prune-calendar-data | \
			--keep-system-last | --keep-system-daily | --keep-system-weekly | \
			--keep-system-monthly | --keep-data-last | --keep-data-daily | \
			--keep-data-weekly | --keep-data-monthly | --sample | --part) ((i++)) ;;
		-*) ;;
		*) [[ -z ${cmd} ]] && cmd=${w} ;;
		esac
	done

	# Valeurs d'options : avant la commande, et pour toute option à argument.
	case ${prev} in
	-c | --config | --archive | --remote | --output | --unit-dir | --config-dir)
		COMPREPLY=($(compgen -f -- "${cur}"))
		return 0
		;;
	--to | --only | --source | --destination | --mkdir)
		COMPREPLY=($(compgen -d -- "${cur}"))
		return 0
		;;
	--part)
		COMPREPLY=($(compgen -W "system data all" -- "${cur}"))
		return 0
		;;
	--transport)
		COMPREPLY=($(compgen -W "mountpoint local ssh" -- "${cur}"))
		return 0
		;;
	--layout)
		COMPREPLY=($(compgen -W "auto smart flat" -- "${cur}"))
		return 0
		;;
	--shell)
		COMPREPLY=($(compgen -f -- "${cur}"))
		return 0
		;;
	--snapshot)
		# Les identifiants réels valent mieux que « latest », mais la commande
		# peut échouer (pas de configuration, dépôt distant injoignable) : on se
		# rabat alors sur « latest » sans bruit.
		local ids
		ids=$(backupsystem list --json 2>/dev/null |
			sed -n 's/.*"id": *"\([^"]*\)".*/\1/p' | head -40 || true)
		COMPREPLY=($(compgen -W "latest ${ids}" -- "${cur}"))
		return 0
		;;
	*) ;;
	esac

	# Options globales reconnues partout.
	local -a global=(-c --config --config-dir -n --dry-run -y --yes -q --quiet
		-v --verbose --json --no-color --ascii --progress --apply --user --help --version)

	if [[ -z ${cmd} ]]; then
		COMPREPLY=($(compgen -W "init backup restore list prune archive push delete
			verify chroot schedule server-setup doctor config tui update version help
			${global[*]}" -- "${cur}"))
		return 0
	fi

	case ${cmd} in
	init)
		COMPREPLY=($(compgen -W "--destination --transport --ssh-host --ssh-path --reinit help ${global[*]}" -- "${cur}"))
		;;
	backup)
		COMPREPLY=($(compgen -W "--only --tag --checksums --sample --break-lock --go-snapshot help ${global[*]}" -- "${cur}"))
		;;
	restore)
		COMPREPLY=($(compgen -W "--snapshot --part --source --to --only --mkdir
			--in-place --no-capabilities --chroot --layout --layout-map --shell
			--force help ${global[*]}" -- "${cur}"))
		;;
	list)
		# `list` prend des mots positionnels : snapshots, parts, files,
		# archives. `--files` et `--parts` n'existent pas (la CLI les
		# refuse en 2) — les proposer envoyait l'utilisateur droit dans une
		# erreur.
		COMPREPLY=($(compgen -W "--snapshot snapshots parts files archives help ${global[*]}" -- "${cur}"))
		;;
	prune)
		COMPREPLY=($(compgen -W "--keep-system-last --keep-system-daily --keep-system-weekly --keep-system-monthly --keep-data-last --keep-data-daily --keep-data-weekly --keep-data-monthly help ${global[*]}" -- "${cur}"))
		;;
	archive)
		COMPREPLY=($(compgen -W "--snapshot --part --output --force --skip-existing --no-encrypt --test --key help ${global[*]}" -- "${cur}"))
		;;
	push)
		COMPREPLY=($(compgen -W "--snapshot --part --archive --remote help ${global[*]}" -- "${cur}"))
		;;
	delete)
		# Les cibles positionnelles de `delete` : sans elles, seule la première
		# lettre tapée était complétée par le verbe lui-même.
		if ((cword == 2)); then
			COMPREPLY=($(compgen -W "backups system data restore logs config store all" -- "${cur}"))
		else
			# --logs et --config n'existent pas ici : les cibles sont
			# positionnelles (logs, store, config…) et --config est global.
			# --older-than complète l'âge par défaut, comme le veut son usage ;
			# --keep est la rotation des journaux (`delete logs --keep N`).
			COMPREPLY=($(compgen -W "--snapshot --part --older-than --keep help ${global[*]}" -- "${cur}"))
		fi
		;;
	verify)
		COMPREPLY=($(compgen -W "--snapshot --health --sample help ${global[*]}" -- "${cur}"))
		;;
	chroot)
		COMPREPLY=($(compgen -W "--to --shell --force help ${global[*]}" -- "${cur}"))
		;;
	schedule)
		COMPREPLY=($(compgen -W "--daily --calendar --prune-calendar --archive-calendar
			--backup-calendar-system --backup-calendar-data --prune-calendar-system --prune-calendar-data
			--random-delay --no-prune --no-archive --no-enable --no-systemctl
			--timer --unit-dir help ${global[*]}" -- "${cur}"))
		;;
	server-setup)
		COMPREPLY=($(compgen -W "--apply --destination --transport help ${global[*]}" -- "${cur}"))
		;;
	doctor)
		COMPREPLY=($(compgen -W "--json help ${global[*]}" -- "${cur}"))
		;;
	config)
		COMPREPLY=($(compgen -W "show check set help help ${global[*]}" -- "${cur}"))
		;;
	*)
		COMPREPLY=($(compgen -W "${global[*]}" -- "${cur}"))
		;;
	esac
	return 0
}

complete -F _backupsystem backupsystem backupsystemNG bsng
