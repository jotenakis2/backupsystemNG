#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : le harnais ne parle ni au bureau ni à un compte de courriel réel.
#
# Mesuré le 2026-12-03 : une passe complète faisait apparaître des
# notifications de bureau mêlées à celles du vrai service — chaque cas d'échec
# appelle notify_run_end, et rien n'isolait le bus de session. Le compte msmtp
# de l'utilisateur était joignable de la même façon, par le repli bsng-mail.
# run.sh pose trois garde-fous ; ce cas vérifie qu'ils sont en place ET qu'ils
# tiennent de bout en bout, sur un vrai run.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# 1. Le bus de session est une adresse morte : le démon de notification de la
#    session réelle est hors d'atteinte.
assert_exists_var() {
	local name=$1 value=${!1:-}
	[[ -n ${value} ]] || fail "${name} n'est pas posé par le harnais"
}
assert_exists_var DBUS_SESSION_BUS_ADDRESS
case ${DBUS_SESSION_BUS_ADDRESS} in
unix:path=*) ;;
*) fail "adresse de bus inattendue : ${DBUS_SESSION_BUS_ADDRESS}" ;;
esac
bus_path=${DBUS_SESSION_BUS_ADDRESS#unix:path=}
[[ ! -S ${bus_path} ]] || fail "le bus de session réel est joignable : ${bus_path}"

# 2. Les clients de messagerie sont des gardes qui refusent, pas les vrais.
for client in bsng-mail msmtp; do
	[[ -n $(command -v "${client}" || true) ]] || fail "${client} n'est pas doublé par le harnais"
	if out=$("${client}" --version 2>&1); then
		fail "${client} a répondu au lieu de refuser : ${out}"
	fi
	assert_contains "test isolation" "${out}" "la doublure ${client} se nomme"
done

# 3. Le /etc de référence des comptes est vide : aucun msmtprc réel n'est lisible.
assert_exists_var BSNG_ETC_DIR
assert_is_dir "${BSNG_ETC_DIR}"
if [[ -n $(ls -A -- "${BSNG_ETC_DIR}") ]]; then
	fail "le /etc du harnais n'est pas vide : $(ls -A -- "${BSNG_ETC_DIR}")"
fi

# 4. De bout en bout : un run qui aurait dû envoyer un courriel et annoncer sur
#    le bureau ne fait ni l'un ni l'autre.
bsng config set EMAIL "destinataire@example.invalid" >/dev/null
bsng config set MAIL_COMMAND "bsng-mail" >/dev/null
bsng config set NOTIFY always >/dev/null
run_capture bsng backup --only system
assert_eq "0" "${RC}" "le run doit réussir malgré l'isolation — ${OUTPUT}"
if [[ ${OUTPUT} == *"email sent to"* ]]; then
	fail "un courriel est parti pendant les tests : ${OUTPUT}"
fi
if [[ ${OUTPUT} == *"desktop notification sent"* ]]; then
	fail "une notification de bureau est partie pendant les tests : ${OUTPUT}"
fi
assert_contains "failed" "${OUTPUT}" "l'échec d'envoi est dit, il n'est pas masqué"

ok "harnais isolé : ni notification de bureau, ni courriel réel"
