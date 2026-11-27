#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Une suppression qui échoue n'est pas une suppression.
#
# Mesuré avant correction : un sous-dossier non supprimable dans le snapshot à
# élaguer donnait « incomplete deletion » en WARN, un bilan annonçant « 1
# snapshot deleted · 0 B freed », et un code de sortie 0. Le snapshot restait sur
# le disque. Un minuteur croyait la rétention appliquée, le disque se remplissait,
# et rien ne le disait. Pire : `return 5` était transformé en « unexpected
# failure (code 1) » par le piège ERR.
sandbox_init

mkdir -p "${HOME_SRC}/alice"
echo a >"${HOME_SRC}/alice/a.txt"
bsng config set BACKUP_SYSTEM false >/dev/null
bsng config set KEEP_DATA_LAST 1 >/dev/null
for _ in 1 2; do
	bsng backup --only data >/dev/null
	sleep 1
done

ids() { bsng list --part data --json 2>/dev/null | sed 's/},{/}\n{/g' | sed -n 's/.*"id":"\([^"]*\)".*/\1/p'; }

vieux=$(ids | tail -1)
coince="${REPO}/snapshots/data/${vieux}/data/bloque"
mkdir -p "${coince}"
echo hello >"${coince}/f"
# Un dossier en 0500 : le propriétaire peut lister, pas supprimer son contenu.
chmod 500 "${coince}"

run_capture bsng prune --yes
assert_eq 5 "${RC}" "prune rend le code documenté (EX_BACKUP), pas 1 : ${OUTPUT}"
assert_contains "could not be deleted" "${OUTPUT}" "l'échec est nommé"
assert_contains "retention NOT satisfied" "${OUTPUT}" "…et sa conséquence"
assert_contains "0 snapshots" "${OUTPUT}" "le bilan ne compte pas ce qui n'a pas été supprimé"
case ${OUTPUT} in
*"unexpected failure"*) fail "le piège ERR a repris la main (code transformé en 1)" ;;
*) ok "aucun « unexpected failure » : le code documenté est passé" ;;
esac
# Le rm échoue EN COURS de route : le dossier du snapshot survit, amputé (son
# manifeste peut avoir disparu, donc il ne se liste plus). C'est précisément
# pourquoi la commande doit échouer bruyamment plutôt que rendre 0.
assert_is_dir "${REPO}/snapshots/data/${vieux}"
n_dirs=$(find "${REPO}/snapshots/data" -mindepth 1 -maxdepth 1 -type d | wc -l)
assert_eq 2 "${n_dirs}" "les deux dossiers de snapshot sont encore sur le disque"

# --- et quand tout va bien, le code reste 0 ---------------------------------
chmod 700 "${coince}"
run_capture bsng prune --yes
assert_eq 0 "${RC}" "une suppression qui aboutit rend 0 : ${OUTPUT}"
assert_eq 1 "$(ids | wc -l)" "un seul snapshot reste"

ok "prune : une suppression ratée fait échouer la commande et ne compte pas"
