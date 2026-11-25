#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : le bilan d'une partie compte les fichiers ÉCRITS, pas les lignes du
# journal de rsync.
#
# Constaté : « sauvegarde spécifique de /home — 322 entrées · 01m21s » sur un
# run qui n'avait presque rien écrit. Le compteur lisait tout le journal de
# progression, donc il additionnait les ~17 lignes de statistiques de rsync
# (--stats) aux vrais transferts, et le mot « entrées » laissait croire au
# nombre d'entrées de la source.
#
# Attendu : le nombre de fichiers réguliers écrits, et « aucun fichier écrit »
# quand tout était déjà lié par --link-dest.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

# shellcheck source=/dev/null
. "${BSNG_ROOT}/lib/util.sh"
# shellcheck source=/dev/null
. "${BSNG_ROOT}/lib/core.sh"
# shellcheck source=/dev/null
. "${BSNG_ROOT}/lib/cmd_backup.sh"

sandbox_init

# Le bac à sable contient déjà alice/notes.txt et alice/docs/a.txt ; on ajoute
# un troisième fichier.
printf 'b\n' >"${HOME_SRC}/alice/b.txt"

# --- premier passage : tout est écrit -------------------------------------
run_capture bsng backup --only data
assert_eq "0" "${RC}" "premier backup : ${OUTPUT}"
assert_contains "3 files written" "${OUTPUT}" "bilan en fichiers écrits"
if [[ ${OUTPUT} == *"entrées"* ]]; then
	fail "le bilan ne doit plus parler d'entrées : ${OUTPUT}"
fi

# --- second passage, rien de changé : aucun fichier écrit ------------------
run_capture bsng backup --only data
assert_eq "0" "${RC}" "second backup : ${OUTPUT}"
assert_contains "no file written" "${OUTPUT}" "run dédupliqué annoncé"
# Et le bilan du snapshot dit POURQUOI il n'a rien écrit, au lieu d'afficher un
# volume dérisoire face à la taille apparente (2,9 Kio pour 53 Gio se lisait
# comme une mesure cassée).
assert_contains "nothing new" "${OUTPUT}" "le bilan explique la déduplication"
if [[ ${OUTPUT} == *"files written"* ]]; then
	fail "un run sans écriture ne doit pas annoncer de fichiers écrits : ${OUTPUT}"
fi

# --- locale française : « 6.000.000 » ne doit pas se lire « 6 » -----------
# rsync sépare les milliers selon la LOCALE (virgule en anglais, point en
# français). Le bilan additionnait les chiffres jusqu'au premier séparateur et
# annonçait « 6 B » pour six mégaoctets réellement transférés.
if locale -a 2>/dev/null | grep -qix 'fr_FR.utf8'; then
	head -c 4000000 /dev/urandom >"${HOME_SRC}/alice/gros.bin"
	run_capture env LANG=fr_FR.UTF-8 LC_ALL=fr_FR.UTF-8 "${BSNG_BIN}" --no-color --config "${CONF}" backup --only data
	assert_eq "0" "${RC}" "backup en locale française : ${OUTPUT}"
	if [[ ${OUTPUT} == *"data written"*" B ("* ]]; then
		fail "volume écrit lu au premier séparateur de milliers : ${OUTPUT}"
	fi
	assert_contains "MiB" "${OUTPUT}" "le volume écrit tient compte de la locale"
fi

# --- un fichier modifié : un seul fichier écrit ---------------------------
printf 'modifié\n' >"${HOME_SRC}/alice/b.txt"
run_capture bsng backup --only data
assert_eq "0" "${RC}" "troisième backup : ${OUTPUT}"
assert_contains "1 file written" "${OUTPUT}" "un seul fichier réécrit"

# --- la source du compte : les statistiques de rsync, pas le journal d'items --
# Défaut constaté sur une vraie sauvegarde de / en ssh : « no file written ·
# 05m26s » alors que 30 Gio étaient passés. Le compte venait du journal
# d'éléments (--log-file), qui peut rester vide ; les statistiques de rsync,
# elles, sont toujours écrites à la fin du transfert.
# Journal SANS aucune ligne d'élément : seul le bloc de statistiques est là.
cat >"${TS}/stats.log" <<'EOF'
sending incremental file list
Number of files: 1,235 (reg: 1,000, dir: 234, link: 1)
Number of created files: 1,234 (reg: 1,000, dir: 234)
Number of regular files transferred: 1,000
Total file size: 30,000,000 bytes
sent 30,001,234 bytes  received 35 bytes  92,000,000.00 bytes/sec
EOF
assert_eq "1000" "$(rsync_stats_files_written "${TS}/stats.log")" "compte lu dans les statistiques"
# Une tranche sans statistiques (les parties partagent le journal) ne rend rien :
# l'appelant doit pouvoir se replier, pas afficher un zéro trompeur.
if rsync_stats_files_written "${TS}/stats.log" "$(stat -c %s "${TS}/stats.log")"; then
	fail "une tranche finissant avant les statistiques ne doit rien rendre"
fi
# Et le journal d'éléments reste le repli quand les statistiques manquent.
cat >"${TS}/items.log" <<'EOF'
2026/11/23 16:41:36 [1] >f+++++++++
2026/11/23 16:41:36 [1] >f+++++++++
EOF
assert_eq "2" "$(rsync_written_files "${TS}/items.log")" "repli sur le journal d'éléments"
ok "le compte vient des statistiques de rsync, le journal d'items en repli"

# --- trois états du bilan, pas deux ----------------------------------------
# « aucun fichier écrit » est une MESURE ; un compte introuvable n'est pas un
# zéro. Sur une vraie sauvegarde de / en ssh, le journal est arrivé sans les
# statistiques de rsync et le bilan annonçait « no file written » après 30 Gio.
d5=$(fmt_duration 5)
assert_eq "no file written · ${d5}" "$(_part_bilan 0 1 5)" "zéro mesuré : rien n'a été écrit"
assert_eq "12 files written · ${d5}" "$(_part_bilan 12 1 5)" "compte mesuré"
assert_eq "1 file written · ${d5}" "$(_part_bilan 1 1 5)" "singulier"
case $(_part_bilan 0 0 5) in
*"count unavailable"*) ok "compte introuvable annoncé comme tel" ;;
*) fail "un compte introuvable doit le dire, pas afficher zéro : $(_part_bilan 0 0 5)" ;;
esac

printf 'compteur de fichiers écrits : ok\n'
