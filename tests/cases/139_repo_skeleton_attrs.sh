#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 139 — le squelette du dépôt se crée même quand la racine ne nous appartient pas.
#
# Vécu en --user : la racine du dépôt avait été créée par l'administrateur du
# serveur (root:root). repo_mkdir_many copiait son miroir SUR cette racine, et
# rsync applique aussi ses attributs au dossier de destination : « failed to set
# permissions on "…/." », code 23, et le run mourait sur « cannot create the
# repository skeleton » — alors que les dossiers, eux, venaient d'être créés.
#
# Deux règles en sortent : en --user, pas de propriétaire, de groupe ni de dates
# (un compte ne les pose pas sur ce qu'il ne possède pas) ; et la cible d'un
# rsync est toujours un dossier de PREMIER niveau, jamais la racine du dépôt.
set -uo pipefail

source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
sandbox_init

fake=${TS}/bin
mkdir -p -- "${fake}"
export PATH="${fake}:${PATH}"
export FAKE_RSYNC_LOG="${TS}/rsync.log"

# La fonction appelle le rsync du serveur : ici, une doublure qui note son argv.
# Un run par dossier de premier niveau, donc deux lignes pour ce squelette.
cat >"${fake}/rsync" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_RSYNC_LOG}"
exit 0
FAKE
chmod +x -- "${fake}/rsync"

skeleton() {
	run_capture env SKEL_MODE="$1" DEST="${DEST}" bash -c '
		set -uo pipefail
		# shellcheck source=../../lib/util.sh
		source "${BSNG_ROOT}/lib/util.sh"
		# shellcheck source=../../lib/core.sh
		source "${BSNG_ROOT}/lib/core.sh"
		# shellcheck source=../../lib/ui.sh
		source "${BSNG_ROOT}/lib/ui.sh"
		# shellcheck source=../../lib/config.sh
		source "${BSNG_ROOT}/lib/config.sh"
		# shellcheck source=../../lib/dest.sh
		source "${BSNG_ROOT}/lib/dest.sh"
		# shellcheck source=../../lib/repo.sh
		source "${BSNG_ROOT}/lib/repo.sh"
		[[ ${SKEL_MODE} == user ]] && OPT_USER=1
		CFG[SSH_HOST]=backup@nas.test
		CFG[DEST_TRANSPORT]=ssh
		CFG[SSH_PATH]="${DEST}"
		DEST_RAW="${DEST}"
		repo_mkdir_many 700 share "${DEST}/.backupsystem" "${DEST}/host" \
			"${DEST}/.backupsystem/logs" "${DEST}/host/snapshots"
	'
}

# --- 1. en --user : les attributs hors de portée du compte sont écartés -----
: >"${FAKE_RSYNC_LOG}"
skeleton user
assert_eq "0" "${RC}" "squelette du dépôt en --user : ${OUTPUT}"
assert_eq "2" "$(wc -l <"${FAKE_RSYNC_LOG}")" "un rsync par dossier de premier niveau"
argv=$(cat -- "${FAKE_RSYNC_LOG}")
assert_contains "--no-owner --no-group --no-times" "${argv}" \
	"propriétaire, groupe et dates ne sont pas réclamés"
assert_contains "backup@nas.test:${DEST}/.backupsystem/" "${argv}" \
	"la cible est le dossier de premier niveau"
assert_contains "backup@nas.test:${DEST}/host/" "${argv}" "… et l'arbre de l'hôte"
case ${argv} in
*"backup@nas.test:${DEST}/ "*) fail "la racine du dépôt ne doit jamais être la cible : ${argv}" ;;
*) : ;;
esac

# --- 2. en système, le rsync distant est root : les attributs restent ------
: >"${FAKE_RSYNC_LOG}"
skeleton system
assert_eq "0" "${RC}" "squelette du dépôt en mode système : ${OUTPUT}"
argv=$(cat -- "${FAKE_RSYNC_LOG}")
case ${argv} in
*--no-owner*) fail "en système, -o/-g/-t restent demandés au rsync root : ${argv}" ;;
*) : ;;
esac

# --- 3. un échec de rsync dit sa cause, pas seulement son code -------------
cat >"${fake}/rsync" <<'FAKE'
#!/usr/bin/env bash
printf 'rsync: [generator] failed to set permissions on "…/.": Operation not permitted (1)\n' >&2
exit 23
FAKE
chmod +x -- "${fake}/rsync"
skeleton user
assert_eq "23" "${RC}" "l'échec de rsync remonte tel quel (${RC})"
assert_contains "failed to set permissions" "${OUTPUT}" \
	"la cause est dite, l'appelant n'annonce plus un code nu"

exit 0
