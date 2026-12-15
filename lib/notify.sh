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
#   4. LE CLIC — la notification porte une action « Open the interface », et le
#      corps nomme le journal du run ET le fichier de configuration qui l'a
#      piloté. Un clic relance la TUI avec le fichier de configuration du run et
#      `--user` quand le run était dans ce mode — même en ssh, où la TUI montre
#      le dépôt distant au lieu d'un chemin local. Deux contraintes ont décidé
#      de la forme :
#      a) seul notify-send sait attendre une action (`--wait` rend l'identifiant
#         de celle qu'on a cliquée). busctl et gdbus n'ont pas d'équivalent :
#         il faudrait y écouter ActionInvoked, et ces clients ne servent que
#         lorsque notify-send manque. Sans notify-send : annonce sans action,
#         qui nomme quand même le journal.
#      b) le veilleur doit survivre au run. Un timer est Type=oneshot et
#         systemd tue tout son cgroup à la sortie : un processus lancé en
#         arrière-plan depuis le run mourrait avant qu'on clique. L'attente est
#         donc confiée au gestionnaire du compte (`systemd-run --user`), qui
#         l'héberge hors du cgroup du run.
#      Le clic n'est armé que si le journal est ICI (un chemin « hôte:/chemin »
#      ne s'ouvre pas) et lisible par le compte qui regarde : un clic qui ouvre
#      « permission denied » vaut moins que pas de clic. L'ouverture est un
#      émulateur de terminal sur `less +G` (le verdict est à la fin), sinon le
#      bureau décide (`xdg-open`).
#
# Rien ici ne peut faire échouer un run : chaque envoi est borné par `timeout`,
# le code de sortie du run est déjà décidé, et un échec d'envoi ne le change pas.

# État de l'annonce en cours : client résolu, session et commande d'ouverture
# du journal. Déclarés vides ici : le module est sourcé dans un shell en
# `set -u`, et `notify_send` peut être appelé sans préparation.
_NOTIFY_CLIENT="" _NOTIFY_UID="" _NOTIFY_USER=""
_NOTIFY_OPEN=() _NOTIFY_ACTION=""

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

# Émulateur de terminal trouvé, posé dans _NOTIFY_OPEN : il exécute la commande
# passée en arguments. Les binaires sont résolus en chemin absolu : le veilleur
# tourne dans l'environnement du gestionnaire de session, dont le PATH n'est
# pas le nôtre.
_notify_terminal_argv() {
	local t exe
	(($# > 0)) || return 1
	for t in kitty foot alacritty konsole wezterm gnome-terminal xterm x-terminal-emulator; do
		have_cmd "${t}" || continue
		exe=$(command -v -- "${t}") || continue
		case ${t} in
		kitty | foot) _NOTIFY_OPEN=("${exe}" "$@") ;;
		# wezterm et gnome-terminal séparent leurs options de la commande.
		wezterm) _NOTIFY_OPEN=("${exe}" start -- "$@") ;;
		gnome-terminal) _NOTIFY_OPEN=("${exe}" --wait -- "$@") ;;
		*) _NOTIFY_OPEN=("${exe}" -e "$@") ;;
		esac
		return 0
	done
	return 1
}

# Binaire backupsystem à relancer pour la TUI. `BSNG_BIN_DIR` est posé par le
# point d'entrée ; `BSNG_BIN` par les tests ; sinon on prend celui du PATH.
_notify_binary() {
	local b
	for b in "${BSNG_BIN_DIR:+${BSNG_BIN_DIR}/backupsystem}" "${BSNG_BIN:-}"; do
		if [[ -n ${b} && -x ${b} ]]; then
			printf '%s\n' "${b}"
			return 0
		fi
	done
	b=$(command -v backupsystem 2>/dev/null) || return 1
	printf '%s\n' "${b}"
}

# Client et session, résolus UNE fois : le corps de l'annonce dépend de la
# possibilité de cliquer, donc la décision précède l'envoi.
notify_prepare() {
	[[ -n ${_NOTIFY_CLIENT} ]] && return 0
	local client
	client=$(notify_client) || return 1
	local -a sess=()
	read -r -a sess <<<"$(notify_session || true)"
	[[ -n ${sess[0]:-} && -n ${sess[1]:-} ]] || return 1
	_NOTIFY_CLIENT=${client}
	_NOTIFY_UID=${sess[0]}
	_NOTIFY_USER=${sess[1]}
	return 0
}

# Le clic « ouvrir la TUI » est-il armable ? Trois conditions, et un refus
# n'est pas une erreur : l'annonce part alors sans action. La commande porte
# le fichier de configuration du run et `--user` quand le run était dans ce
# mode : la TUI s'ouvre sur le bon dépôt, sans dépôt par défaut à deviner.
notify_tui_ok() {
	_NOTIFY_OPEN=() _NOTIFY_ACTION=""
	# notify-send est le seul client qui sait attendre une action ; busctl et
	# gdbus n'ont pas d'équivalent (voir l'en-tête).
	[[ ${_NOTIFY_CLIENT} == notify-send ]] || return 1
	have_cmd systemd-run || return 1
	local bin
	bin=$(_notify_binary) || return 1
	local -a args=()
	(((${OPT_USER:-0}) != 0)) && args+=(--user)
	[[ -n ${BSNG_CONFIG_FILE:-} ]] && args+=(--config "${BSNG_CONFIG_FILE}")
	args+=(tui)
	_notify_terminal_argv "${bin}" "${args[@]}" || return 1
	_NOTIFY_ACTION="Open the interface"
}

# Envoi brut. $1 = client, $2 = titre, $3 = corps, $4 = durée d'affichage (ms),
# $5 = urgence (« normal » ou « critical »), $6.. = préfixe d'exécution (env,
# runuser…) qui place la commande sur le bon bus.
_notify_call() {
	local client=$1 title=$2 body=$3 ttl=$4 urgency=$5
	shift 5
	# L'urgence est un OCTET dans les indications D-Bus, et une option chez
	# notify-send. C'est elle, pas la durée, qui garde une annonce à l'écran :
	# mesuré sur quickshell, une durée de 0 est ramenée à 8 s (plafond 30 s),
	# alors qu'une urgence critical ne s'efface pas.
	local unum=1
	if [[ ${urgency} == critical ]]; then
		unum=2
	elif [[ ${urgency} == low ]]; then
		unum=0
	fi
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
			--urgency="${urgency}" --expire-time="${ttl}" "${title}" "${body}"
		;;
	busctl)
		timeout 5 "$@" "${client}" --user call org.freedesktop.Notifications \
			/org/freedesktop/Notifications org.freedesktop.Notifications Notify \
			'susssasa{sv}i' "${BSNG_APP}" 0 "${BSNG_APP}" "${title}" "${body}" 0 \
			2 desktop-entry s "${BSNG_APP}" urgency y "${unum}" "${ttl}"
		;;
	*)
		timeout 5 "$@" "${client}" call --session \
			--dest org.freedesktop.Notifications \
			--object-path /org/freedesktop/Notifications \
			--method org.freedesktop.Notifications.Notify \
			"${BSNG_APP}" 0 "${BSNG_APP}" "${title}" "${body}" "[]" \
			"{'desktop-entry': <'${BSNG_APP}'>, 'urgency': <byte ${unum}>}" "${ttl}"
		;;
	esac
}

# Écrit le veilleur que `systemd-run` lancera dans le compte. Un fichier plutôt
# qu'un `bash -c "…"` : le script ne porte alors aucune expansion à échapper et
# se relit tel quel. Il vit dans le répertoire d'exécution du compte (tmpfs,
# effacé à la déconnexion) : root peut y écrire, le compte peut l'exécuter.
_notify_click_helper() { # $1 = chemin à écrire
	cat >"$1" <<'SH' || return 1
#!/bin/sh
# Veilleur d'une annonce backupsystemNG : annonce (c'est notify-send qui porte
# l'action), attend le clic, ouvre la cible (dossier du snapshot ou journal).
# Arguments : notify-send, application, durée d'affichage, urgence, libellé de
# l'action, titre, corps, puis la commande d'ouverture.
# Le fichier se retire : le shell lit la suite par le descripteur déjà ouvert.
rm -f -- "$0"
ns=$1 app=$2 ttl=$3 urgency=$4 action=$5 title=$6 body=$7
shift 7
out=$("$ns" --app-name="$app" --icon="$app" --urgency="$urgency" \
	--expire-time="$ttl" --wait --action="default=$action" \
	"$title" "$body") || exit 0
[ "$out" = default ] || exit 0
exec "$@"
SH
	chmod 755 -- "$1" || return 1
}

# Envoi qui porte une action (« Open the interface » : l'action est passée
# dans _NOTIFY_ACTION). L'attente et l'ouverture sont
# confiées au gestionnaire du compte (`systemd-run --user`) : un timer est
# Type=oneshot, et systemd tue son cgroup à la sortie — un veilleur lancé depuis
# le run mourrait avant le clic. L'unité se termine avec l'annonce, puis devient
# l'émulateur de terminal qui héberge la TUI une fois le clic reçu.
_notify_call_click() { # $1 = titre, $2 = corps, $3 = durée, $4 = urgence, $5.. = préfixe
	local title=$1 body=$2 ttl=$3 urgency=$4
	shift 4
	local ns dir helper
	ns=$(command -v notify-send) || return 1
	dir=/run/user/${_NOTIFY_UID}
	# Les cas de test n'ont pas de répertoire d'exécution à eux.
	if [[ ${BSNG_TESTING:-0} == 1 && -n ${BSNG_NOTIFY_RUNTIME_DIR:-} ]]; then
		dir=${BSNG_NOTIFY_RUNTIME_DIR}
	fi
	[[ -d ${dir} && -w ${dir} ]] || return 1
	helper=${dir}/${BSNG_APP}-notify-$$.sh
	_notify_click_helper "${helper}" || return 1
	# Le veilleur se retire lui-même en démarrant ; si l'unité n'a pas pu être
	# lancée, personne ne le fera.
	if ! timeout 5 "$@" systemd-run --user --quiet --collect \
		--unit="${BSNG_APP}-notify-$$-${RANDOM}" \
		--description="${BSNG_APP} desktop notification" \
		--setenv="DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/${_NOTIFY_UID}/bus}" \
		-- /bin/sh "${helper}" "${ns}" "${BSNG_APP}" "${ttl}" "${urgency}" "${_NOTIFY_ACTION}" "${title}" \
		"${body}" "${_NOTIFY_OPEN[@]}"; then
		rm -f -- "${helper}" 2>/dev/null || true
		return 1
	fi
}

# Choisit le chemin : avec action si le clic a pu être armé, sinon l'appel
# simple — y compris quand l'attente n'a pas pu être lancée, pour que l'annonce
# parte quand même.
_notify_deliver() { # $1 = titre, $2 = corps, $3 = durée, $4 = urgence, $5.. = préfixe
	local title=$1 body=$2 ttl=$3 urgency=$4
	shift 4
	if ((${#_NOTIFY_OPEN[@]} > 0)); then
		if _notify_call_click "${title}" "${body}" "${ttl}" "${urgency}" "$@"; then
			return 0
		fi
	fi
	_notify_call "${_NOTIFY_CLIENT}" "${title}" "${body}" "${ttl}" "${urgency}" "$@"
}

# Envoi d'une notification. $1 = titre, $2 = corps, $3 = « critical » pour un
# échec. Ne meurt jamais.
notify_send() {
	local title=$1 body=$2 urgency=${3:-normal}
	[[ ${urgency} == critical ]] || urgency=normal
	# Un échec reste à l'écran jusqu'à ce qu'on le ferme : c'est le seul qu'on
	# doit voir. Un run réussi s'efface tout seul après 30 s — le plafond que
	# quickshell applique aux notifications normales, et le temps de laisser
	# cliquer l'action qui porte le fichier de configuration du run.
	local ttl=30000
	[[ ${urgency} == normal ]] || ttl=0
	notify_prepare || return 1
	local bus="unix:path=/run/user/${_NOTIFY_UID}/bus"
	local -a prefix=(
		env "DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-${bus}}"
		"XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/${_NOTIFY_UID}}"
	)
	if [[ ${_NOTIFY_UID} == "$(id -u)" ]]; then
		# Run lancé par l'utilisateur : son bus est déjà dans l'environnement.
		_notify_deliver "${title}" "${body}" "${ttl}" "${urgency}" "${prefix[@]}"
		return
	fi
	# Run de timer : root, sans session à lui. On parle au bus de la session en
	# tant que son propriétaire.
	if [[ $(id -u) != 0 ]] || ! have_cmd runuser || [[ ! -S /run/user/${_NOTIFY_UID}/bus ]]; then
		return 1
	fi
	_notify_deliver "${title}" "${body}" "${ttl}" "${urgency}" \
		runuser -u "${_NOTIFY_USER}" -- env \
		"DBUS_SESSION_BUS_ADDRESS=${bus}" "XDG_RUNTIME_DIR=/run/user/${_NOTIFY_UID}"
}

# Annonce de fin de run. $1 = code de sortie, $2 = commande (« backup »…),
# $3 = objet annoncé (famille, identifiant) — facultatif.
#
# Le corps réutilise la conclusion du run (`log_conclusion`), celle-là même que
# `--quiet` écrit dans le journal : la notification et la trace disent la même
# chose, et il n'y a pas deux formulations à tenir à jour. Il nomme ensuite le
# fichier de configuration lu — il y en a plusieurs dans le répertoire de
# configuration — et le journal du run. Un clic ouvre la TUI sur ce fichier (et
# en `--user` quand le run l'était).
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
	# Le clic est décidé AVANT le texte : le corps ne doit annoncer que ce qui
	# est réellement possible (une action n'est jointe que si notify-send, le
	# veilleur et un émulateur de terminal sont là).
	local urgency=normal
	((rc == 0)) || urgency=critical
	local log=${BSNG_LOG_FILE:-} click=0
	if notify_prepare && notify_tui_ok; then
		click=1
	fi
	# La conclusion porte déjà le fichier de configuration quand il est connu :
	# ne pas l'écrire deux fois dans le même corps.
	if [[ -n ${BSNG_CONFIG_FILE:-} && ${body} != *"config: ${BSNG_CONFIG_FILE}"* ]]; then
		body+=$'\n'"config: ${BSNG_CONFIG_FILE}"
	fi
	# Le journal est nommé même quand le clic n'est pas armé (chemin distant,
	# fichier que le compte ne peut pas lire) : c'est ce qui permet d'aller le
	# chercher avec sudo, ou de savoir qu'il est resté sur le serveur.
	[[ -n ${log} ]] && body+=$'\n'"log: ${log}"
	if notify_send "${title}" "${body}" "${urgency}"; then
		if ((click != 0)); then
			log_info_row "notify" "desktop notification sent (click opens the interface)"
		else
			log_info_row "notify" "desktop notification sent"
		fi
	else
		# Pas de session graphique, ou session d'un autre compte, ou aucun
		# client D-Bus : ce n'est pas un incident, et un run de serveur ne doit
		# pas écrire une ligne à chaque fois. Le détail existe en debug.
		log_debug "notify: nothing sent (no graphical session, or no D-Bus client)"
	fi
	return 0
}
