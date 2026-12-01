#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# notify.sh — annonce de fin de run sur le bureau.
#
# Le besoin : un timer tourne sans personne devant l'écran. Quand il échoue, la
# seule trace est une ligne du journal et, si EMAIL est réglé, un courriel. Une
# notification de bureau dit la même chose là où l'utilisateur regarde.
#
# Une seule clé : NOTIFY = failure (défaut) | always | off. Le reste est
# détecté, pas configuré.
#
# Trois couches, et une seule est un vrai travail :
#   1. l'interface — org.freedesktop.Notifications sur le bus de session ; même
#      contrat sur toutes les distributions et tous les bureaux (GNOME, KDE,
#      Sway/quickshell, dunst, mako). Rien de spécifique à une distribution.
#   2. le client — notify-send (libnotify), sinon busctl (livré avec systemd, que
#      le produit exige déjà pour ses timers), sinon gdbus (glib2). Le premier
#      présent fait l'affaire : les trois passent par le même service D-Bus.
#   3. LA SESSION — un timer tourne en root, dans le scope système : il n'a pas
#      de bus de session, donc pas de destinataire. Il faut retrouver la session
#      graphique (loginctl) et parler à /run/user/<uid>/bus en tant que son
#      propriétaire. Sans session graphique ouverte — serveur, session fermée —
#      il n'y a personne à qui annoncer : on se tait, et ce n'est pas une erreur.
#
# Rien ici ne peut faire échouer un run : chaque envoi est borné par `timeout`,
# le code de sortie du run est déjà décidé, et un échec d'envoi ne le change pas.

# Ce run doit-il être annoncé ? $1 = code de sortie du run.
notify_wanted() {
	local rc=$1 mode=${CFG[NOTIFY]:-failure}
	# Une simulation n'a rien fait : rien à annoncer.
	((${OPT_DRY_RUN:-0} == 0)) || return 1
	# Une annulation demandée (Ctrl-C, systemctl stop) n'est pas un incident :
	# déranger l'utilisateur pour un arrêt qu'il a demandé serait du bruit.
	((rc != 9)) || return 1
	case ${mode} in
	always) return 0 ;;
	failure) ((rc != 0)) || return 1 ;;
	*) return 1 ;;
	esac
	return 0
}

# Client D-Bus à utiliser, le premier présent.
notify_client() {
	local c
	for c in notify-send busctl gdbus; do
		if have_cmd "${c}"; then
			printf '%s' "${c}"
			return 0
		fi
	done
	return 1
}

# Session graphique active, sous la forme « <uid> <compte> ». Vide = personne.
notify_session() {
	have_cmd loginctl || return 1
	local sid suid suser type active state remote
	while read -r sid suid suser; do
		[[ -n ${sid} && -n ${suser} ]] || continue
		# Type dit wayland/x11 pour un bureau, tty pour le reste : une session
		# ssh ou un service n'affichera jamais rien.
		type=$(loginctl show-session "${sid}" -p Type --value 2>/dev/null) || continue
		case ${type} in wayland | x11) ;; *) continue ;; esac
		# Deux sessions graphiques possibles (deux sièges) : seule l'ACTIVE a
		# un écran allumé devant quelqu'un.
		active=$(loginctl show-session "${sid}" -p Active --value 2>/dev/null) || continue
		[[ ${active} == yes ]] || continue
		state=$(loginctl show-session "${sid}" -p State --value 2>/dev/null) || continue
		[[ ${state} == active ]] || continue
		# Une session X11 distante (ssh -X) est graphique mais personne ne la
		# regarde : Remote la distingue.
		remote=$(loginctl show-session "${sid}" -p Remote --value 2>/dev/null) || continue
		[[ ${remote} == no ]] || continue
		printf '%s %s' "${suid}" "${suser}"
		return 0
	done < <(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1, $2, $3}')
	return 1
}

# Envoi brut. $1 = client, $2 = titre, $3 = corps, $4.. = préfixe d'exécution
# (env, runuser…) qui place la commande sur le bon bus.
_notify_call() {
	local client=$1 title=$2 body=$3
	shift 3
	# L'icône et l'entrée de bureau sont nommées par la même chaîne que
	# l'application : `make install` pose share/icons/…/backupsystemNG.svg et
	# share/applications/backupsystemNG.desktop. Sans elles, le démon affiche
	# une cloche générique et le nom du binaire — l'utilisateur ne reconnaît pas
	# qui lui parle parmi ses notifications.
	# `timeout` : un démon de notification figé ne doit pas retenir la fin d'un
	# run. Cinq secondes est large pour un appel D-Bus local.
	case ${client} in
	notify-send)
		timeout 5 "$@" "${client}" --app-name="${BSNG_APP}" --icon="${BSNG_APP}" \
			--expire-time=8000 "${title}" "${body}"
		;;
	busctl)
		timeout 5 "$@" "${client}" --user call org.freedesktop.Notifications \
			/org/freedesktop/Notifications org.freedesktop.Notifications Notify \
			'susssasa{sv}i' "${BSNG_APP}" 0 "${BSNG_APP}" "${title}" "${body}" 0 \
			1 desktop-entry s "${BSNG_APP}" 8000
		;;
	*)
		timeout 5 "$@" "${client}" call --session \
			--dest org.freedesktop.Notifications \
			--object-path /org/freedesktop/Notifications \
			--method org.freedesktop.Notifications.Notify \
			"${BSNG_APP}" 0 "${BSNG_APP}" "${title}" "${body}" "[]" \
			"{'desktop-entry': <'${BSNG_APP}'>}" 8000
		;;
	esac
}

# Envoi d'une notification. $1 = titre, $2 = corps. Ne meurt jamais.
notify_send() {
	local title=$1 body=$2 client
	client=$(notify_client) || return 1
	local -a sess=()
	read -r -a sess <<<"$(notify_session || true)"
	local uid=${sess[0]:-} user=${sess[1]:-}
	# Personne devant un écran : silence, ce n'est pas un échec du run.
	[[ -n ${uid} && -n ${user} ]] || return 1
	local bus="unix:path=/run/user/${uid}/bus"
	if [[ ${uid} == "$(id -u)" ]]; then
		# Run lancé par l'utilisateur : son bus est déjà dans l'environnement.
		_notify_call "${client}" "${title}" "${body}" \
			env DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-${bus}}"
		return
	fi
	# Run de timer : root, sans session à lui. On parle au bus de la session en
	# tant que son propriétaire.
	if [[ $(id -u) != 0 ]] || ! have_cmd runuser || [[ ! -S /run/user/${uid}/bus ]]; then
		return 1
	fi
	_notify_call "${client}" "${title}" "${body}" \
		runuser -u "${user}" -- env DBUS_SESSION_BUS_ADDRESS="${bus}"
}

# Annonce de fin de run. $1 = code de sortie, $2 = commande (« backup »…),
# $3 = objet annoncé (famille, identifiant) — facultatif.
#
# Le corps réutilise la conclusion du run (`log_conclusion`), celle-là même que
# `--quiet` écrit dans le journal : la notification et la trace disent la même
# chose, et il n'y a pas deux formulations à tenir à jour.
notify_run_end() {
	local rc=$1 what=$2 subject=${3:-}
	notify_wanted "${rc}" || return 0
	local title body mark
	# Même glyphe que le titre du terminal, mais sans la condition « vrai
	# terminal » : ici c'est le service de notification qui dessine, avec ses
	# polices. La condition reste celle qui compte — une police le fournit.
	mark=$(ui_glyph desktop)
	if ((rc == 0)); then
		title="${mark:+${mark} }${BSNG_APP} — ${what}${subject:+ (${subject})}: ok"
		body=${BSNG_CONCLUSION:-run finished}
	else
		title="${mark:+${mark} }${BSNG_APP} — ${what}${subject:+ (${subject})}: FAILED (code ${rc})"
		body=${BSNG_LAST_ERROR:-code ${rc}}
	fi
	[[ -n ${HOST_RAW:-} ]] && body="${HOST_RAW} · ${body}"
	if notify_send "${title}" "${body}"; then
		log_info_row "notify" "desktop notification sent"
	else
		# Pas de session graphique, ou session d'un autre compte, ou aucun
		# client D-Bus : ce n'est pas un incident, et un run de serveur ne doit
		# pas écrire une ligne à chaque fois. Le détail existe en debug.
		log_debug "notify: nothing sent (no graphical session, or no D-Bus client)"
	fi
	return 0
}
