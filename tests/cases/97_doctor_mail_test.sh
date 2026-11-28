#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : doctor propose un envoi de courriel de test, et seulement à bon escient.
#
# `EMAIL` renseigné ne prouve pas que le mailer marche : sur cette machine, `mail`
# est s-nail sans /usr/sbin/sendmail. Le test existe, mais il ne doit jamais
# bloquer un run automatisé : pas de question en --json / --quiet, pas de
# question hors terminal (sauf --yes), et un refus qui s'annonce.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

mkdir -p -- "${TS}/bin"
cat >"${TS}/bin/mta-ok" <<'EOF'
#!/bin/sh
printf 'ok %s\n' "$*" >>"${MAIL_TRACE}"
cat >/dev/null
exit 0
EOF
cat >"${TS}/bin/mta-ko" <<'EOF'
#!/bin/sh
cat >/dev/null
printf 'Cannot start /usr/sbin/sendmail\n' >&2
exit 1
EOF
chmod +x -- "${TS}/bin/mta-ok" "${TS}/bin/mta-ko"
MAIL_TRACE="${TS}/trace"
export MAIL_TRACE
PATH="${TS}/bin:${PATH}"
export PATH

# 1. EMAIL vide : aucune ligne, aucun envoi
set +e
run_capture bsng doctor --yes
set -e
if [[ ${OUTPUT} == *"email ·"* ]]; then
	fail "sans EMAIL, doctor ne doit rien proposer : ${OUTPUT}"
fi
[[ ! -e ${MAIL_TRACE} ]] || fail "un envoi a eu lieu sans EMAIL"

# 2. EMAIL renseigné, mailer qui marche, --yes (pas de question hors terminal)
bsng config set EMAIL "test@example.invalid" >/dev/null
bsng config set MAIL_COMMAND "mta-ok" >/dev/null
set +e
run_capture bsng doctor --yes
set -e
[[ ${OUTPUT} == *"email · test send"*"test@example.invalid (via mta-ok)"* ]] ||
	fail "l'envoi réussi n'est pas annoncé : ${OUTPUT}"
[[ -s ${MAIL_TRACE} ]] || fail "le mailer n'a pas été appelé"
if ! grep -q 'test@example.invalid' "${MAIL_TRACE}"; then
	fail "le destinataire n'est pas celui de la configuration : $(cat -- "${MAIL_TRACE}")"
fi

# 3. mailer en échec : le WARN dit pourquoi, puis le repli bsng-mail réussit
rm -f -- "${MAIL_TRACE}"
bsng config set MAIL_COMMAND "mta-ko" >/dev/null
# Ce faux bsng-mail répond aussi à --config-path : c'est ainsi que doctor
# nomme le fichier de compte qu'un repli a réellement utilisé.
cat >"${TS}/bin/bsng-mail" <<'EOF'
#!/bin/sh
case ${1:-} in
--config-path)
	printf '%s\n' "${MAIL_FAKE_CONFIG:-/home/u/.config/msmtp/config}"
	exit 0
	;;
esac
printf 'bsng-mail %s\n' "$*" >>"${MAIL_TRACE}"
cat >/dev/null
exit 0
EOF
chmod +x -- "${TS}/bin/bsng-mail"
set +e
run_capture bsng doctor --yes
set -e
[[ ${OUTPUT} == *"via mta-ko: Cannot start /usr/sbin/sendmail"* ]] ||
	fail "l'échec du mailer configuré n'est pas dit : ${OUTPUT}"
[[ ${OUTPUT} == *"email · fallback"*"bsng-mail sent the test message"* ]] ||
	fail "le repli n'est pas annoncé : ${OUTPUT}"
grep -q '^bsng-mail ' "${MAIL_TRACE}" || fail "bsng-mail n'a pas été appelé"
# Le chemin du compte employé est nommé : sans lui, on ne sait pas quel fichier
# a servi quand plusieurs comptes existent sur la machine.
if [[ ${OUTPUT} != *"account /home/u/.config/msmtp/config"* ]]; then
	fail "le fichier de compte du repli n'est pas nommé : ${OUTPUT}"
fi

# 4. --json : jamais de question, jamais d'envoi
rm -f -- "${MAIL_TRACE}"
set +e
run_capture bsng doctor --json
set -e
[[ ${RC} == 0 ]] || fail "doctor --json a échoué : ${OUTPUT}"
[[ ! -e ${MAIL_TRACE} ]] || fail "doctor --json a envoyé un courriel"
if [[ ${OUTPUT} == *"email ·"* ]]; then
	fail "doctor --json ne pose pas de question et n'affiche pas la ligne : ${OUTPUT}"
fi

# 5. hors terminal sans --yes : annoncé comme sauté, pas silencieux
set +e
run_capture bash -c "\"${BSNG_BIN}\" --no-color --config \"${CONF}\" doctor </dev/null"
set -e
[[ ${OUTPUT} == *"skipped (no terminal"* ]] ||
	fail "l'essai sauté n'est pas annoncé : ${OUTPUT}"

# 6. une commande qui n'a pas l'interface de mail(1) est signalée AVANT le run
printf '#!/bin/sh\ncat >/dev/null\nexit 1\n' >"${TS}/bin/msmtp"
chmod +x -- "${TS}/bin/msmtp"
bsng config set MAIL_COMMAND "msmtp -a mailjet" >/dev/null
set +e
run_capture bash -c "\"${BSNG_BIN}\" --no-color --config \"${CONF}\" doctor </dev/null"
set -e
[[ ${OUTPUT} == *"email · interface"*"mail(1) interface"* ]] ||
	fail "l'interface de mail(1) n'est pas rappelée pour msmtp : ${OUTPUT}"
# …et le premier mot est testé, pas la chaîne entière : msmtp existe ici, donc
# la ligne annonce l'adresse au lieu de le déclarer manquant.
[[ ${OUTPUT} == *"INFO    email"*"test@example.invalid"* ]] ||
	fail "la ligne email doit annoncer l'adresse quand le binaire existe : ${OUTPUT}"
[[ ${OUTPUT} != *"msmtp -a mailjet missing"* ]] ||
	fail "le binaire est annoncé manquant alors qu'il existe : ${OUTPUT}"

# 7. mailer qui remet à sendmail : doctor propose de publier le compte comme
# /etc/msmtprc, avec accord, et ne recrée pas le lien au passage suivant.
BSNG_ETC_MSMTPRC="${TS}/etc-msmtprc"
export BSNG_ETC_MSMTPRC
bsng config set MAIL_COMMAND "msmtp -a mailjet" >/dev/null
set +e
run_capture bsng doctor --yes
set -e
[[ -L ${BSNG_ETC_MSMTPRC} ]] || fail "le lien ${BSNG_ETC_MSMTPRC} n'a pas été créé : ${OUTPUT}"
[[ $(readlink -- "${BSNG_ETC_MSMTPRC}") == /home/u/.config/msmtp/config ]] ||
	fail "le lien ne pointe pas sur le compte trouvé : $(readlink -- "${BSNG_ETC_MSMTPRC}")"
set +e
run_capture bsng doctor --yes
set -e
[[ ${OUTPUT} != *"Publish"* ]] || fail "le lien existe déjà, doctor ne doit plus demander : ${OUTPUT}"

# …et un refus ne laisse rien derrière lui
rm -f -- "${BSNG_ETC_MSMTPRC}"
set +e
run_capture bash -c "\"${BSNG_BIN}\" --no-color --config \"${CONF}\" doctor </dev/null"
set -e
[[ ! -e ${BSNG_ETC_MSMTPRC} ]] || fail "sans --yes, aucun lien ne doit être créé"

ok "doctor : test de courriel sur demande, jamais sous --json, repli annoncé"
