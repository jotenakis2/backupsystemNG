#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : `init` monte un dépôt ssh en une seule commande.
#
# L'amorçage en deux temps (une initialisation locale provisoire, puis trois
# `config set`) existait parce que la validation refuse `DEST_TRANSPORT=ssh`
# sans `SSH_HOST` ni `SSH_PATH`, et que ces deux clés ne pouvaient être posées
# qu'après. `--ssh-host` et `--ssh-path` ferment ce cercle : les clés
# s'écrivent dans l'ordre que la validation exige, destination comprise.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

before_dest=$(grep '^DESTINATION=' "${CONF}")

# --- 1. --transport ssh seul : les deux clés manquent --------------------
run_capture bsng init --transport ssh --yes
assert_eq "3" "${RC}" "ssh sans SSH_HOST/SSH_PATH : code de configuration — ${OUTPUT}"
assert_contains "SSH_PATH is empty" "${OUTPUT}" "la racine manquante est nommée"
assert_contains "SSH_HOST is required" "${OUTPUT}" "le compte manquant est nommé"
assert_contains "configuration unchanged" "${OUTPUT}" \
	"le refus laisse la configuration en place"
assert_eq "${before_dest}" "$(grep '^DESTINATION=' "${CONF}")" "destination intacte"
if ! grep -q '^DEST_TRANSPORT="local"' "${CONF}"; then
	fail "le transport a été basculé malgré le refus"
fi

# --- 2. une seule commande : les trois clés, dans l'ordre -----------------
# Le bac à sable a déjà un dépôt LOCAL (sandbox_init le crée) : ce qui compte
# ici est que l'initialisation ssh n'y ajoute rien.
before_tree=$(find "${DEST}" | wc -l)
# Le serveur n'existe pas : le run doit aller jusqu'à la question distante et
# s'y arrêter, mais la CONFIGURATION est déjà écrite — c'est le contrat de
# `init --destination` depuis toujours, étendu aux clés ssh.
run_capture bsng init --transport ssh --ssh-host backup@nas.invalid \
	--ssh-path /srv/backup --yes
assert_contains "ssh host configured" "${OUTPUT}" "le compte est annoncé"
assert_contains "ssh path configured" "${OUTPUT}" "la racine est annoncée"
assert_contains "transport configured: ssh" "${OUTPUT}" "le transport est annoncé"
# Deux colonnes : le libellé, puis la valeur. La phrase d'origine tenait sur une
# ligne libre et dépassait la grille de tout le reste de l'initialisation.
assert_contains "local view (ssh)" "${OUTPUT}" "la ligne « vue locale » est un libellé"
assert_contains "none: the repository lives on the server" "${OUTPUT}" \
	"sa valeur dit qu'aucune vue locale n'est réclamée"
config=$(cat -- "${CONF}")
assert_contains 'SSH_HOST="backup@nas.invalid"' "${config}" "SSH_HOST écrit"
assert_contains 'SSH_PATH="/srv/backup"' "${config}" "SSH_PATH écrit"
assert_contains 'DEST_TRANSPORT="ssh"' "${config}" "DEST_TRANSPORT écrit"
assert_contains "${before_dest}" "${config}" "DESTINATION n'a pas été touchée"
assert_eq "4" "${RC}" "serveur injoignable : code de préflight — ${OUTPUT}"
assert_contains "cannot determine the filesystem" "${OUTPUT}" \
	"l'échec nomme ce qui a manqué, pas un « permission denied »"
# Rien n'a été créé sur cette machine : en ssh, le dépôt appartient au serveur.
assert_eq "${before_tree}" "$(find "${DEST}" | wc -l)" \
	"aucun fichier n'est apparu dans la destination locale"

# --- 3. un serveur simulé : le run va au bout ----------------------------
# `findmnt` est la seule question dont la réponse est lue : le faux ssh rend les
# quatre champs, et réussit tout le reste (mkdir du dépôt, dépôt de l'identité).
stub=${TS}/fauxssh
mkdir -p -- "${stub}"
cat >"${stub}/ssh" <<'FAKE'
#!/bin/sh
case "$*" in
*findmnt*) printf '/srv/backup\n4b1f-essai\n/dev/sdx1\next4\n' ;;
esac
# Un `cat` nu attendrait l'entrée du cas (jamais fermée) : la copie de
# l'identité passe par un tube, tout le reste n'a rien à consommer.
if [[ ! -t 0 ]]; then
	timeout 1 cat >/dev/null 2>/dev/null || true
fi
exit 0
FAKE
# L'identité est déposée par rsync, pas par un `cat` : le client doit donc
# réussir aussi, sinon le protocole se plaint d'une connexion fermée.
cat >"${stub}/rsync" <<'FAKE'
#!/bin/sh
# Ne transfère rien : ce cas éprouve la configuration, pas le transfert.
if [[ ! -t 0 ]]; then
	timeout 1 cat >/dev/null 2>/dev/null || true
fi
exit 0
FAKE
chmod +x -- "${stub}/ssh" "${stub}/rsync"
PATH="${stub}:${PATH}"
export PATH

run_capture bsng init --reinit --yes
assert_eq "0" "${RC}" "init complet avec un serveur simulé — ${OUTPUT}"
assert_contains "initialization complete" "${OUTPUT}" "l'initialisation aboutit"
assert_contains "local view (ssh)" "${OUTPUT}" "le chemin local reste ignoré (libellé)"
assert_contains "none: the repository lives on the server" "${OUTPUT}" "… et la valeur le dit"

ok "init : dépôt ssh monté en une commande, sans vue locale"
