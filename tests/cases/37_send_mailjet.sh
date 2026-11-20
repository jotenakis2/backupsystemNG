#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : durcissement de send_mailjet.py (audit S6).
#
# Trois défauts : le certificat TLS n'était pas vérifié (starttls() sans
# contexte équivaut à CERT_NONE), le mot de passe ne pouvait venir que d'un
# fichier en clair, et un compte sans « tls on » envoyait les identifiants en
# clair sur le port 25. Aucun test réseau : tout se joue en --dry-run ou avant
# la connexion.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

script="${BSNG_ROOT}/share/lib/send_mailjet.py"
command -v python3 >/dev/null || {
	echo "python3 absent : cas ignoré"
	exit 0
}
[[ -f ${script} ]] || fail "script absent : ${script}"

tmp=$(mktemp -d)
trap 'rm -rf -- "${tmp}"' EXIT

# --- 1. compte complet, TLS vérifié, envoi simulé -----------------------
cat >"${tmp}/bon.conf" <<EOF
defaults
tls            on
tls_starttls   on
tls_trust_file /etc/ssl/certs/ca-certificates.crt
account mj
host in-v3.example.test
port 587
user postier
password secret-en-clair
from expediteur@example.test
account default : mj
EOF
chmod 600 -- "${tmp}/bon.conf"

out=$(printf 'corps\n' | python3 "${script}" --config "${tmp}/bon.conf" \
	--to destinataire@example.test --subject "essai" --dry-run 2>&1) ||
	fail "dry-run en échec : ${out}"
case ${out} in
*"in-v3.example.test:587"*) : ;;
*) fail "le dry-run doit annoncer le serveur visé : ${out}" ;;
esac

# --- 2. identifiants sans TLS : refus avant toute connexion -------------
cat >"${tmp}/sans-tls.conf" <<EOF
defaults
account mj
host 127.0.0.1
port 25
user postier
password secret-en-clair
from expediteur@example.test
account default : mj
EOF
chmod 600 -- "${tmp}/sans-tls.conf"

set +e
out=$(printf 'corps\n' | timeout 10 python3 "${script}" --config "${tmp}/sans-tls.conf" \
	--to destinataire@example.test --subject "essai" 2>&1)
rc=$?
set -e
[[ ${rc} != 0 ]] || fail "un compte sans TLS ne doit pas s'authentifier"
case ${out} in
*"sans TLS"*) : ;;
*) fail "le refus doit nommer la cause : ${out}" ;;
esac

# --- 3. passwordeval est préféré au mot de passe en clair --------------
# La preuve n'est pas le port visé : c'est que la commande a été EXÉCUTÉE alors
# que « password » est aussi renseigné (si le mot de passe l'emportait, la
# commande ne tournerait pas et le marqueur resterait absent).
cat >"${tmp}/eval.conf" <<EOF
defaults
tls            on
tls_starttls   off
account mj
host in-v3.example.test
port 465
user postier
password ne-doit-pas-servir
passwordeval : >"${tmp}/passwordeval-appele"; printf %s depuis-passwordeval
from expediteur@example.test
account default : mj
EOF
chmod 600 -- "${tmp}/eval.conf"

out=$(printf 'corps\n' | python3 "${script}" --config "${tmp}/eval.conf" \
	--to destinataire@example.test --subject "essai" --dry-run 2>&1) ||
	fail "dry-run passwordeval en échec : ${out}"
case ${out} in
*":465"*) : ;;
*) fail "tls_starttls off doit viser le port SMTPS : ${out}" ;;
esac
[[ -f ${tmp}/passwordeval-appele ]] ||
	fail "passwordeval n'a pas été exécuté : le mot de passe en clair a été préféré"

# --- 4. un fichier lisible par tous déclenche un avertissement ---------
chmod 644 -- "${tmp}/bon.conf"
err=$(printf 'corps\n' | python3 "${script}" --config "${tmp}/bon.conf" \
	--to destinataire@example.test --subject "essai" --dry-run 2>&1 >/dev/null)
case ${err} in
*"chmod 600"*) : ;;
*) fail "un fichier 0644 doit être signalé : ${err}" ;;
esac

exit 0
