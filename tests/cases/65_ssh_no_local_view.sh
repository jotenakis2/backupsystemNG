#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 65 — en transport ssh, la destination EST la racine vue par le serveur.
#
# Règle du code (lib/dest.sh) : « En ssh, DESTINATION peut être vide : la
# destination EST la racine vue par le serveur, et il n'existe alors aucune vue
# locale à interroger. » DEST_NO_LOCAL passe à 1, DEST_RAW devient SSH_PATH.
#
# Ce que ce cas interdit : exiger un répertoire local alors que la destination
# est distante. doctor répondait « destination missing: /mnt/backup » pour une
# configuration ssh parfaitement valide, ce qui poussait à monter le NAS pour
# une raison qui n'existe pas — et faisait comparer un montage NFS au disque du
# serveur, donc échouer un dépôt sain.
#
# Le réseau n'est pas nécessaire : l'hôte de test est injoignable (TEST-NET-1),
# ce qui suffit à faire parler la chaîne ssh sans sortir de la machine.

set -u
. "$(dirname "$0")/../lib.sh"

cfg=${TS}/ssh-no-local.conf
cat >"${cfg}" <<'EOF'
DESTINATION=""
DEST_TRANSPORT="ssh"
SSH_HOST="192.0.2.1"
SSH_PATH="/srv/backup/ordi"
SSH_OPTS="-o ConnectTimeout=2"
MIN_FREE="1GiB"
EOF

run_capture "${BSNG_BIN}" --no-color --config "${cfg}" config check
assert_eq 0 "${RC}" "configuration ssh sans vue locale : valide"

run_capture "${BSNG_BIN}" --no-color --config "${cfg}" doctor
# L'hôte est injoignable : doctor échoue, c'est normal. Ce qui est éprouvé ici
# est l'ABSENCE du faux reproche local.
assert_contains "connect to host 192.0.2.1" "${OUTPUT}" "l'échec réseau est nommé"
# Ligne à LIGNE : un motif qui traverse tout le rapport confondrait la ligne
# « destination » avec un autre « missing » plus bas.
if printf '%s\n' "${OUTPUT}" | grep -qE 'destination.*missing'; then
	fail "doctor ne doit pas reprocher une destination absente en transport ssh : ${OUTPUT}"
fi
if printf '%s\n' "${OUTPUT}" | grep -qF -- "missing: /srv/backup/ordi"; then
	fail "aucun répertoire local ne doit être exigé en transport ssh"
fi

# Et DEST_RAW vaut bien SSH_PATH : c'est ce que lit la suite du code.
run_capture "${BSNG_BIN}" --no-color --config "${cfg}" config show
assert_contains "SSH_PATH" "${OUTPUT}" "SSH_PATH reste la référence"

printf 'destination ssh sans vue locale : ok\n'
