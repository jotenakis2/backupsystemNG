#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- dry-run n'écrit rien -------------------------------------------------
run_capture bsng backup --only full,specific --dry-run
assert_eq "0" "${RC}" "backup --dry-run"
assert_contains "dry run finished" "${OUTPUT}" "message de simulation"
[[ -d ${SNAPS} ]] || fail "le dossier snapshots doit exister après init"
n=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d | wc -l)
assert_eq "0" "${n}" "aucun snapshot créé en dry-run"
[[ ! -L ${SYSSNAPS}/latest ]] || fail "aucun lien latest en dry-run"

# --- archive --------------------------------------------------------------
run_capture bsng backup --only full,specific
assert_eq "0" "${RC}" "backup réel"
id=$(latest_id)

mkdir -p -- "${TS}/out"
run_capture bsng archive --snapshot "${id}" --part full --output "${TS}/out"
assert_eq "0" "${RC}" "archive"
assert_exists "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"
assert_exists "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst.sha256"

# l'archive contient bien le snapshot
run_capture tar -tf "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"
assert_eq "0" "${RC}" "archive lisible"
assert_contains "${id}/full/etc/motd" "${OUTPUT}" "contenu de l'archive"

# --- les xattrs traversent l'archive -------------------------------------
# Sans --xattrs, les capacités de fichier (security.capability) et les attributs
# utilisateur disparaissent : l'archive ne sert alors plus à restaurer fidèlement.
if command -v setfattr >/dev/null 2>&1 && command -v getfattr >/dev/null 2>&1; then
	# la partie spécifique ne copie les xattrs que si -X est demandé : on l'active
	# ici pour tester la fidélité de l'archive, pas le choix des options rsync.
	# (par sed : 'config set' refuse une valeur commençant par « - »)
	sed -i 's|^RSYNC_ARGS_SPECIFIC=.*|RSYNC_ARGS_SPECIFIC="-aHX"|' "${CONF}"
	printf 'xattr\n' >"${HOME_SRC}/alice/avec-xattr.txt"
	if setfattr -n user.backup -v "test-42" "${HOME_SRC}/alice/avec-xattr.txt" 2>/dev/null; then
		run_capture bsng backup --only specific
		assert_eq "0" "${RC}" "backup avec xattr"
		id2=$(latest_id data)
		run_capture bsng archive --snapshot "${id2}" --part specific --output "${TS}/out"
		assert_eq "0" "${RC}" "archive avec xattr"
		mkdir -p -- "${TS}/xattr-out"
		run_capture tar -C "${TS}/xattr-out" --xattrs --xattrs-include='*' -xf "${TS}/out/${HOST_SAFE}-data-${id2}.tar.zst"
		assert_eq "0" "${RC}" "extraction de l'archive"
		cible="${TS}/xattr-out/${id2}/specific${HOME_SRC}/alice/avec-xattr.txt"
		assert_exists "${cible}"
		run_capture getfattr -n user.backup --only-values "${cible}"
		# getfattr préfixe parfois d'un avertissement sur les chemins absolus
		assert_contains "test-42" "${OUTPUT}" "attribut utilisateur préservé dans l'archive"
	fi
fi

# --- pas d'écrasement sans --force ---------------------------------------
run_capture bsng archive --snapshot "${id}" --part full --output "${TS}/out"
assert_eq "4" "${RC}" "archive existante sans --force => code 4"
run_capture bsng archive --snapshot "${id}" --part full --output "${TS}/out" --force
assert_eq "0" "${RC}" "archive existante avec --force"

# --- push sans rclone -----------------------------------------------------
run_capture bsng push --archive "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst" --remote "PCloud:backups"
assert_eq "7" "${RC}" "rclone absent => code 7 (archive/cloud)"

# --- archiveur figé : clé obsolète ignorée, pas d'injection --------------
pwned="${TS}/pwned"
printf 'ARCHIVE_COMPRESS="zstd -T0 -10; touch %s"\n' "${pwned}" >>"${CONF}"
run_capture bsng config check
assert_eq "0" "${RC}" "config check avec ARCHIVE_COMPRESS obsolète"
assert_contains "deprecated key ignored" "${OUTPUT}" "avertissement clé obsolète"
rm -f -- "${pwned}" "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst" "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst.sha256"
run_capture bsng archive --snapshot "${id}" --part full --output "${TS}/out"
assert_eq "0" "${RC}" "archive malgré ARCHIVE_COMPRESS piégé"
assert_missing "${pwned}" "injection non exécutée"
assert_exists "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"
run_capture tar -tf "${TS}/out/${HOST_SAFE}-system-${id}.tar.zst"
assert_eq "0" "${RC}" "archive valide"
assert_contains "${id}/full/etc/motd" "${OUTPUT}" "contenu de l'archive"

printf 'dry-run/archive : ok\n'
