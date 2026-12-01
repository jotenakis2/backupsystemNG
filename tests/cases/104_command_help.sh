#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 104 — `backupsystem <commande> help`.
#
# L'aide générale est longue : la lire pour retrouver `--layout` ou `--health`
# oblige à défiler. Chaque commande a maintenant la sienne, et trois écritures
# doivent dire la même chose : `<commande> help`, `help <commande>`, et
# `<commande> --help`.
#
# Ce que ce cas protège vraiment :
#   - `backup help` n'écrit RIEN (l'aide était aiguillée après le dispatch : elle
#     aurait lancé une sauvegarde) ;
#   - une aide de commande ne montre pas les options des autres ;
#   - `--help` seul rend toujours la page complète.

# `run_capture` préfixe sa sortie de la ligne de commande (« ++ bsng … ») : deux
# invocations différentes ne seraient donc jamais égales. On la retire ici, une
# fois, pour que les comparaisons portent sur l'aide elle-même.
run_help() {
	run_capture bsng --no-color "$@"
	OUTPUT=$(printf '%s\n' "${OUTPUT}" | tail -n +2)
}

# --- 1. la commande nommée montre SA section -------------------------------
run_help backup help
assert_eq "0" "${RC}" "backup help : ${OUTPUT}"
assert_contains "BACKUP" "${OUTPUT}" "backup : sa section"
assert_contains "--only FAMILY" "${OUTPUT}" "backup : ses options"
assert_contains "DATA FAMILY" "${OUTPUT}" "backup : la famille de données, qu'il écrit"
assert_contains "LOCK" "${OUTPUT}" "backup : le verrou, qui le concerne"
if [[ ${OUTPUT} == *"RESTORE"* || ${OUTPUT} == *"SCHEDULING"* ]]; then
	fail "backup help ne doit pas afficher les sections des autres commandes"
fi

run_help restore help
assert_eq "0" "${RC}" "restore help : ${OUTPUT}"
assert_contains "RESTORE" "${OUTPUT}" "restore : sa section"
assert_contains "--layout" "${OUTPUT}" "restore : ses options"
if [[ ${OUTPUT} == *"BACKUP"* ]]; then
	fail "restore help ne doit pas afficher la section BACKUP"
fi

run_help verify help
assert_contains "VERIFICATION" "${OUTPUT}" "verify : sa section"
assert_contains "--health" "${OUTPUT}" "verify : ses options"

run_help schedule help
assert_contains "SCHEDULING" "${OUTPUT}" "schedule : sa section"
assert_contains "--no-systemctl" "${OUTPUT}" "schedule : ses options"

run_help archive help
assert_contains "ARCHIVE" "${OUTPUT}" "archive : sa section"
assert_contains "--no-encrypt" "${OUTPUT}" "archive : ses options"
if [[ ${OUTPUT} == *"push only"* ]]; then
	fail "archive help ne doit plus porter les options de push"
fi
run_help push help
assert_contains "PUSH" "${OUTPUT}" "push : sa propre section"
assert_contains "--archive FILE" "${OUTPUT}" "push : sa façon de nommer le fichier"
# Les deux commandes se renvoient l'une à l'autre, et chacune refuse ce qui
# n'est pas à elle : le renvoi vaut mieux qu'une option ignorée en silence.
assert_contains "'archive help'" "${OUTPUT}" "push renvoie vers archive"
run_help archive help
assert_contains "'push help'" "${OUTPUT}" "archive renvoie vers push"

run_help prune help
assert_contains "RETENTION" "${OUTPUT}" "prune : sa section"

run_help chroot help
assert_contains "CHROOT" "${OUTPUT}" "chroot : sa section"

run_help init help
assert_contains "INITIALISATION" "${OUTPUT}" "init : sa section"
assert_contains "--reinit" "${OUTPUT}" "init : ses options"

# --- 2. `list` a SA section depuis qu'elle documente ses objets ------------
# Avant, `list` n'avait pas de section : sa page retombait sur son entrée de la
# liste des commandes (« list snapshots, parts or files ») — utile, mais muette
# sur les trois objets, sur --snapshot et sur --json. Le cas vérifiait donc
# l'absence de section ; il vérifie maintenant qu'elle est là et complète.
run_help list help
assert_eq "0" "${RC}" "list help : ${OUTPUT}"
assert_contains "LIST" "${OUTPUT}" "list : sa section"
assert_contains "parts-of" "${OUTPUT}" "list : ses objets, y compris l'ancien nom"
assert_contains "files [N]" "${OUTPUT}" "list : la limite de 'files'"
assert_contains "--snapshot REF" "${OUTPUT}" "list : ses options"
assert_contains "← latest" "${OUTPUT}" "list : le repère du dernier snapshot"
assert_contains "Exit codes" "${OUTPUT}" "list : les codes de sortie closent la page"
if printf '%s\n' "${OUTPUT}" | grep -q 'RETENTION'; then
	fail "list help ne doit pas porter la section d'une autre commande"
fi

# --- 2 bis. une commande sans section garde une page utile ------------------
run_help update help
assert_contains "check for a newer release" "${OUTPUT}" "update : ce qu'elle fait"
assert_contains "--check" "${OUTPUT}" "update : sa ligne de continuation"

# --- 3. les trois écritures disent la même chose ---------------------------
run_help backup help
a=${OUTPUT}
run_help help backup
assert_eq "${a}" "${OUTPUT}" "'help backup' = 'backup help'"
run_help backup --help
assert_eq "${a}" "${OUTPUT}" "'backup --help' = 'backup help'"

# --- 4. la page générale n'a pas bougé, et ne fuit pas ---------------------
run_help --help
assert_contains "GLOBAL OPTIONS" "${OUTPUT}" "--help : la page complète"
assert_contains "SCHEDULING" "${OUTPUT}" "--help : toutes les sections"
assert_contains "COMMANDS" "${OUTPUT}" "--help : la liste des commandes"

# une commande inconnue est une erreur d'usage, pas une page vide
run_help help nope
assert_eq "2" "${RC}" "commande inconnue : code d'usage attendu"

# --- 5. demander l'aide n'écrit rien ---------------------------------------
# Le dépôt est vide à ce stade (aucune sauvegarde n'a été lancée) : compter ses
# entrées de premier niveau prouve que `backup help` n'a rien créé.
before=$(find "${DEST}" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)
run_help backup help
assert_eq "${before}" "$(find "${DEST}" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)" \
	"backup help n'a rien créé dans le dépôt"

# --- 6. `config help` documente une CLÉ, pas la commande -------------------
# L'aide de BACKUP renvoie à `config help DATA_ROOT` : ce renvoi doit mener
# quelque part. Le dispatcher générique avalait l'action `help` de `config` et
# rendait la page des commandes à la place.
run_help config help DATA_ROOT
assert_eq "0" "${RC}" "config help DATA_ROOT : ${OUTPUT}"
assert_contains "DATA_ROOT" "${OUTPUT}" "la clé est nommée"
assert_contains "type" "${OUTPUT}" "son type est donné"
if [[ ${OUTPUT} == *"Exit codes"* ]]; then
	fail "config help DATA_ROOT ne doit pas être la page d'aide de la commande"
fi

run_help config help
assert_eq "0" "${RC}" "config help sans clé : ${OUTPUT}"
assert_contains "DESTINATION" "${OUTPUT}" "sans clé, la liste des clés connues"

# `config --help` reste bien l'aide DE LA COMMANDE
run_help config --help
assert_contains "show / check / change the configuration" "${OUTPUT}" \
	"config --help : l'aide de la commande"

ok "l'aide d'une commande existe, et ne lance pas la commande"
