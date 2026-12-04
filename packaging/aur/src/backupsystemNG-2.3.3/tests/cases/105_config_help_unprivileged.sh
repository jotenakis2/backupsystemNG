#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 105 — `config help` sans privilège.
#
# La configuration réelle est en 600 root : un simple utilisateur ne peut pas la
# lire. Jusqu'ici `config help` appelait `config_load` d'abord et mourait sur
# « configuration file unreadable » — donc les NOMS et les TYPES des clés, qui ne
# dépendent d'aucun fichier, exigeaient sudo.
#
# Ce cas rend le fichier illisible pour son propriétaire (chmod 000 : root seul
# passerait, et le harnais n'est pas root) et vérifie les trois choses qui
# comptent : la liste sort toujours, le type aussi, la valeur s'explique au lieu
# d'être inventée — et rien ne meurt.

chmod 000 -- "${CONF}"

run_capture bsng --no-color config help
assert_eq "0" "${RC}" "config help sur un fichier illisible : ${OUTPUT}"
assert_contains "DATA_ROOT" "${OUTPUT}" "la liste des clés sort sans lire le fichier"
assert_contains "DATA_PATHS" "${OUTPUT}" "les clés de données sont là"
assert_contains "values not shown" "${OUTPUT}" "l'absence de valeur est dite"
if [[ ${OUTPUT} == *"unreadable"* ]]; then
	fail "config help ne doit plus mourir sur un fichier illisible"
fi

run_capture bsng --no-color config help DATA_ROOT
assert_eq "0" "${RC}" "config help DATA_ROOT sur un fichier illisible : ${OUTPUT}"
assert_contains "absolute path" "${OUTPUT}" "le type est donné sans lire le fichier"
assert_contains "not read" "${OUTPUT}" "la valeur manquante s'explique"
assert_contains "Data family" "${OUTPUT}" "l'explication de la clé reste disponible"

# une clé inconnue reste une erreur d'usage, même sans fichier lisible
run_capture bsng --no-color config help PAS_UNE_CLE
assert_eq "2" "${RC}" "clé inconnue : code d'usage attendu"

# --- fichier lisible : la valeur courante revient --------------------------
chmod 600 -- "${CONF}"
run_capture bsng --no-color config help DATA_PATHS
assert_eq "0" "${RC}" "config help DATA_PATHS, fichier lisible : ${OUTPUT}"
assert_contains "DATA_PATHS" "${OUTPUT}" "la clé est nommée"
if [[ ${OUTPUT} == *"not read"* ]]; then
	fail "fichier lisible : la valeur doit être affichée"
fi

ok "config help liste les clés sans privilège, et n'invente jamais une valeur"
