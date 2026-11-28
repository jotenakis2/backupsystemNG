#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : repli du courriel sur bsng-mail quand la commande configurée échoue.
#
# Mesuré sur la machine de l'utilisateur : `mail` = s-nail, aucun
# /usr/sbin/sendmail, aucun ~/.mailrc — la commande par défaut ne peut pas
# envoyer. Sans repli, l'alerte d'échec d'une sauvegarde ne partait pas, et son
# WARN finissait dans un run minuté que personne ne relit.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Deux faux mailers : le premier échoue comme s-nail sans sendmail, le second
# réussit. Chacun note son nom et ses arguments.
mkdir -p -- "${TS}/bin"
for name in faux-mta bsng-mail; do
	cat >"${TS}/bin/${name}" <<'EOF'
#!/bin/sh
printf '%s %s\n' "$(basename -- "$0")" "$*" >>"${MAIL_TRACE}"
cat >/dev/null
case $(basename -- "$0") in
faux-mta) printf 'Cannot start /usr/sbin/sendmail: No such file or directory\n' >&2 ; exit 1 ;;
*) exit 0 ;;
esac
EOF
	chmod +x -- "${TS}/bin/${name}"
done

MAIL_TRACE="${TS}/mail.trace"
export MAIL_TRACE
PATH="${TS}/bin:${PATH}"
export PATH

bsng config set EMAIL "alerte@example.invalid" >/dev/null
bsng config set MAIL_COMMAND "faux-mta" >/dev/null
# espace libre dérisoire : le run échoue au préflight, donc l'alerte part
bsng config set MIN_FREE "9999T" >/dev/null

set +e
run_capture bsng backup --only system
set -e
[[ ${RC} != 0 ]] || fail "le run aurait dû échouer (MIN_FREE 9999T) : ${OUTPUT}"

assert_exists "${MAIL_TRACE}"
if ! grep -q '^faux-mta ' "${MAIL_TRACE}"; then
	fail "la commande configurée n'a pas été essayée : $(cat -- "${MAIL_TRACE}")"
fi
if ! grep -q '^bsng-mail ' "${MAIL_TRACE}"; then
	fail "aucun repli sur bsng-mail : $(cat -- "${MAIL_TRACE}")"
fi
# Le premier échec est DIT, et le repli aussi : on ne masque pas la panne.
if [[ ${OUTPUT} != *"failed: Cannot start /usr/sbin/sendmail"* ]]; then
	fail "l'échec du mailer configuré n'est pas annoncé : ${OUTPUT}"
fi
if [[ ${OUTPUT} != *"fallback"*"bsng-mail"* ]]; then
	fail "le repli n'est pas annoncé : ${OUTPUT}"
fi
# L'alerte d'échec annonce « failure alert sent » (c'est son libellé de fin).
if [[ ${OUTPUT} != *"failure alert sent"* ]]; then
	fail "l'envoi réussi n'est pas annoncé : ${OUTPUT}"
fi

# Un compte msmtprc incomplet doit nommer la clé manquante, pas déballer une
# trace Python dans la console d'une sauvegarde.
printf 'account default\nhost smtp.example.org\n' >"${TS}/msmtprc.incomplet"
printf 'corps\n' >"${TS}/corps.txt"
set +e
out=$(python3 "${BSNG_ROOT}/share/lib/send_mailjet.py" --config "${TS}/msmtprc.incomplet" \
	--to a@b.c --subject t --body-file "${TS}/corps.txt" 2>&1)
rc=$?
set -e
[[ ${rc} != 0 ]] || fail "un compte sans 'from' aurait dû échouer"
[[ ${out} != *Traceback* ]] || fail "trace Python au lieu d'un message : ${out}"
[[ ${out} == *"has no 'from'"* ]] || fail "la clé manquante n'est pas nommée : ${out}"

# Pas de repli quand la commande configurée EST bsng-mail : un seul essai.
rm -f -- "${MAIL_TRACE}"
bsng config set MAIL_COMMAND "bsng-mail" >/dev/null
set +e
run_capture bsng backup --only system
set -e
count=$(grep -c '^bsng-mail ' "${MAIL_TRACE}" 2>/dev/null || printf '0')
[[ ${count} == 1 ]] || fail "bsng-mail a été appelée ${count} fois (repli en boucle ?)"

# Ni quand bsng-mail n'existe pas : l'échec est annoncé, point.
rm -f -- "${MAIL_TRACE}"
mkdir -p -- "${TS}/sans"
for c in bash sh cat grep head mktemp rm basename printf; do
	command -v "${c}" >/dev/null 2>&1 && ln -sf "$(command -v "${c}")" "${TS}/sans/${c}"
done
bsng config set MAIL_COMMAND "faux-mta" >/dev/null
PATH="${TS}/bin:${PATH}"
export PATH
mv -- "${TS}/bin/bsng-mail" "${TS}/bin/bsng-mail.absent"
set +e
run_capture bsng backup --only system
set -e
mv -- "${TS}/bin/bsng-mail.absent" "${TS}/bin/bsng-mail"
if [[ ${OUTPUT} != *"failed"* ]]; then
	fail "sans bsng-mail, l'échec doit rester annoncé : ${OUTPUT}"
fi

ok "repli courriel : la commande configurée d'abord, bsng-mail ensuite, une seule fois"
