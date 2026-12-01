#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck disable=SC2310 # prédicats testés dans une condition : set -e n'a pas de prise sur leurs corps
# shellcheck source=../lib.sh
#
# Cas : -A retiré sur une destination réseau, et relevé des paquets hors pacman.
#
# 1. `_rsync_flags` doit rendre -aHAXS sur un disque local, et -aHXS quand la
#    destination ne sait pas stocker d'ACL (NFS/CIFS répondent EOPNOTSUPP :
#    chaque fichier paie un aller-retour pour un refus, et rsync sort en 23).
# 2. Le snapshot doit porter meta/packages/<gestionnaire>.list avec la commande
#    de reconstitution en tête, et la restauration doit la nommer.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. options rsync : unité, avec la détection neutralisée ---------------
# shellcheck source=../../lib/cmd_backup.sh
source "${BSNG_ROOT}/lib/cmd_backup.sh" 2>/dev/null || true

# -a n'est plus du ressort de la configuration : le code le pose. Ce que la
# fonction manipule, ce sont les options supplémentaires.
dest_ignores_acls() { return 1; }
dest_supports_xattrs() { return 0; }
assert_eq "-HXS" "$(_rsync_flags "-HXS")" "destination locale : tout conservé"
dest_ignores_acls() { return 0; }
assert_eq "-HXS" "$(_rsync_flags "")" "option vide : repli -HXS, sans -A"
# la valeur peut être plusieurs mots : un jeton qui ne portait que A doit
# disparaître, pas laisser un « - » orphelin que rsync refuserait
assert_eq "-H -X" "$(_rsync_flags "-H -A -X")" "plusieurs mots : -A retiré, -X conservé"
assert_eq "" "$(_rsync_flags "-A")" "jeton réduit à -A : vidé"

# -X dépend, pour NFS, de la version négociée : avant 4.2 il ne peut rien
# stocker et coûte un aller-retour par fichier.
dest_ignores_acls() { return 1; }
dest_supports_xattrs() { return 1; }
assert_eq "-HS" "$(_rsync_flags "-HXS")" "xattrs non stockables : -X retiré"
assert_eq "-HAS" "$(_rsync_flags "-HAS")" "destination qui accepte les ACL : -A reste"
dest_ignores_acls() { return 0; }
dest_supports_xattrs() { return 1; }
assert_eq "-HS" "$(_rsync_flags "-HAS")" "NFS < 4.2 : -A retiré (X n'était pas demandé)"
dest_ignores_acls() { return 0; }
dest_supports_xattrs() { return 0; }
assert_eq "-HS" "$(_rsync_flags "-HAS")" "NFS 4.2 : -A retiré, rien d'autre"

# le journal ne doit annoncer que ce qui était réellement demandé : une valeur
# sans A (par exemple -H) ne doit pas produire « -A retiré »
declare -A CFG=()
CFG[RSYNC_ARGS_SYSTEM]="-HXS"
CFG[RSYNC_ARGS_DATA]="-H"
_rsync_flags_requested A && fail "-HXS ne demande pas A" || true
_rsync_flags_requested X || fail "-HXS demande X"
CFG[RSYNC_ARGS_SYSTEM]="-HAXS"
_rsync_flags_requested A || fail "-HAXS demande A"

# --- 2. relevé des paquets : nominatif, produit par le vrai run ------------
# Le contenu déterministe (par compte, avec des faux gestionnaires) est couvert
# par le cas 42 ; ici on vérifie l'intégration : le run écrit des fichiers
# suffixés du compte, et plus les anciens noms sans suffixe.
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" backup --only system
assert_eq "0" "${RC}" "backup (system, métadonnées comprises) : ${OUTPUT}"

snap=$(find "${DEST}" -mindepth 4 -maxdepth 4 -type d -path '*/snapshots/system/*' | sort | head -1)
[[ -n ${snap} ]] || fail "aucun snapshot créé"

# la ligne « fichiers » sépare les données des métadonnées, et les deux
# s'additionnent pour donner le total du manifeste
assert_contains "(+ " "${OUTPUT}" "part des métadonnées annoncée"
assert_contains " metadata)" "${OUTPUT}" "part des métadonnées nommée"

# L'emplacement exact du dossier des métadonnées est une information de reprise :
# elle va au journal, pas au milieu du récapitulatif.
log23=${SNAPS}/system/$(latest_id system)/logs/backup.log
assert_contains "${snap}/meta" "$(cat -- "${log23}")" "lien exact des métadonnées au journal"

me=$(id -un)
assert_exists "${snap}/meta/packages/README"
assert_missing "${snap}/meta/packages/mise.list"
assert_missing "${snap}/meta/packages/npm.list"
# Sur une machine sans gestionnaire hors pacman, aucun fichier n'est produit :
# la forme est vérifiée quand il y en a un, sans exiger leur présence (la CI
# n'a ni mise ni npm).
for f in "${snap}/meta/packages/"*-"${me}".list; do
	[[ -f ${f} ]] || continue
	assert_contains "install" "$(sed -n '1,3p' "${f}")" "commande de reconstitution dans $(basename -- "${f}")"
done

assert_exists "${snap}/meta/packages/README"

# --- 3. la restauration nomme le relevé ------------------------------------
to="${TS}/restore"
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" restore \
	--snapshot "$(basename "${snap}")" --part system --to "${to}" --mkdir
assert_eq "0" "${RC}" "restauration : ${OUTPUT}"
# Le relevé n'est plus cité à l'écran : il est au JOURNAL (avec la durée et les
# capacités), pour ne pas encombrer le bloc de fin.
rlog=$(find "${DEST}/.backupsystem/logs" -maxdepth 1 -name 'restore-*.log' -printf '%T@ %p\n' 2>/dev/null |
	sort -n | tail -1 | cut -d' ' -f2-)
assert_contains "meta/packages/README" "$(cat "${rlog}" 2>/dev/null)" "la restauration cite le relevé (journal)"
if printf '%s\n' "${OUTPUT}" | grep -q 'meta/packages/README'; then
	fail "le relevé s'affiche encore à l'écran"
fi
