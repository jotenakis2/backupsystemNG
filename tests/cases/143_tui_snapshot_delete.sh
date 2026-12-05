#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : la liste des snapshots que la TUI propose de supprimer.
#
# Le tableau (`list`) ne fait que lire ; la suppression n'existait pas dans la
# TUI, et la seule autre voie était l'élagage, qui ne dit pas « celui-là ». Le
# choix se fait sur `list --json` — donc sur les manifestes, la même source que le
# tableau — et un run sans `--only` écrit le MÊME identifiant dans les deux
# arbres : une entrée, pas deux, et `delete backups ID` l'enlève des deux.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Un `list --json` sonde : deux snapshots, dont un présent dans les deux arbres,
# et un identifiant qui n'apparaît qu'une fois. Les familles changent, les ids
# non — c'est exactement ce que produit un run sans --only.
mkdir -p -- "${TS}/bin"
cat >"${TS}/bin/probe-list" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' '{"hostname":"hote","snapshots":['
printf '%s\n' '{"id":"2026-12-05T15-25-34+0100","family":"system","size_bytes":1,"status":"success","parts":"all","latest":true},'
printf '%s\n' '{"id":"2026-12-05T15-25-34+0100","family":"data","size_bytes":1,"status":"success","parts":"all","latest":true},'
printf '%s\n' '{"id":"2026-12-01T02-05-00+0100","family":"data","size_bytes":1,"status":"success","parts":"all","latest":false}'
printf '%s\n' ']}'
FAKE
chmod +x -- "${TS}/bin/probe-list"

runner=${TS}/probe.sh
cat >"${runner}" <<'PROBE'
set -uo pipefail
for m in util core ui config tui-i18n cmd_tui; do
	# shellcheck source=/dev/null
	source "${BSNG_LIB_DIR}/${m}.sh"
done
TUI_BIN=${PROBE_BIN}
TUI_ARGS=()
_tui_snapshot_ids
PROBE
BSNG_LIB_DIR="${BSNG_ROOT}/lib" PROBE_BIN="${TS}/bin/probe-list" \
	bash "${runner}" >"${TS}/ids.txt" 2>"${TS}/ids.err" ||
	fail "la liste des identifiants a échoué : $(tail -3 "${TS}/ids.err")"

ids=$(cat -- "${TS}/ids.txt")
# Deux identifiants, pas trois : celui des deux arbres ne compte qu'une fois.
assert_eq 2 "$(grep -c . <<<"${ids}")" "un identifiant par snapshot, pas par arbre"
# Du plus récent au plus ancien : la liste se lit comme le tableau.
assert_eq "2026-12-05T15-25-34+0100" "$(head -1 <<<"${ids}")" \
	"le snapshot le plus récent vient en tête"
assert_contains "2026-12-01T02-05-00+0100" "${ids}" "le plus ancien est proposé aussi"

# Et un dépôt vide ne propose rien : la TUI dit qu'il n'y a aucun snapshot au
# lieu d'ouvrir un menu vide.
cat >"${TS}/bin/probe-empty" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' '{"hostname":"hote","snapshots":['
printf '%s\n' ']}'
FAKE
chmod +x -- "${TS}/bin/probe-empty"
BSNG_LIB_DIR="${BSNG_ROOT}/lib" PROBE_BIN="${TS}/bin/probe-empty" \
	bash "${runner}" >"${TS}/ids-vide.txt" 2>&1 ||
	fail "la liste d'un dépôt vide a échoué"
assert_eq 0 "$(grep -c . "${TS}/ids-vide.txt")" "aucun identifiant pour un dépôt vide"

ok "la TUI propose chaque snapshot une fois, du plus récent au plus ancien"
