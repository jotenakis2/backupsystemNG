#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : envoi du journal par courriel.
#
# La commande de courriel est configurable avec ses arguments (MAIL_COMMAND),
# et son échec ne doit pas déverser la sortie du MTA sur la console : une seule
# ligne, nommant la raison, et AVANT le titre de fin — sinon l'avertissement
# s'affiche comme un post-scriptum après « fin ».
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

mkdir -p -- "${TS}/bin"
cat >"${TS}/bin/faux-mail" <<'FAKE'
#!/usr/bin/env bash
# trace la ligne de commande reçue, puis obéit au mode
printf '%s\n' "$*" >>"${MAIL_LOG:-/dev/null}"
case ${MAIL_MODE:-ok} in
ko)
	printf 'faux-mail: Cannot start /usr/sbin/sendmail: executable not found\n' >&2
	printf 'faux-mail: seconde ligne parasite\n' >&2
	exit 75
	;;
esac
cat >/dev/null
exit 0
FAKE
chmod +x -- "${TS}/bin/faux-mail"

export MAIL_LOG="${TS}/mail.log"
: >"${MAIL_LOG}"
bsng config set EMAIL "destinataire@example.org" >/dev/null
# arguments compris : le bouchon est trouvé avec son option
bsng config set MAIL_COMMAND "${TS}/bin/faux-mail --option" >/dev/null

# --- 1. succès : une ligne d'information, avant le titre de fin -----------
export MAIL_MODE=ok
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup avec courriel : ${OUTPUT}"
assert_contains "email sent to destinataire@example.org" "${OUTPUT}" "l'envoi est annoncé"
grep -q -- "--option -s" "${MAIL_LOG}" || fail "les arguments de MAIL_COMMAND ne sont pas transmis"

# --- 2. échec : une seule ligne, la raison, avant « fin » -----------------
export MAIL_MODE=ko
: >"${MAIL_LOG}"
run_capture bsng backup --only system
assert_eq "0" "${RC}" "un échec d'envoi ne fait pas échouer la sauvegarde : ${OUTPUT}"
assert_contains "sending the email to destinataire@example.org failed" "${OUTPUT}" "l'échec est annoncé"
assert_contains "Cannot start /usr/sbin/sendmail" "${OUTPUT}" "la raison est reprise"
# la seconde ligne du MTA reste au journal
if [[ ${OUTPUT} == *"seconde ligne parasite"* ]]; then
	fail "la sortie du MTA est déversée sur la console : ${OUTPUT}"
fi
# la dernière ligne de la sortie est le titre de fin, pas un avertissement
last=$(printf '%s\n' "${OUTPUT}" | grep -v '^$' | tail -1)
[[ ${last} == *"— end "* ]] || fail "l'avertissement de courriel s'affiche après la fin : ${last}"

exit 0
