#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Un manifeste ILLISIBLE n'est pas un snapshot en échec.
#
# `snap_is_healthy` lisait STATUS et traitait toute lecture ratée comme « pas
# sain ». Or `snap_keep_set` ne retient que les snapshots sains, et
# `snap_prune_plan` supprime tout le reste : une erreur de lecture passagère
# (NFS, droits, manifeste abîmé) faisait donc supprimer un snapshot parfaitement
# bon, par le minuteur, sans témoin. Mesuré avant correction : le snapshot le
# plus récent, manifeste en chmod 000, sortait dans to_delete.
#
# La santé a maintenant trois états (ok, failed, unknown) et un « unknown » est
# GARDÉ, jamais élagué.
sandbox_init

mkdir -p "${HOME_SRC}/alice"
echo a >"${HOME_SRC}/alice/a.txt"
bsng config set BACKUP_SYSTEM false >/dev/null
bsng config set KEEP_DATA_LAST 3 >/dev/null
for _ in 1 2 3 4 5; do
	bsng backup --only data >/dev/null
	sleep 1
done

ids() { bsng list --part data --json 2>/dev/null | sed 's/},{/}\n{/g' | sed -n 's/.*"id":"\([^"]*\)".*/\1/p'; }

recent=$(ids | head -1)
manifeste="${REPO}/snapshots/data/${recent}/manifest.env"
assert_exists "${manifeste}"
chmod 000 "${manifeste}"
[[ -r ${manifeste} ]] && fail "le manifeste devrait être illisible"
ok "manifeste rendu illisible (chmod 000)"

# --- 1. le plan épargne le snapshot illisible -----------------------------
run_capture bsng prune --dry-run --json
assert_eq 0 "${RC}" "plan d'élagage : ${OUTPUT}"
case ${OUTPUT} in
*"\"to_delete_ids\":["*"${recent}"*) fail "le snapshot au manifeste illisible est proposé à la suppression : ${OUTPUT}" ;;
*) ok "le snapshot au manifeste illisible n'est pas proposé à la suppression" ;;
esac
assert_contains '"to_delete":2' "${OUTPUT}" "deux snapshots partent, les deux plus anciens"

# --- 2. l'avertissement nomme la cause ------------------------------------
run_capture bsng prune --dry-run
assert_contains "unreadable manifest" "${OUTPUT}" "l'avertissement nomme le manifeste illisible"
assert_contains "${recent}" "${OUTPUT}" "l'avertissement nomme le snapshot concerné"

# --- 3. un prune réel le laisse en place ----------------------------------
run_capture bsng prune --yes
assert_eq 0 "${RC}" "prune réel : ${OUTPUT}"
assert_is_dir "${REPO}/snapshots/data/${recent}"
assert_eq 3 "$(ids | wc -l)" "trois snapshots restants (deux supprimés)"

# --- 4. garde-fou : si le seul snapshot gardable est illisible, on refuse --
# KEEP_DATA_LAST=1 : le « gardé » serait justement l'illisible. Élaguer, ce
# serait ne garder aucun snapshot dont l'état est connu — on refuse.
for _ in 1 2; do
	bsng backup --only data >/dev/null
	sleep 1
done
bsng config set KEEP_DATA_LAST 1 >/dev/null
recent=$(ids | head -1)
manifeste="${REPO}/snapshots/data/${recent}/manifest.env"
chmod 000 "${manifeste}"
avant=$(ids | wc -l)
run_capture bsng prune --yes
assert_eq 4 "${RC}" "prune refuse de ne garder aucun snapshot d'état connu"
assert_contains "no healthy snapshot would be kept" "${OUTPUT}" "le refus dit pourquoi"
assert_eq "${avant}" "$(ids | wc -l)" "aucun snapshot supprimé par ce refus"
chmod 644 "${manifeste}"

ok "manifeste illisible : snapshot gardé, jamais élagué, refus si c'est le seul"
