#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : un lien `latest` cassé est réparé vers le snapshot existant le plus
# récent — pas vers celui qu'il désignait (l'audit R2).
#
# Le piège que ce cas verrouille : `readlink -f` résout un lien mort, donc
# `snap_latest` rend l'identifiant DISPARU. Repointer vers lui « répare » le
# lien sans rien réparer, et le prochain `restore --snapshot latest` échoue.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

mk_snap() {
	local id=$1 start=$2
	mkdir -p -- "${SYSSNAPS}/${id}/system" "${SYSSNAPS}/${id}/meta"
	printf 'SCHEMA=3\nSNAPSHOT_ID=%s\nSTATUS=success\nPARTS=system\nSTARTED_UTC=%s\n' \
		"${id}" "${start}" >"${SYSSNAPS}/${id}/manifest.env"
}

mk_snap 2026-02-01T02-00-00Z 2026-02-01T02:00:00Z
mk_snap 2026-03-01T02-00-00Z 2026-03-01T02:00:00Z
mk_snap 2026-03-20T02-00-00Z 2026-03-20T02:00:00Z

# latest désigne un snapshot qui a disparu (supprimé à la main, run interrompu)
ln -sfn -- "2026-02-01T02-00-00Z" "${SYSSNAPS}/latest"
rm -rf -- "${SYSSNAPS}/2026-02-01T02-00-00Z"
[[ ! -d $(readlink -f -- "${SYSSNAPS}/latest") ]] ||
	fail "le montage du cas est faux : latest résout encore un dossier"

# --- une simulation ne répare rien : elle n'écrit pas -------------------
avant=$(readlink -- "${SYSSNAPS}/latest")
run_capture bsng prune --keep-system-last 2 --dry-run --yes
assert_eq "0" "${RC}" "prune --dry-run : ${OUTPUT}"
assert_eq "${avant}" "$(readlink -- "${SYSSNAPS}/latest")" \
	"une simulation ne touche pas au lien latest"

# --- élagage : il reste 2026-03-01 et 2026-03-20 ------------------------
run_capture bsng prune --keep-system-last 2 --keep-system-daily 0 --keep-system-weekly 0 \
	--keep-system-monthly 0 --yes
assert_eq "0" "${RC}" "prune : ${OUTPUT}"

target=$(readlink -f -- "${SYSSNAPS}/latest") || target=""
[[ -n ${target} ]] || fail "latest ne résout plus rien"
[[ -d ${target} ]] || fail "latest pointe sur un dossier inexistant : ${target}"
assert_eq "2026-03-20T02-00-00Z" "$(basename -- "${target}")" \
	"latest réparé vers le plus récent existant"
assert_exists "${SYSSNAPS}/2026-03-20T02-00-00Z"
assert_exists "${SYSSNAPS}/2026-03-01T02-00-00Z"

# --- et le snapshot réparé est utilisable -------------------------------
run_capture bsng list files --snapshot latest --part system
assert_eq "0" "${RC}" "latest utilisable après réparation : ${OUTPUT}"

# --- aucun snapshot sain restant : le lien est retiré, pas laissé mort --
# Tous les snapshots, mot du dépôt recopié : `--yes` ne suffit pas pour un
# geste qui ne se rattrape pas (les journaux et la configuration restent).
repo_name=${REPO##*/}
run_tty_capture "${repo_name}" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups all --yes
assert_eq "0" "${RC}" "suppression de tout : ${OUTPUT}"
if [[ -e ${SYSSNAPS}/latest || -L ${SYSSNAPS}/latest ]]; then
	link=$(readlink -f -- "${SYSSNAPS}/latest") || link=""
	[[ -d ${link} ]] || fail "latest subsiste et ne mène nulle part : ${link}"
fi

exit 0
