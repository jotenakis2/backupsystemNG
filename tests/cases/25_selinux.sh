#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : volet SELinux — relevé des règles locales à la sauvegarde, décision de
# relabeling à la restauration.
#
# Les étiquettes ne sont pas archivées fichier par fichier : la politique les
# recalcule (restorecon). Ce qui est archivé, ce sont les règles locales que la
# politique ne sait pas reconstruire (fcontext personnalisés, booléens, ports).
# L'import n'est jamais exécuté d'office : il modifie la politique du système.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# shellcheck source=../../lib/ui.sh
source "${BSNG_ROOT}/lib/ui.sh" 2>/dev/null || true
# shellcheck source=../../lib/core.sh
source "${BSNG_ROOT}/lib/core.sh" 2>/dev/null || true
# shellcheck source=../../lib/util.sh
source "${BSNG_ROOT}/lib/util.sh" 2>/dev/null || true
# shellcheck source=../../lib/config.sh
source "${BSNG_ROOT}/lib/config.sh" 2>/dev/null || true
# shellcheck source=../../lib/repo.sh
source "${BSNG_ROOT}/lib/repo.sh" 2>/dev/null || true
# shellcheck source=../../lib/dest.sh
source "${BSNG_ROOT}/lib/dest.sh" 2>/dev/null || true
# shellcheck source=../../lib/cmd_restore.sh
source "${BSNG_ROOT}/lib/cmd_restore.sh" 2>/dev/null || true

# `restore_selinux` lit le snapshot PAR LE DÉPÔT (indispensable en ssh, où
# `${snap}` est un chemin du serveur). Un appel direct doit donc fournir ce que
# `ctx_load` pose : sinon repo_rel/repo_dir_exists n'ont ni racine ni transport.
DEST_RAW=${DEST}
CFG[DEST_TRANSPORT]=local

mkdir -p -- "${TS}/fakebin" "${TS}/snap/meta/selinux" "${TS}/restored"
cat >"${TS}/fakebin/restorecon" <<EOS
#!/usr/bin/env bash
printf '%s\\n' "\$*" >>"${TS}/restorecon.log"
EOS
cat >"${TS}/fakebin/getenforce" <<'EOS'
#!/usr/bin/env bash
printf 'Enforcing\n'
EOS
chmod +x -- "${TS}/fakebin/restorecon" "${TS}/fakebin/getenforce"
PATH="${TS}/fakebin:${PATH}"

# --- 1. sauvegarde : SELinux actif, aucun semanage sur ce poste ------------
printf '1\n' >"${TS}/selinux-enforce-marker"
mkdir -p -- "${TS}/selinux"
printf '1\n' >"${TS}/selinux/enforce"
run_capture env SELINUX_FS="${TS}/selinux" PATH="${PATH}" \
	"${BSNG_BIN}" --no-color --config "${CONF}" backup --only system
assert_eq "0" "${RC}" "backup system avec SELinux simulé : ${OUTPUT}"
snap=$(find "${DEST}" -mindepth 4 -maxdepth 4 -type d -path '*/snapshots/system/*' | sort | head -1)
assert_exists "${snap}/meta/selinux/status.txt"
assert_contains "enforce=" "$(cat "${snap}/meta/selinux/status.txt")" "statut SELinux relevé"
assert_missing "${snap}/meta/selinux/semanage.txt"
# règles locales telles qu'une Fedora en porterait
printf 'fcontext -a -t httpd_sys_content_t "/srv/www(/.*)?"\n' >"${snap}/meta/selinux/semanage.txt"

# --- 2. restauration sur une machine sans SELinux --------------------------
SELINUX_FS="${TS}/pas-de-selinux"
out=$(restore_selinux "${snap}" "${TS}/restored" 2>&1 || true)
assert_contains "SELinux inactive" "${out}" "cible sans SELinux : rien à reposer"

# --- 3. SELinux actif, relabel désactivé (défaut) --------------------------
export SELINUX_FS="${TS}/selinux"
CFG[SELINUX_RELABEL]=false
out=$(restore_selinux "${snap}" "${TS}/restored" 2>&1 || true)
assert_contains "SELINUX_RELABEL=true" "${out}" "relabel non demandé : commande nommée"
assert_contains "semanage missing" "${out}" "règles locales : semanage manquant signalé"
assert_missing "${TS}/restorecon.log"

# --- 4. semanage présent : import nommé, jamais exécuté --------------------
cat >"${TS}/fakebin/semanage" <<EOS
#!/usr/bin/env bash
printf 'import\\n' >>"${TS}/semanage.log"
EOS
chmod +x -- "${TS}/fakebin/semanage"
out=$(restore_selinux "${snap}" "${TS}/restored" 2>&1 || true)
assert_contains "semanage import -f" "${out}" "import proposé à l'utilisateur"
assert_missing "${TS}/semanage.log"

# --- 5. relabel activé : restorecon -R sur la cible ------------------------
CFG[SELINUX_RELABEL]=true
out=$(restore_selinux "${snap}" "${TS}/restored" 2>&1 || true)
assert_contains "SELinux labels reapplied" "${out}" "relabel exécuté"
assert_contains "-R ${TS}/restored" "$(cat "${TS}/restorecon.log")" "restorecon -R sur la cible"

# --- 6. simulation : rien n'est exécuté -----------------------------------
rm -f -- "${TS}/restorecon.log"
OPT_DRY_RUN=1
out=$(restore_selinux "${snap}" "${TS}/restored" 2>&1 || true)
assert_contains "SELinux relabel planned" "${out}" "simulation : relabel annoncé"
assert_missing "${TS}/restorecon.log"

# --- 7. snapshot sans volet SELinux : silence -----------------------------
OPT_DRY_RUN=0
mkdir -p -- "${TS}/snap2/meta"
out=$(restore_selinux "${TS}/snap2" "${TS}/restored" 2>&1 || true)
assert_eq "" "${out}" "snapshot sans SELinux : aucune action"

# --- 8. relabeling confié à la cible (/.autorelabel) -----------------------
# Une cible qui ressemble à une racine système et porte l'unité de relabeling
# reçoit le marqueur ; il ne sert qu'à SON prochain démarrage.
root_target="${TS}/root-target"
mkdir -p -- "${root_target}/etc" "${root_target}/usr/lib/systemd/system"
: >"${root_target}/usr/lib/systemd/system/selinux-autorelabel.service"

OPT_DRY_RUN=0
out=$(restore_autorelabel "${snap}" "${root_target}" 2>&1 || true)
assert_exists "${root_target}/.autorelabel"
assert_contains "relabel at its next boot" "${out}" "marqueur posé et annoncé"

rm -f -- "${root_target}/.autorelabel"

# --- 9. rien à faire quand la source n'était pas étiquetée -----------------
mkdir -p -- "${TS}/snap-plain/meta"
out=$(restore_autorelabel "${TS}/snap-plain" "${root_target}" 2>&1 || true)
assert_eq "" "${out}" "source sans SELinux : aucun marqueur"
assert_missing "${root_target}/.autorelabel"

# --- 10. cible sans l'unité : avertir plutôt que poser un fichier inerte ---
target_bare="${TS}/root-bare"
mkdir -p -- "${target_bare}/etc" "${target_bare}/usr"
out=$(restore_autorelabel "${snap}" "${target_bare}" 2>&1 || true)
assert_contains "has no selinux-autorelabel.service" "${out}" "unité absente signalée"
assert_missing "${target_bare}/.autorelabel"

# --- 11. simulation : le marqueur n'est pas écrit --------------------------
OPT_DRY_RUN=1
out=$(restore_autorelabel "${snap}" "${root_target}" 2>&1 || true)
assert_contains "would write" "${out}" "simulation : marqueur annoncé"
assert_missing "${root_target}/.autorelabel"
OPT_DRY_RUN=0
