#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 63 — une valeur dont les guillemets ne se referment pas est refusée.
#
# Défaut d'origine : `SSH_OPTS="… -o StrictHostKeyChecking=yes""   # e.g. "-i …"`
# Le guillemet de trop laissait la valeur ouverte, le commentaire était avalé,
# et le '#' qui s'y trouvait devenait un ARGUMENT de ssh :
#   ssh: Could not resolve hostname #: Name or service not known
# Trois écrans plus loin, sous la forme d'un « transport ssh en échec » alors que
# la configuration, elle, se déclarait valide.
#
# Contrat éprouvé ici : la ligne est refusée, elle est nommée par son numéro, et
# les valeurs vides légitimes (ARCHIVE_DIR="") restent acceptées.

set -u
. "$(dirname "$0")/../lib.sh"

bad=${TS}/unterminated.conf
cat >"${bad}" <<'EOF'
DESTINATION="/srv/dest"
DEST_TRANSPORT="ssh"
SSH_PATH="/data/backup/ordi"
SSH_HOST="olivier@example.invalid"
SSH_OPTS="-o StrictHostKeyChecking=yes""        # e.g. "-i /root/.ssh/backup"
ARCHIVE_DIR=""
EOF

run_capture "${BSNG_BIN}" --no-color --config "${bad}" config check
if [[ ${RC} == 0 ]]; then
	fail "une valeur au guillemet non fermé doit être refusée, pas acceptée"
fi
assert_contains "line 5" "${OUTPUT}" "le message nomme la ligne fautive"
assert_contains "unterminated quote" "${OUTPUT}" "le message nomme la cause"

# Le même fichier, guillemet corrigé, est valide — et la valeur vide reste lue.
fixed=${TS}/fixed.conf
sed 's/=yes""/=yes"/' "${bad}" >"${fixed}"
run_capture "${BSNG_BIN}" --no-color --config "${fixed}" config check
assert_eq 0 "${RC}" "guillemet corrigé : configuration valide"
assert_contains "valid" "${OUTPUT}" "la validation le confirme"

run_capture "${BSNG_BIN}" --no-color --config "${fixed}" config show
assert_contains "ARCHIVE_DIR" "${OUTPUT}" "une valeur vide reste lue"

printf 'guillemet non fermé : ok\n'
