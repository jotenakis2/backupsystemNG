#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 137 — les constats d'un transfert partiel sont écrits dans le snapshot.
#
# Un run qui sort en code 23 laissait le journal rsync complet (4 Mio compressés)
# et une ligne « partial transfer » : pour savoir QUELS fichiers, il fallait
# dézipper et lire. L'extraction vit à côté, dans logs/rsync-issues.txt.
set -uo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
sandbox_init

# La fonction est dans un module qui lit des globales : on la source, et on
# appelle seulement elle (pas de run complet, donc rien d'autre à préparer).
base=${TS}
log="${base}/rsync.log"
out="${base}/issues.txt"
cat >"${log}" <<'EOF'
sending incremental file list
./etc/passwd
rsync: [receiver] chown "/dest/etc/shadow" failed: Operation not permitted (1)
rsync: [receiver] failed to set times on "/dest/etc/shadow": Operation not permitted (1)
./var/log/big.log
file has vanished: "/var/log/big.log"
send_files failed to open "/srv/secret.key": Permission denied (13)
rsync error: some files/attrs were not transferred (see previous errors) (code 23) at main.c(1338) [sender=3.2.7]
EOF

res=$(
	# shellcheck disable=SC1091
	source "${BSNG_ROOT}/lib/util.sh"
	# shellcheck disable=SC1091
	source "${BSNG_ROOT}/lib/cmd_backup.sh"
	_rsync_issues_extract "${log}" 0 "$(stat -c %s -- "${log}")" "${out}"
)

assert_eq "4" "${res}" "quatre lignes retenues (les deux chown/times distinctes n'en font qu'une après doublon)"
assert_contains "etc/shadow" "$(cat -- "${out}")" "le refus de propriétaire est nommé"
assert_contains "big.log" "$(cat -- "${out}")" "le fichier disparu est nommé"
assert_contains "secret.key" "$(cat -- "${out}")" "le fichier illisible est nommé"
if grep -q "sending incremental file list" -- "${out}"; then
	fail "le bruit de progression ne doit pas entrer dans le fichier"
fi

# Un journal propre ne produit rien : pas de fichier vide dans les snapshots.
printf 'sending incremental file list\n./etc/passwd\n' >"${log}"
res=$( ( # shellcheck disable=SC1091
	source "${BSNG_ROOT}/lib/util.sh"
	# shellcheck disable=SC1091
	source "${BSNG_ROOT}/lib/cmd_backup.sh"
	_rsync_issues_extract "${log}" 0 "$(stat -c %s -- "${log}")" "${out}"
) )
assert_eq "0" "${res}" "journal sans problème : zéro ligne"
assert_eq "0" "$(stat -c %s -- "${out}")" "le fichier reste vide (donc non livré)"

# --- 2. bout en bout : un fichier illisible atterrit dans les journaux ------
# rsync sort en 23 et le snapshot doit porter la liste, pas seulement le fait.
root="${base}/home"
mkdir -p "${root}/zz"
printf 'secret\n' >"${root}/zz/illisible.txt"
chmod 000 "${root}/zz/illisible.txt"
run_capture bsng --no-color backup --only data
chmod 644 "${root}/zz/illisible.txt" 2>/dev/null || true
assert_contains "code 23" "${OUTPUT}" "le transfert partiel est signalé (${RC})"
snap=$(find "${DEST}" -type d -path '*/snapshots/data/*' -name '2*' | head -1)
assert_exists "${snap}/logs/rsync-issues.txt" "la liste des fichiers en cause est dans le snapshot"
assert_contains "illisible.txt" "$(cat -- "${snap}/logs/rsync-issues.txt")" \
	"le fichier illisible est nommé"
assert_contains "rsync issues (data)" "${OUTPUT}" "le bilan donne le chemin de la liste"

exit 0
