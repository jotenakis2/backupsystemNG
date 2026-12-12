#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : delete, prune et archive en mode --user.
#
# Le mode tient une promesse simple sur ces trois commandes : elles ne parlent
# QUE de la famille data. Une famille système annoncée par `prune`, une cible
# `delete system` qui répond « no snapshot », ou un élagage qui déciderait du
# sort d'un arbre inexistant laisseraient croire qu'un dépôt de compte est un
# dépôt de machine amputé.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

home=${TS}/home/alice
mkdir -p -- "${home}/docs"
printf 'v1\n' >"${home}/notes.txt"
printf 'd\n' >"${home}/docs/a.txt"

export BSNG_TEST_HOME=${home}
export XDG_CONFIG_HOME=${TS}/xdg
export XDG_STATE_HOME=${TS}/state
center=${XDG_CONFIG_HOME}/backupsystemNG
dest=${TS}/repo
mkdir -p -- "${dest}"

ub() { "${BSNG_BIN}" --no-color --user "$@"; }

run_capture ub init --destination "${dest}" --transport local
assert_eq "0" "${RC}" "init --user — ${OUTPUT}"
CONF=${center}/backupsystemNG.conf
export CONF

# Deux snapshots : l'un restera, l'autre servira à la suppression.
run_capture ub backup
assert_eq "0" "${RC}" "première sauvegarde — ${OUTPUT}"
sleep 1
printf 'v2\n' >"${home}/notes.txt"
run_capture ub backup
assert_eq "0" "${RC}" "seconde sauvegarde — ${OUTPUT}"

host_label=$(sed -n 's/.*"host_label": "\([^"]*\)".*/\1/p' -- "${dest}/.backupsystem/identity.json")
snap_root=${dest}/${host_label}/snapshots/data
mapfile -t snaps < <(find "${snap_root}" -mindepth 1 -maxdepth 1 -type d | sort)
assert_eq "2" "${#snaps[@]}" "deux snapshots sur le disque — ${snaps[*]}"

# --- 1. delete backups : un snapshot, l'autre intact ----------------------
victim=${snaps[0]##*/}
run_capture ub delete backups "${victim}" --yes
assert_eq "0" "${RC}" "delete backups en --user — ${OUTPUT}"
assert_missing "$(dirname -- "${snaps[0]}")/${victim}"
assert_is_dir "${snaps[1]}"

# --- 2. les cibles propres à la machine sont refusées ---------------------
run_capture ub delete system
assert_eq "2" "${RC}" "delete system en --user : erreur d'usage"
assert_contains "no system tree" "${OUTPUT}" "le refus dit pourquoi"

run_capture ub prune --only system
assert_eq "2" "${RC}" "prune --only system en --user : erreur d'usage"
assert_contains "data family only" "${OUTPUT}" "le refus nomme la famille"

# --- 3. prune sans --only ne parle que de data ---------------------------
run_capture ub prune --yes
assert_eq "0" "${RC}" "prune en --user — ${OUTPUT}"
assert_contains "data" "${OUTPUT}" "l'élagage annonce la famille data"
case ${OUTPUT} in
*"(system)"*) fail "prune parle d'un arbre système inexistant : ${OUTPUT}" ;;
*) ;;
esac
assert_is_dir "${snaps[1]}"   # KEEP_DATA_LAST=3 : le second snapshot reste

# --- 4. archive : un fichier local, hors du dépôt ------------------------
out=${TS}/out
mkdir -p -- "${out}"
run_capture ub archive --output "${out}"
assert_eq "0" "${RC}" "archive --output en --user — ${OUTPUT}"
count=$(find "${out}" -maxdepth 1 -name '*.tar.zst' | wc -l)
assert_eq "1" "${count}" "une archive data écrite"
case ${OUTPUT} in
*"archive created (system)"*) fail "archive en --user a produit une archive système : ${OUTPUT}" ;;
*) ;;
esac

# --- 5. l'état de version vit chez le compte -----------------------------
# `update --check` interroge l'API GitHub : une doublure, comme le cas 102.
# Sans elle ce cas dépendait du réseau et du quota de l'API — mesuré en CI :
# « no answer from the release repository », donc aucun état écrit, et
# l'assertion ci-dessous rougissait la porte pour une raison qui n'appartient
# pas au produit.
fake_bin=${TS}/fakebin
mkdir -p -- "${fake_bin}"
printf '%s\n' '#!/usr/bin/env bash' "printf '{\"tag_name\": \"v9.9.9\"}\\n'" \
	>"${fake_bin}/curl"
chmod +x -- "${fake_bin}/curl"
export PATH="${fake_bin}:${PATH}"
run_capture ub update --check
assert_eq "0" "${RC}" "update --check en --user — ${OUTPUT}"
assert_exists "${XDG_STATE_HOME}/backupsystemNG/update-check.env"
assert_eq "9.9.9" "$(sed -n 's/^LATEST=//p' "${XDG_STATE_HOME}/backupsystemNG/update-check.env")" \
	"l'état de version enregistre la réponse distante"

ok "delete, prune et archive en --user : data seulement, refus nommés, état chez le compte"
