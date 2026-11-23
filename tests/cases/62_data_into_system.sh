#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : les données dans un système restauré.
#
# C'est l'usage réel d'une restauration en deux temps : on restaure le système
# (--part system), on le vérifie, puis on repose les données. Poser les arbres
# À PLAT dans la cible donnerait un système où /home/user1 n'existe pas : une
# restauration qui a l'air complète et ne l'est pas. Sur une cible qui porte déjà
# un système, « --to » doit donc rendre aux données leur chemin absolu — et le
# dire.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
# Le bac à sable sauvegarde un faux home dans un répertoire temporaire : dans une
# image restaurée, ce chemin ne veut rien dire. On déclare la racine LOGIQUE, que
# le snapshot enregistre — exactement comme la racine système factice.
export BSNG_DATA_ROOT_AS="/home"

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde des deux familles"
id=$(latest_id system)

# --- système puis données, dans la même cible -----------------------------
racine="${TS}/systeme"
run_capture bsng restore --snapshot "${id}" --part system --to "${racine}" --mkdir
assert_eq "0" "${RC}" "restauration du système"
assert_exists "${racine}/etc/motd" "le système est en place"

run_capture bsng restore --snapshot "${id}" --part data --to "${racine}"
assert_eq "0" "${RC}" "restauration des données dans la racine restaurée"
# alice est le compte du bac à sable ; son arbre doit retrouver /home devant lui.
assert_exists "${racine}/home/alice/notes.txt" "les données reprennent leur chemin absolu"
# ... et le run le dit : la disposition n'est pas silencieuse. Le journal porte
# les lignes du run sans le repli de colonnes de la console.
restore_log=$(find "${DEST}/.backupsystem/logs" -maxdepth 1 -name 'restore-*.log' \
	-printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-) || restore_log=""
[[ -n ${restore_log} ]] || fail "journal de restauration absent du dépôt"
assert_contains "data laid under ${racine}/home" "$(cat -- "${restore_log}")" "la disposition est annoncée"

# --- une cible qui NE porte PAS de système : --to reste littéral -----------
# Sans système dedans, « --to » veut dire « pose-le ici » : c'est la seule
# lecture qui ne surprend personne, et elle n'est pas silencieuse.
plat="${TS}/plat"
mkdir -p -- "${plat}"
run_capture bsng restore --snapshot "${id}" --part data --to "${plat}"
assert_eq "0" "${RC}" "restauration dans une cible sans système"
assert_exists "${plat}/alice/notes.txt" "cible ordinaire : l'arbre est posé à plat"

# --- une seule entrée à la fois quand --to est donné ----------------------
mkdir -p -- "${HOME_SRC}/bob/Documents"
printf 'x\n' >"${HOME_SRC}/bob/Documents/b.txt"
run_capture bsng config set DATA_PATHS "alice bob"
run_capture bsng backup --only data
id2=$(latest_id data)
mkdir -p -- "${TS}/deux"
run_capture bsng restore --snapshot "${id2}" --part data --to "${TS}/deux"
assert_eq "2" "${RC}" "deux entrées dans un même --to : refus d'usage"

printf 'données dans un système : ok\n'
