#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Écrit une clé directement dans le fichier : depuis que `config set` valide la
# valeur avant de l'écrire, il refuse ce que ces cas veulent tester (le refus au
# moment du run, sur un fichier déjà cassé).
conf_put() {
	local key=$1 value=$2
	KEY="${key}" VAL="${value}" awk '
		BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"]; done = 0 }
		$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; done = 1; next }
		{ print }
		END { if (!done) printf "%s=\"%s\"\n", k, v }
	' "${CONF}" >"${CONF}.tmp" && mv -f -- "${CONF}.tmp" "${CONF}"
}

# --- caches semés dans la partie complète ---------------------------------
mkdir -p -- "${ROOT_SRC}/var/cache/pkg" "${ROOT_SRC}/opt/app/GPUCache" "${ROOT_SRC}/opt/app/Code Cache/js"
printf 'cache\n' >"${ROOT_SRC}/var/cache/pkg/a"
printf 'gpu\n' >"${ROOT_SRC}/opt/app/GPUCache/f"
printf 'code\n' >"${ROOT_SRC}/opt/app/Code Cache/js/f"
printf 'important\n' >"${ROOT_SRC}/opt/app/notes.txt"

# --- caches semés dans la partie spécifique -------------------------------
for d in GPUCache GpuCache "Code Cache" Cache Caches Cache_Data CacheStorage CachedData cache2 shadercache _cacache; do
	mkdir -p -- "${HOME_SRC}/alice/app/${d}"
	printf 'cache\n' >"${HOME_SRC}/alice/app/${d}/f"
done
mkdir -p -- "${HOME_SRC}/alice/projet/cache" "${HOME_SRC}/alice/.nv/GLCache"
printf 'cache\n' >"${HOME_SRC}/alice/projet/cache/obj"
printf 'cache\n' >"${HOME_SRC}/alice/.nv/GLCache/f"
printf 'garde\n' >"${HOME_SRC}/alice/projet/main.c"
mkdir -p -- "${HOME_SRC}/alice/.local/share/Trash/files" "${HOME_SRC}/alice/.Trash-1000/files"
printf 'poubelle\n' >"${HOME_SRC}/alice/.local/share/Trash/files/x"
printf 'poubelle\n' >"${HOME_SRC}/alice/.Trash-1000/files/y"

# --- dépôts de dépendances semés dans la partie spécifique ----------------
mkdir -p -- "${HOME_SRC}/alice/.cargo/registry/src" "${HOME_SRC}/alice/.cargo/bin" "${HOME_SRC}/alice/go/pkg/mod/github.com/pkg"
printf 'crate\n' >"${HOME_SRC}/alice/.cargo/registry/src/lib.rs"
printf 'tool\n' >"${HOME_SRC}/alice/.cargo/bin/cargo-nextest"
printf 'mod\n' >"${HOME_SRC}/alice/go/pkg/mod/github.com/pkg/err.go"

# --- artefacts de compilation et runtimes installés -----------------------
mkdir -p -- "${HOME_SRC}/alice/code/app/target/debug/deps" "${HOME_SRC}/alice/Documents/target" "${HOME_SRC}/alice/.rustup/toolchains/1.99/bin" "${HOME_SRC}/alice/.local/share/mise/installs/node/24/bin"
printf 'obj\n' >"${HOME_SRC}/alice/code/app/target/debug/deps/app.o"
printf 'Signature: 8a477f597d28d172789f06886806bc55\n' >"${HOME_SRC}/alice/code/app/target/CACHEDIR.TAG"
# un dossier nommé target SANS marqueur : il doit être sauvegardé
printf 'budget\n' >"${HOME_SRC}/alice/Documents/target/budget.txt"
printf 'rustc\n' >"${HOME_SRC}/alice/.rustup/toolchains/1.99/bin/rustc"
printf 'node\n' >"${HOME_SRC}/alice/.local/share/mise/installs/node/24/bin/node"

# --- podman : couches exclues, volumes et index conservés -----------------
mkdir -p -- "${HOME_SRC}/alice/.local/share/containers/storage/overlay/abc/diff" "${HOME_SRC}/alice/.local/share/containers/storage/volumes/searx/_data"
printf 'layer\n' >"${HOME_SRC}/alice/.local/share/containers/storage/overlay/abc/diff/f"
printf 'index\n' >"${HOME_SRC}/alice/.local/share/containers/storage/db.sql"
printf 'donnees\n' >"${HOME_SRC}/alice/.local/share/containers/storage/volumes/searx/_data/index.db"

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup avec caches"
id=$(latest_id)
SYSTREE="${SYSSNAPS}/${id}/system"
DATATREE="${DATASNAPS}/${id}/data"

# --- les caches ne sont pas sauvegardés -----------------------------------
assert_missing "${SYSTREE}/var/cache/pkg/a"
assert_missing "${SYSTREE}/opt/app/GPUCache/f"
assert_missing "${SYSTREE}/opt/app/Code Cache/js/f"
assert_exists "${SYSTREE}/opt/app/notes.txt"

for d in GPUCache GpuCache "Code Cache" Cache Caches Cache_Data CacheStorage CachedData cache2 shadercache _cacache; do
	assert_missing "${DATATREE}/alice/app/${d}/f"
done
assert_missing "${DATATREE}/alice/projet/cache/obj"
assert_missing "${DATATREE}/alice/.nv/GLCache/f"
assert_missing "${DATATREE}/alice/.local/share/Trash/files/x"
assert_missing "${DATATREE}/alice/.Trash-1000/files/y"
assert_missing "${DATATREE}/alice/.cargo/registry/src/lib.rs"
assert_missing "${DATATREE}/alice/go/pkg/mod/github.com/pkg/err.go"
assert_missing "${DATATREE}/alice/code/app/target/debug/deps/app.o"
assert_missing "${DATATREE}/alice/code/app/target/CACHEDIR.TAG"
# un target non marqué n'est PAS un artefact de compilation : il reste
assert_exists "${DATATREE}/alice/Documents/target/budget.txt"
# le message nomme ce qui est écarté : un compte seul ne dit pas quoi. La ligne
# est dans la grille : libellé en colonne 1, compte et chemins en colonne 2.
assert_contains "build artifacts excluded (CACHEDIR.TAG)" "${OUTPUT}" "libellé du relevé"
assert_contains "1 directory — alice/code/app/target" "${OUTPUT}" "répertoire écarté nommé dans le journal"
if [[ ${OUTPUT} == *'(s)'* ]]; then
	fail "un message contient encore « (s) » : ${OUTPUT}"
fi
# podman : les couches d'images partent, les volumes et l'index restent
assert_missing "${DATATREE}/alice/.local/share/containers/storage/overlay/abc/diff/f"
assert_exists "${DATATREE}/alice/.local/share/containers/storage/db.sql"
assert_exists "${DATATREE}/alice/.local/share/containers/storage/volumes/searx/_data/index.db"

# les runtimes installés restent sauvegardés (lignes commentées dans le gabarit)
assert_exists "${DATATREE}/alice/.rustup/toolchains/1.99/bin/rustc"
assert_exists "${DATATREE}/alice/.local/share/mise/installs/node/24/bin/node"

# --- le relevé des exclusions est écrit dans le snapshot ------------------
# Un relevé PAR ARBRE : le cache de alice relève de l'arbre data, pas de
# l'arbre system. (Les deux recevaient le fichier commun, donc chacun annonçait
# les exclusions de l'autre.)
assert_exists "${SYSSNAPS}/${id}/logs/exclusions.txt"
assert_exists "${DATASNAPS}/${id}/logs/exclusions.txt"
assert_contains "system part" "$(cat "${SYSSNAPS}/${id}/logs/exclusions.txt")" \
	"l'arbre system porte SA section"
excl=$(cat "${DATASNAPS}/${id}/logs/exclusions.txt")
assert_contains "alice/app/GPUCache" "${excl}" "répertoire exclu listé dans son arbre"
assert_contains "data part" "${excl}" "section de la partie data"
if grep -q 'alice/app/GPUCache' "${SYSSNAPS}/${id}/logs/exclusions.txt"; then
	fail "l'arbre system liste une exclusion de l'arbre data"
fi
# Le journal est découpé par partie : la ligne de la partie data est dans
# l'arbre data, pas dans celui de system.
assert_contains "exclusions (data part)" "$(cat "${DATASNAPS}/${id}/logs/backup.log")" "résumé chiffré dans le journal"

# --- sans EXCLUDE_SIZES, rien n'est mesuré : ni volume ni « non mesurées » --
# « 0 B, 7 entrées non mesurées » laissait croire à une mesure ; par défaut la
# ligne ne doit porter que le compte.
excl_line=$(printf '%s\n' "${OUTPUT}" | grep 'exclusions (data part)' | head -1) || excl_line=""
[[ -n ${excl_line} ]] || fail "résumé d'exclusions absent : ${OUTPUT}"
if [[ ${excl_line} == *"0 B"* || ${excl_line} == *"non mesurée"* ]]; then
	fail "EXCLUDE_SIZES=false : ni volume ni « non mesurée » : ${excl_line}"
fi

# --- EXCLUDE_SIZES=true : le volume suit le compte -------------------------
bsng config set EXCLUDE_SIZES true >/dev/null
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup avec EXCLUDE_SIZES"
excl_line=$(printf '%s\n' "${OUTPUT}" | grep 'exclusions (data part)' | head -1) || excl_line=""
case ${excl_line} in
*"entry excluded, "* | *"entries excluded, "*) : ;;
*) fail "EXCLUDE_SIZES=true : volume attendu après le compte : ${excl_line}" ;;
esac
bsng config set EXCLUDE_SIZES false >/dev/null

# --- le reste est intact --------------------------------------------------
assert_exists "${DATATREE}/alice/.cargo/bin/cargo-nextest"
assert_exists "${DATATREE}/alice/projet/main.c"
assert_exists "${DATATREE}/alice/notes.txt"
assert_exists "${DATATREE}/alice/docs/a.txt"

# --- réglage : rendre les target/ sauvegardés ------------------------------
bsng config set EXCLUDE_BUILD_DIRS false >/dev/null
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup avec EXCLUDE_BUILD_DIRS=false"
id2=$(latest_id)
assert_exists "${DATASNAPS}/${id2}/data/alice/code/app/target/debug/deps/app.o"
# les listes d'exclusion restent maîtresses
assert_missing "${DATASNAPS}/${id2}/data/alice/app/GPUCache/f"
assert_missing "${DATASNAPS}/${id2}/data/alice/.local/share/containers/storage/overlay/abc/diff/f"

# une valeur douteuse ne doit pas « éteindre » le réglage en silence
conf_put EXCLUDE_BUILD_DIRS "peut-etre"
run_capture bsng config check
assert_eq "3" "${RC}" "EXCLUDE_BUILD_DIRS invalide => code 3"

bsng config set EXCLUDE_BUILD_DIRS true >/dev/null
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup avec EXCLUDE_BUILD_DIRS=true"
id3=$(latest_id)
assert_missing "${DATASNAPS}/${id3}/data/alice/code/app/target/debug/deps/app.o"
assert_exists "${DATASNAPS}/${id3}/data/alice/Documents/target/budget.txt"

# --- LOG_EXCLUSIONS=false : plus de relevé des exclusions -----------------
bsng config set LOG_EXCLUSIONS false >/dev/null
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup avec LOG_EXCLUSIONS=false"
id4=$(latest_id)
assert_missing "${SYSSNAPS}/${id4}/logs/exclusions.txt"
bsng config set LOG_EXCLUSIONS true >/dev/null

printf 'exclusions de caches : ok\n'
