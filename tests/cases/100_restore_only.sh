#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 100 — restauration d'UN fichier ou d'UN dossier, dans les deux arbres.
#
# `--only` existait pour la partie system seulement : `--part data` était refusé
# avec « the path is relative to the root of the system snapshot », alors que
# c'est le cas le plus fréquent (un fichier à récupérer dans un home) et que le
# commentaire de `restore_target` annonçait déjà qu'une restauration partielle
# en data était légitime. Le chemin nommé est relatif à la racine de l'arbre lu
# (`/` pour system, DATA_ROOT pour data), et l'arborescence est recréée sous
# `--to`.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
bsng --quiet backup >/dev/null
id_s=$(latest_id system)
id_d=$(latest_id data)

# --- 1. un fichier de l'arbre system --------------------------------------
run_capture bsng restore --snapshot "${id_s}" --part system --only etc/motd --to "${TS}/s1"
assert_eq "0" "${RC}" "fichier system restauré : ${OUTPUT}"
# Sous --only on redemande UN chemin : l'avertissement « system part only »
# parlait d'arbres entiers, il n'a pas lieu d'être ici.
if printf '%s' "${OUTPUT}" | grep -q 'system part only'; then
	fail "avertissement de complémentarité émis sous --only"
fi
assert_eq "bienvenue" "$(cat "${TS}/s1/etc/motd")" "contenu du fichier"
assert_missing "${TS}/s1/usr" "seul le fichier nommé est écrit"
assert_missing "${TS}/s1/var" "rien d'autre que le chemin demandé"

# --- 2. un dossier de l'arbre system --------------------------------------
run_capture bsng restore --snapshot "${id_s}" --part system --only usr/bin --to "${TS}/s2"
assert_eq "0" "${RC}" "dossier system restauré : ${OUTPUT}"
assert_exists "${TS}/s2/usr/bin/tool" "contenu du dossier"
assert_missing "${TS}/s2/etc" "les frères du dossier ne sont pas écrits"

# --- 3. un dossier de l'arbre data (le cas qui manquait) ------------------
run_capture bsng restore --snapshot "${id_d}" --part data --only alice/docs --to "${TS}/d1"
assert_eq "0" "${RC}" "dossier data restauré : ${OUTPUT}"
assert_eq "doc" "$(cat "${TS}/d1/alice/docs/a.txt")" "contenu du dossier data"
assert_missing "${TS}/d1/alice/notes.txt" "seul le dossier nommé est écrit"

# --- 4. un fichier de l'arbre data ---------------------------------------
run_capture bsng restore --snapshot "${id_d}" --part data --only alice/notes.txt --to "${TS}/d2"
assert_eq "0" "${RC}" "fichier data restauré : ${OUTPUT}"
assert_eq "notes" "$(cat "${TS}/d2/alice/notes.txt")" "contenu du fichier data"

# --- 5. les droits suivent ------------------------------------------------
run_capture bsng restore --snapshot "${id_s}" --part system --only var/log/syslog --to "${TS}/s3"
assert_eq "0" "${RC}" "fichier restauré pour le mode"
assert_eq "$(stat -c %a "${ROOT_SRC}/var/log/syslog")" "$(stat -c %a "${TS}/s3/var/log/syslog")" \
	"le mode de la source est conservé"

# --- 6. un chemin absent n'est pas un succès ------------------------------
run_capture bsng restore --snapshot "${id_s}" --part system --only etc/nexiste-pas --to "${TS}/s4"
assert_eq "4" "${RC}" "chemin absent => code 4"
assert_contains "path missing from the snapshot" "${OUTPUT}" "le refus nomme le chemin"
run_capture bsng restore --snapshot "${id_d}" --part data --only alice/nexiste-pas --to "${TS}/d3"
assert_eq "4" "${RC}" "chemin absent en data => code 4"

# --- 7. un chemin qui remonte est refusé ----------------------------------
run_capture bsng restore --snapshot "${id_s}" --part system --only etc/../../etc/motd --to "${TS}/s5"
assert_eq "2" "${RC}" "'..' refusé"
assert_contains "path refused" "${OUTPUT}" "le refus le dit"

# --- 8. --only sans --part : ambigu entre les deux arbres, donc refusé ----
run_capture bsng restore --snapshot "${id_s}" --only etc/motd --to "${TS}/s6"
assert_eq "2" "${RC}" "--only sans --part refusé"
assert_contains "needs --part system or --part data" "${OUTPUT}" "le message nomme les deux arbres"

# --- 9. --in-place : le fichier revient à son chemin d'origine -----------
rm -f -- "${HOME_SRC}/alice/notes.txt"
assert_missing "${HOME_SRC}/alice/notes.txt" "fichier retiré de la source"
run_capture bsng restore --snapshot "${id_d}" --part data --only alice/notes.txt --in-place
assert_eq "0" "${RC}" "restauration en place : ${OUTPUT}"
assert_eq "notes" "$(cat "${HOME_SRC}/alice/notes.txt")" "le fichier est revenu à sa place"

ok "un fichier ou un dossier se restaure depuis les deux arbres"
