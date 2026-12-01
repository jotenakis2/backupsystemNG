#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : quel fichier de compte SMTP bsng-mail retient.
#
# La question est arrivée d'un vrai `sudo backupsystem backup` : HOME vaut /root
# quand on passe par sudo, donc $HOME/.config/msmtp/config ne désigne pas le
# compte de l'utilisateur qui a lancé la sauvegarde. L'ordre est maintenant
# explicite, et le HOME de SUDO_USER passe avant celui de root ; les deux
# branches testables sans écrire hors du bac à sable sont vérifiées ici.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Un /etc de référence DANS le bac à sable : sans ça, un /etc/msmtprc créé par
# l'administrateur de la machine faisait échouer la vérification de priorité.
mkdir -p -- "${TS}/etc/backupsystemNG"
BSNG_ETC_DIR="${TS}/etc"
export BSNG_ETC_DIR

# Un faux script d'envoi : il n'envoie rien, il dit quel fichier on lui a passé.
cat >"${TS}/stub.py" <<'EOF'
import sys
args = sys.argv[1:]
i = args.index("--config") if "--config" in args else -1
print("CONFIG=" + (args[i + 1] if i >= 0 else "AUCUN"))
EOF

# Un compte factice, dans un home de bac à sable.
mkdir -p -- "${TS}/home/.config/msmtp"
printf 'account default\nhost smtp.example.invalid\nport 587\nfrom a@b.c\nuser u\npassword p\n' \
	>"${TS}/home/.config/msmtp/config"

mail() { # $1 = HOME, $2 = BSNG_MAIL_CONFIG éventuel
	local home=$1 cfg=${2:-} out
	out=$(printf 'corps\n' | env -u SUDO_USER HOME="${home}" \
		BSNG_MAIL_SCRIPT="${TS}/stub.py" ${cfg:+BSNG_MAIL_CONFIG="${cfg}"} \
		bash "${BSNG_ROOT}/share/bin/bsng-mail" -s test a@b.c 2>&1) || true
	printf '%s\n' "${out}" | tail -1
}

# 1. le HOME courant l'emporte sur le balayage de /etc/passwd
conf_lu=$(mail "${TS}/home")
if [[ ${conf_lu} != "CONFIG=${TS}/home/.config/msmtp/config" ]]; then
	fail "le HOME courant n'est pas retenu : $(mail "${TS}/home")"
fi

# 2. BSNG_MAIL_CONFIG l'emporte sur tout
mkdir -p -- "${TS}/explicite"
printf 'account default\nhost x\nfrom a@b.c\n' >"${TS}/explicite/mail.conf"
conf_lu=$(mail "${TS}/home" "${TS}/explicite/mail.conf")
if [[ ${conf_lu} != "CONFIG=${TS}/explicite/mail.conf" ]]; then
	fail "BSNG_MAIL_CONFIG n'est pas prioritaire : $(mail "${TS}/home" "${TS}/explicite/mail.conf")"
fi

# 3. un fichier explicite illisible est une ERREUR, pas un repli silencieux
if ! out=$(printf 'corps\n' | HOME="${TS}/home" BSNG_MAIL_CONFIG="${TS}/absent.conf" \
	BSNG_MAIL_SCRIPT="${TS}/stub.py" bash "${BSNG_ROOT}/share/bin/bsng-mail" -s t a@b.c 2>&1); then
	if [[ ${out} != *"aucun fichier de compte SMTP lisible"* ]]; then
		fail "le refus ne dit pas pourquoi : ${out}"
	fi
else
	fail "un BSNG_MAIL_CONFIG absent aurait dû être refusé : ${out}"
fi

# 4. SUDO_USER: le home de l'appelant, quand cette entrée existe vraiment
if user_home=$(getent passwd "${USER:-$(id -un)}" | cut -d: -f6) && [[ -n ${user_home} ]]; then
	# Le fichier est CRÉÉ par le cas quand il n'existe pas, puis retiré : sans
	# cela le cas ne prouvait rien sur un runner sans msmtp (le `if` d'origine
	# sautait la section en silence, et l'exiger sans le créer faisait rougir la
	# CI — les deux sont faux). Ne jamais écraser une configuration réelle.
	conf_user="${user_home}/.config/msmtp/config"
	cree=0
	if [[ ! -e ${conf_user} ]]; then
		mkdir -p -- "$(dirname -- "${conf_user}")" 2>/dev/null || true
		printf 'account default\nhost user.example.invalid\nfrom u@b.c\n' >"${conf_user}" 2>/dev/null && cree=1
	fi
	if [[ ! -r ${conf_user} ]]; then
		fail "la section SUDO_USER n'a pas pu être éprouvée : ${conf_user} ni lisible ni créable"
	fi
	out=$(printf 'corps\n' | SUDO_USER="$(id -un)" HOME=/nonexistent \
		BSNG_MAIL_SCRIPT="${TS}/stub.py" bash "${BSNG_ROOT}/share/bin/bsng-mail" -s t a@b.c 2>&1) || true
	if [[ ${out} != *"CONFIG=${conf_user}"* ]]; then
		fail "SUDO_USER n'est pas pris en compte : ${out}"
	fi
	((cree == 0)) || rm -f -- "${conf_user}"
else
	fail "la section SUDO_USER n'a pas pu être éprouvée : aucun home pour $(id -un)"
fi

# 5. le fichier système passe AVANT le home de l'utilisateur
printf 'account default\nhost system.example.invalid\nfrom s@b.c\n' >"${TS}/etc/msmtprc"
conf_lu=$(mail "${TS}/home")
if [[ ${conf_lu} != "CONFIG=${TS}/etc/msmtprc" ]]; then
	fail "le fichier système n'est pas prioritaire : $(mail "${TS}/home")"
fi
rm -f -- "${TS}/etc/msmtprc"

# --config-path : le fichier retenu, et rien d'autre, sans sujet ni destinataire
if [[ $(HOME="${TS}/home" bash "${BSNG_ROOT}/share/bin/bsng-mail" --config-path) != "${TS}/home/.config/msmtp/config" ]]; then
	fail "--config-path ne rend pas le fichier retenu"
fi

ok "compte SMTP : BSNG_MAIL_CONFIG, puis le home de SUDO_USER, puis \$HOME, puis /etc/passwd"
