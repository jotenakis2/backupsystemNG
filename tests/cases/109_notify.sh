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
printf '%s\n' "$*" >>"${NOTIFIED}"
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
_notify_call "\$1" "titre" "corps"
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

ok "annonce de bureau : mode, code, silence sans session, icône et entrée de bureau, jamais d'effet sur le run"
