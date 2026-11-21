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

sandbox_init

# Le bac à sable contient déjà alice/notes.txt et alice/docs/a.txt ; on ajoute
# un troisième fichier.
printf 'b\n' >"${HOME_SRC}/alice/b.txt"

# --- premier passage : tout est écrit -------------------------------------
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "premier backup : ${OUTPUT}"
assert_contains "3 fichiers écrits" "${OUTPUT}" "bilan en fichiers écrits"
if [[ ${OUTPUT} == *"entrées"* ]]; then
	fail "le bilan ne doit plus parler d'entrées : ${OUTPUT}"
fi

# --- second passage, rien de changé : aucun fichier écrit ------------------
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "second backup : ${OUTPUT}"
assert_contains "aucun fichier écrit" "${OUTPUT}" "run dédupliqué annoncé"
if [[ ${OUTPUT} == *"fichiers écrits"* ]]; then
	fail "un run sans écriture ne doit pas annoncer de fichiers écrits : ${OUTPUT}"
fi

# --- un fichier modifié : un seul fichier écrit ---------------------------
printf 'modifié\n' >"${HOME_SRC}/alice/b.txt"
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "troisième backup : ${OUTPUT}"
assert_contains "1 fichier écrit" "${OUTPUT}" "un seul fichier réécrit"

printf 'compteur de fichiers écrits : ok\n'
