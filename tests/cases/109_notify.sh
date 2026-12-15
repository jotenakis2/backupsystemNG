#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

sandbox_init

# --- outils simulés -------------------------------------------------------
# On simule les deux extrémités : le client D-Bus (notify-send) et la session
# (loginctl). Ce qui est éprouvé ici, c'est la DÉCISION — annoncer ou non, avec
# quel texte — pas le service de notification du bureau, qui n'existe pas sur
# une machine d'intégration.
stub=${TS}/stub
mkdir -p -- "${stub}"

cat >"${stub}/notify-send" <<'F'
#!/usr/bin/env bash
# Le client ne rend rien : ce qui compte est ce qu'on lui a demandé d'annoncer.
# Les sauts de ligne du corps sont aplatis : une annonce = une ligne tracée,
# c'est ce qui rend « combien d'annonces ? » lisible.
printf '%s\n' "${*//$'\n'/ }" >>"${NOTIFIED}"
F
chmod +x -- "${stub}/notify-send"

# Une session graphique active, celle du compte qui fait tourner le cas.
cat >"${stub}/loginctl" <<'F'
#!/usr/bin/env bash
case ${1:-} in
list-sessions)
	printf '%s %s %s wayland seat0 tty1\n' tty1 "$(id -u)" "$(id -un)"
	;;
show-session)
	# show-session ID -p Propriété --value
	case ${4:-} in
	Type) echo wayland ;;
	Active) echo yes ;;
	State) echo active ;;
	Remote) echo no ;;
	esac
	;;
esac
F
chmod +x -- "${stub}/loginctl"

export NOTIFIED=${TS}/notified
: >"${NOTIFIED}"
export PATH="${stub}:${PATH}"

announced() { wc -l <"${NOTIFIED}" | tr -d ' '; }
last_announcement() { tail -n 1 -- "${NOTIFIED}"; }

# --- 1. off : jamais rien, même quand ça casse ----------------------------
bsng config set NOTIFY off >/dev/null
bsng config set BACKUP_SYSTEM false >/dev/null
run_capture bsng backup --only system
[[ ${RC} != 0 ]] || fail "le run devait échouer (BACKUP_SYSTEM=false)"
assert_eq "0" "$(announced)" "NOTIFY=off : aucun envoi, même sur échec"

# --- 2. failure : un run réussi se tait ----------------------------------
bsng config set NOTIFY failure >/dev/null
run_capture bsng prune
assert_eq "0" "${RC}" "prune de référence"
assert_eq "0" "$(announced)" "NOTIFY=failure : un run réussi ne dit rien"

# --- 3. failure : un run en échec annonce, une fois, avec le code ---------
run_capture bsng backup --only system
[[ ${RC} != 0 ]] || fail "le run devait échouer"
assert_eq "1" "$(announced)" "NOTIFY=failure : un échec annonce une fois"
assert_contains "FAILED (code ${RC})" "$(last_announcement)" \
	"l'annonce porte le code de sortie réel"
assert_contains "backup (system)" "$(last_announcement)" \
	"l'annonce nomme la commande et l'arbre"
# Le répertoire de configuration porte plusieurs fichiers : l'annonce doit dire
# lequel le run a lu, sinon il faut le deviner avant de changer une clé.
assert_contains "config: ${CONF}" "$(last_announcement)" \
	"l'annonce nomme le fichier de configuration lu"
# Sans icône, le démon affiche une cloche générique : l'utilisateur ne
# reconnaît pas qui lui parle parmi ses notifications.
assert_contains "--icon=backupsystemNG" "$(last_announcement)" \
	"l'annonce demande l'icône installée"

# --- 4. always : un run réussi annonce aussi ------------------------------
bsng config set NOTIFY always >/dev/null
: >"${NOTIFIED}"
run_capture bsng prune
assert_eq "0" "${RC}" "prune toujours vert"
assert_eq "1" "$(announced)" "NOTIFY=always : un run réussi annonce"
assert_contains ": ok" "$(last_announcement)" "l'annonce dit « ok »"

# --- 5. une simulation n'annonce rien ------------------------------------
: >"${NOTIFIED}"
run_capture bsng prune --dry-run
assert_eq "0" "${RC}" "prune --dry-run vert"
assert_eq "0" "$(announced)" "NOTIFY=always : une simulation n'annonce rien"

# --- 6. pas de session graphique : silence, et le run garde son code ------
cat >"${stub}/loginctl" <<'F'
#!/usr/bin/env bash
# Machine sans bureau : aucune session à annoncer.
exit 0
F
chmod +x -- "${stub}/loginctl"
: >"${NOTIFIED}"
run_capture bsng prune
assert_eq "0" "${RC}" "sans session : le run n'en souffre pas"
assert_eq "0" "$(announced)" "sans session : rien n'est annoncé"

# --- 7. client en échec : le run garde son code --------------------------
cat >"${stub}/notify-send" <<'F'
#!/usr/bin/env bash
exit 1
F
chmod +x -- "${stub}/notify-send"
# loginctl de nouveau valide
cat >"${stub}/loginctl" <<'F'
#!/usr/bin/env bash
case ${1:-} in
list-sessions) printf '%s %s %s wayland seat0 tty1\n' tty1 "$(id -u)" "$(id -un)" ;;
show-session)
	case ${4:-} in
	Type) echo wayland ;;
	Active) echo yes ;;
	State) echo active ;;
	Remote) echo no ;;
	esac
	;;
esac
F
chmod +x -- "${stub}/loginctl"
run_capture bsng prune
assert_eq "0" "${RC}" "un client qui échoue ne change pas le code du run"

# --- 8. l'icône et l'entrée de bureau, sur les trois clients --------------
# notify-send est le client courant, couvert plus haut. Les deux autres ne
# peuvent pas être sélectionnés quand notify-send est installé (le choix se fait
# par présence dans le PATH) : on appelle donc l'envoi directement pour vérifier
# ce qu'on leur demande — l'icône et le nom de l'entrée de bureau, ceux que
# `make install` a posés.
appel=${TS}/appel.sh
cat >"${appel}" <<F
#!/usr/bin/env bash
set -Eeuo pipefail
BSNG_APP=backupsystemNG
source "${BSNG_ROOT}/lib/util.sh"
source "${BSNG_ROOT}/lib/ui.sh"
source "${BSNG_ROOT}/lib/core.sh"
source "${BSNG_ROOT}/lib/notify.sh"
_notify_call "\$1" "titre" "corps" 8000 normal
F

mkdir -p -- "${TS}/clients"
for c in busctl gdbus; do
	printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"%s"\n' "${TS}/argv-${c}" >"${TS}/clients/${c}"
	chmod +x -- "${TS}/clients/${c}"
done

PATH="${TS}/clients:${PATH}" bash "${appel}" busctl
assert_contains "desktop-entry" "$(cat "${TS}/argv-busctl")" \
	"busctl : l'entrée de bureau est passée en indication"
assert_contains "susssasa{sv}i" "$(cat "${TS}/argv-busctl")" \
	"busctl : la signature de Notify n'a pas bougé"
# Trois fois : app_name, app_icon, et la valeur de desktop-entry.
assert_eq "3" "$(grep -o "backupsystemNG" "${TS}/argv-busctl" | wc -l | tr -d ' ')" \
	"busctl : app_name, app_icon et desktop-entry nomment l'application"

PATH="${TS}/clients:${PATH}" bash "${appel}" gdbus
assert_contains "desktop-entry" "$(cat "${TS}/argv-gdbus")" \
	"gdbus : l'entrée de bureau est passée en indication"
assert_contains "'backupsystemNG'" "$(cat "${TS}/argv-gdbus")" \
	"gdbus : l'icône est nommée"

# --- 9. le clic « ouvrir le journal », de l'action jusqu'à la commande ------
# Trois doublures suffisent à prouver la chaîne sans bureau : notify-send rend
# « default » quand on lui demande une action (c'est ce qu'il imprime après un
# clic), systemd-run exécute ce qu'on lui confie, et l'émulateur note ce qu'on
# lui passe. Ce qui est éprouvé : la décision d'armer le clic, ce que reçoit
# notify-send, et la commande qui ouvre réellement le journal.
click=${TS}/click
run_dir=${TS}/run
export OPENED=${TS}/opened
mkdir -p -- "${click}" "${run_dir}"
: >"${OPENED}"

cat >"${click}/notify-send" <<F
#!/usr/bin/env bash
printf '%s\n' "\${*//\$'\\n'/ }" >>"\${NOTIFIED}"
case " \$* " in *" --wait "*) printf 'default\n' ;; esac
F

cat >"${click}/systemd-run" <<'F'
#!/usr/bin/env bash
# Sauter les options jusqu'au « -- », puis lancer la commande : c'est le
# contrat qu'on utilise (l'unité transitoire, elle, n'existe pas ici).
while (($#)); do
	[[ $1 != -- ]] || { shift && break; }
	shift
done
exec "$@"
F

for t in kitty less xdg-open; do
	cat >"${click}/${t}" <<'F'
#!/usr/bin/env bash
printf '%s %s\n' "$(basename -- "$0")" "$*" >>"${OPENED}"
F
done
chmod +x -- "${click}"/*

appel_click=${TS}/appel-click.sh
cat >"${appel_click}" <<F
#!/usr/bin/env bash
set -Eeuo pipefail
BSNG_APP=backupsystemNG
export BSNG_TESTING=1
export BSNG_NOTIFY_RUNTIME_DIR=${run_dir}
export BSNG_CONCLUSION="journaux livrés"
export HOST_RAW=ordi
declare -A CFG=()
CFG[NOTIFY]=always
OPT_USER=\${PROBE_USER_MODE:-0}
source "${BSNG_ROOT}/lib/util.sh"
source "${BSNG_ROOT}/lib/ui.sh"
source "${BSNG_ROOT}/lib/core.sh"
source "${BSNG_ROOT}/lib/notify.sh"
# Après les sources : core.sh remet BSNG_LOG_FILE à vide en arrivant.
export BSNG_LOG_FILE=\${LOG_TARGET}
export BSNG_CONFIG_FILE=${CONF}
notify_run_end "\$1" backup system
F

log_run=${run_dir}/2026-01-01T00-00-00.log
: >"${log_run}"
: >"${NOTIFIED}"
PATH="${click}:${PATH}" LOG_TARGET="${log_run}" bash "${appel_click}" 5 >/dev/null
recorded=$(cat -- "${NOTIFIED}")
assert_contains "--action=default=Open the interface" "${recorded}" \
	"un échec arme l'action qui ouvre la TUI"
assert_contains "--urgency=critical" "${recorded}" \
	"un échec reste affiché jusqu'à ce qu'on le ferme"
assert_contains "--expire-time=0" "${recorded}" \
	"un échec ne s'efface pas tout seul"
assert_contains "log: ${log_run}" "${recorded}" \
	"l'annonce nomme le journal du run"
assert_contains "config: ${CONF}" "${recorded}" \
	"l'annonce nomme le fichier de configuration lu"
# Le clic lui-même : notify-send rend « default », le veilleur lance
# l'émulateur sur la TUI avec le bon fichier de configuration. Les binaires
# sont résolus en absolu : le veilleur ne tourne pas avec notre PATH.
assert_contains "kitty ${BSNG_BIN} --config ${CONF} tui" "$(cat -- "${OPENED}")" \
	"le clic ouvre la TUI avec le fichier de configuration du run"

# Un run réussi s'annonce aussi (NOTIFY=always) mais ne s'installe pas : 30 s.
: >"${NOTIFIED}"
: >"${OPENED}"
PATH="${click}:${PATH}" LOG_TARGET="${log_run}" bash "${appel_click}" 0 >/dev/null
assert_contains "--expire-time=30000" "$(cat -- "${NOTIFIED}")" \
	"un run réussi s'affiche trente secondes, pas indéfiniment"
assert_contains "--urgency=normal" "$(cat -- "${NOTIFIED}")" \
	"un run réussi ne demande pas l'urgence critical"
assert_contains "--action=default=Open the interface" "$(cat -- "${NOTIFIED}")" \
	"un run réussi porte aussi l'action vers la TUI"

# Un run --user rouvre la TUI avec --user et le même fichier de configuration.
: >"${NOTIFIED}"
: >"${OPENED}"
PATH="${click}:${PATH}" LOG_TARGET="${log_run}" PROBE_USER_MODE=1 \
	bash "${appel_click}" 0 >/dev/null
assert_contains "kitty ${BSNG_BIN} --user --config ${CONF} tui" "$(cat -- "${OPENED}")" \
	"le clic --user rouvre la TUI dans le mode du run"

# Un journal resté sur le serveur (ssh) n'empêche pas le clic : la TUI s'ouvre
# sur le dépôt, qui sait le lire par ssh. Le chemin distant reste nommé.
remote_log=${run_dir}/serv:eur.log
: >"${remote_log}"
: >"${NOTIFIED}"
: >"${OPENED}"
PATH="${click}:${PATH}" LOG_TARGET="${remote_log}" bash "${appel_click}" 5 >/dev/null
assert_contains "--action=default=Open the interface" "$(cat -- "${NOTIFIED}")" \
	"un journal distant arme quand même le clic vers la TUI"
assert_contains "log: ${remote_log}" "$(cat -- "${NOTIFIED}")" \
	"un journal distant est nommé dans l'annonce"
assert_contains "kitty ${BSNG_BIN} --config ${CONF} tui" "$(cat -- "${OPENED}")" \
	"un journal distant ouvre la TUI, pas un chemin local"

# Même chose pour un journal illisible : c'est la TUI qui montrera l'état.
closed_log=${run_dir}/priv.log
: >"${closed_log}"
chmod 000 -- "${closed_log}"
: >"${NOTIFIED}"
: >"${OPENED}"
PATH="${click}:${PATH}" LOG_TARGET="${closed_log}" bash "${appel_click}" 5 >/dev/null
assert_contains "--action=default=Open the interface" "$(cat -- "${NOTIFIED}")" \
	"un journal illisible arme quand même le clic vers la TUI"
assert_contains "log: ${closed_log}" "$(cat -- "${NOTIFIED}")" \
	"un journal illisible est nommé dans l'annonce"
chmod 600 -- "${closed_log}"

ok "annonce de bureau : mode, code, silence sans session, icône et entrée de bureau, clic vers la TUI, jamais d'effet sur le run"