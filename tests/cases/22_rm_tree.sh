#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
# shellcheck source=../../lib/util.sh
source "${BSNG_ROOT}/lib/util.sh"

# rm_tree vit dans util.sh et s'arrête par die() (core.sh). Charger tout le
# programme pour trois gardes serait disproportionné : un substitut minimal
# suffit, et il rend le code de sortie lisible dans le cas.
# shellcheck disable=SC2317 # appelée par rm_tree, pas depuis ce fichier
die() {
	local code=$1
	shift
	printf '%s\n' "$*" >&2
	exit "${code}"
}

# --- arborescence profonde, noms tordus, plus de 32 entrées par lot --------
arbre="${TS}/arbre"
mkdir -p -- "${arbre}/a/b/c/d" "${arbre}/avec espace/été" "${arbre}/vide"
printf 'garde\n' >"${TS}/temoin"
for ((i = 1; i <= 120; i++)); do
	printf '%s\n' "${i}" >"${arbre}/a/b/c/d/fichier-${i}"
done
printf 'x\n' >"${arbre}/avec espace/été/note"

assert_exists "${arbre}/a/b/c/d/fichier-120"
run_capture rm_tree "${arbre}"
assert_eq "0" "${RC}" "rm_tree sur une arborescence"
assert_missing "${arbre}"
assert_exists "${TS}/temoin"

# --- chemin absent : succès silencieux, rien d'autre touché ---------------
run_capture rm_tree "${TS}/jamais-cree"
assert_eq "0" "${RC}" "rm_tree sur un chemin absent"

# --- lien symbolique : le lien part, la cible reste ----------------------
mkdir -p -- "${TS}/cible/reste"
printf 'garde\n' >"${TS}/cible/reste/f"
ln -s -- "${TS}/cible" "${TS}/lien"
run_capture rm_tree "${TS}/lien"
assert_eq "0" "${RC}" "rm_tree sur un lien"
assert_missing "${TS}/lien"
assert_exists "${TS}/cible/reste/f"

# --- gardes : la racine et le chemin vide sont refusés --------------------
run_capture rm_tree ""
assert_eq "1" "${RC}" "chemin vide refusé"
run_capture rm_tree "/"
assert_eq "1" "${RC}" "racine refusée"
assert_exists /etc/passwd

# --- la suppression passe bien par xargs en parallèle ---------------------
# sans instrumentation, un rm -rf séquentiel rendrait le même résultat : seul un
# faux xargs dans le PATH prouve que le chemin parallèle est réellement pris
real_xargs=$(command -v xargs) || fail "xargs introuvable sur cette machine"
mkdir -p -- "${TS}/fakebin"
cat >"${TS}/fakebin/xargs" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${XARGS_LOG:?}"
exec "$REAL_XARGS" "$@"
EOS
chmod +x "${TS}/fakebin/xargs"
export XARGS_LOG="${TS}/xargs.log" REAL_XARGS="${real_xargs}"

arbre2="${TS}/arbre2"
mkdir -p -- "${arbre2}/x/y"
printf 'a\n' >"${arbre2}/x/y/f"
: >"${XARGS_LOG}"
PATH="${TS}/fakebin:${PATH}" run_capture rm_tree "${arbre2}"
assert_eq "0" "${RC}" "rm_tree via xargs"
assert_missing "${arbre2}"
appels=$(cat "${XARGS_LOG}")
assert_contains "-0" "${appels}" "entrées séparées par NUL"
assert_contains "-P 8" "${appels}" "flux simultanés demandés à xargs"

printf 'rm_tree : ok\n'
