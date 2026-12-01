#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : un refus de propriété rend le snapshot inutilisable.
#
# Le code 23 de rsync couvre deux situations très différentes : des fichiers
# illisibles ou disparus (le snapshot est complet au mieux) et des attributs
# refusés par la destination (le snapshot est complet, mais ses droits sont
# faux). La seconde ne restaure pas un système : elle doit faire échouer le run
# et supprimer le snapshot. Le journal, lui, dit laquelle des deux s'est
# produite — le code de sortie ne le dit pas.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Faux rsync : le comportement est choisi par FAKE_RSYNC_MODE, et les lignes
# écrites sont exactement celles que rsync produit sur un export qui refuse
# chown/chgrp.
fake_bin="${TS}/bin"
mkdir -p -- "${fake_bin}"
cat >"${fake_bin}/rsync" <<'FAKE'
#!/usr/bin/env bash
case ${FAKE_RSYNC_MODE:-attrs} in
attrs)
	printf 'rsync: [generator] chown "/dest/etc" failed: Invalid argument (22)\n' >&2
	printf 'rsync: [generator] chgrp "/dest/etc" failed: Invalid argument (22)\n' >&2
	exit 23
	;;
vanished)
	printf 'rsync: [receiver] file has vanished: "/src/tmp/x"\n' >&2
	exit 23
	;;
code24)
	printf 'file has vanished: "/src/home/u/.hermes/kanban.db-wal"\n' >&2
	printf 'file has vanished: "/src/home/u/.hermes/kanban.db-shm"\n' >&2
	printf 'rsync warning: some files vanished before they could be transferred (code 24) at main.c(1412) [sender=3.5.1]\n' >&2
	exit 24
	;;
esac
exit 0
FAKE
chmod +x -- "${fake_bin}/rsync"
export PATH="${fake_bin}:${PATH}"

# --- 1. droits refusés : échec, message explicite, snapshot supprimé --------
export FAKE_RSYNC_MODE=attrs
run_capture bsng backup --only system
assert_eq "5" "${RC}" "un refus de propriété doit faire échouer le run : ${OUTPUT}"
assert_contains "without their original owner" "${OUTPUT}" "la cause est nommée"
[[ -d ${SYSSNAPS} ]] || fail "le dépôt de snapshots n'existe pas : « aucun snapshot conservé » ne prouverait rien"
assert_eq "0" "$(find "${SYSSNAPS}" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l)" "aucun snapshot conservé"
assert_missing "${SYSSNAPS}/latest"

# --- 2. le même run avec ATTR_FAILURES_FATAL=false : avertissement seul ------
bsng config set ATTR_FAILURES_FATAL "false" >/dev/null
run_capture bsng backup --only system
assert_eq "0" "${RC}" "ATTR_FAILURES_FATAL=false rétablit l'avertissement : ${OUTPUT}"
assert_contains "ATTR_FAILURES_FATAL disabled" "${OUTPUT}" "le renoncement est dit"
assert_eq "1" "$(find "${SYSSNAPS}" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l)" "le snapshot est conservé"

# --- 3. code 23 sans refus de droits : comportement inchangé ----------------
bsng config set ATTR_FAILURES_FATAL "true" >/dev/null
export FAKE_RSYNC_MODE=vanished
run_capture bsng backup --only system
assert_eq "0" "${RC}" "23 sur fichier disparu reste non bloquant : ${OUTPUT}"
assert_contains "unreadable files" "${OUTPUT}" "la cause est nommée"
assert_eq "2" "$(find "${SYSSNAPS}" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l)" "snapshot conservé"

# --- 4. code 24 : des fichiers ont disparu, et on dit lesquels -------------
# rsync 24 ne veut pas dire « modifiés » : les fichiers ont disparu entre la
# construction de la liste et leur envoi (WAL SQLite, cache, socket).
export FAKE_RSYNC_MODE=code24
run_capture bsng backup --only system
assert_eq "0" "${RC}" "code 24 reste non bloquant : ${OUTPUT}"
assert_contains "files vanished during the copy" "${OUTPUT}" "la cause est nommée correctement"
assert_contains "kanban.db-wal" "${OUTPUT}" "le fichier disparu est nommé"
assert_contains "WARNING_CODES=24" "$(cat "${SYSSNAPS}"/*/manifest.env 2>/dev/null)" "le manifeste consigne le code 24"
