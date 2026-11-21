#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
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
CFG[RSYNC_ARGS_FULL]="-HXS"
CFG[RSYNC_ARGS_SPECIFIC]="-H"
_rsync_flags_requested A && fail "-HXS ne demande pas A" || true
_rsync_flags_requested X || fail "-HXS demande X"
CFG[RSYNC_ARGS_FULL]="-HAXS"
_rsync_flags_requested A || fail "-HAXS demande A"

# --- 2. relevé des paquets, avec des gestionnaires déterministes -----------
mkdir -p -- "${TS}/fakebin"
cat >"${TS}/fakebin/mise" <<'EOS'
#!/usr/bin/env bash
# mise ls --current : « outil version (état) source demandé »
if [[ ${1:-} == ls ]]; then
	printf 'rire 1.2.3\nzzz 0.9\n'
	exit 0
fi
exit 0
EOS
cat >"${TS}/fakebin/npm" <<'EOS'
#!/usr/bin/env bash
if [[ ${1:-} == ls ]]; then
	printf '/usr/lib\n├── alpha@1.0.0\n└── beta@2.1.0\n'
	exit 0
fi
exit 0
EOS
chmod +x -- "${TS}/fakebin/mise" "${TS}/fakebin/npm"

run_capture env PATH="${TS}/fakebin:${PATH}" \
	"${BSNG_BIN}" --no-color --config "${CONF}" backup --only meta,specific
assert_eq "0" "${RC}" "backup (meta + spécifique) avec gestionnaires simulés : ${OUTPUT}"

snap=$(find "${DEST}" -mindepth 3 -maxdepth 3 -type d -path '*/snapshots/*' | sort | head -1)
[[ -n ${snap} ]] || fail "aucun snapshot créé"

# la ligne nomme l'emplacement exact du dossier des métadonnées
assert_contains "${snap}/meta" "${OUTPUT}" "lien exact des métadonnées dans la sortie"

mise_list="${snap}/meta/packages/mise.list"
assert_exists "${mise_list}"
assert_contains "mise install rire@1.2.3 zzz@0.9" "$(cat "${mise_list}")" \
	"commande de reconstitution mise"
assert_contains "rire@1.2.3" "$(cat "${mise_list}")" "version épinglée dans le relevé"

npm_list="${snap}/meta/packages/npm.list"
assert_exists "${npm_list}"
assert_contains "npm install -g alpha@1.0.0 beta@2.1.0" "$(cat "${npm_list}")" \
	"commande de reconstitution npm"

assert_exists "${snap}/meta/packages/README"

# --- 3. la restauration nomme le relevé ------------------------------------
to="${TS}/restore"
run_capture "${BSNG_BIN}" --no-color --config "${CONF}" restore \
	--snapshot "$(basename "${snap}")" --part specific --to "${to}" --mkdir
assert_eq "0" "${RC}" "restauration : ${OUTPUT}"
assert_contains "meta/packages/README" "${OUTPUT}" "la restauration cite le relevé"
