#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 107 — `delete backups --older-than AGE`.
#
# L'âge se lit dans l'identifiant du snapshot (heure locale du run, décalage
# compris), pas dans la date des fichiers : un dépôt copié garde ses
# identifiants, et la date des fichiers, elle, ne dit plus rien.
#
# Ce que ce cas verrouille :
#   - l'âge s'écrit 3d, 12h, 4w (un nombre seul vaut des jours) ;
#   - --older-than et une référence (ou --snapshot) s'excluent ;
#   - --older-than seul ne vaut que pour 'delete backups' ;
#   - la barrière est le mot du dépôt comme pour « all » : --yes ne la franchit
#     pas, donc un run non interactif REFUSE (code 9) au lieu de tout prendre ;
#   - un arbre n'est jamais vidé par un âge : c'est le rôle de « all ».

run_capture bsng backup
assert_eq "0" "${RC}" "backup initial : ${OUTPUT}"
recent_sys=$(latest_id system)
recent_data=$(latest_id data)

repo_name=${REPO##*/}

# Deux snapshots datés de 2020, dans les deux arbres : l'identifiant fait foi,
# donc la copie d'un snapshot réel suffit à fabriquer un « vieux ».
old_id="2020-01-01T03-00-00+0000"
cp -a -- "${SYSSNAPS}/${recent_sys}" "${SYSSNAPS}/${old_id}"
cp -a -- "${DATASNAPS}/${recent_data}" "${DATASNAPS}/${old_id}"

# --- l'âge illisible est une erreur d'usage -------------------------------
run_capture bsng delete backups --older-than 3x
assert_eq "2" "${RC}" "âge illisible => usage : ${OUTPUT}"
assert_contains "expected 3d, 12h or 4w" "${OUTPUT}" "le refus dit le format attendu"

# --- les exclusions mutuelles --------------------------------------------
run_capture bsng delete backups --older-than 3d --snapshot "${recent_sys}"
assert_eq "2" "${RC}" "--older-than + --snapshot : ${OUTPUT}"
run_capture bsng delete backups "${recent_sys}" --older-than 3d
assert_eq "2" "${RC}" "référence positionnelle + --older-than : ${OUTPUT}"
run_capture bsng delete logs --older-than 3d
assert_eq "2" "${RC}" "cible autre que backups : ${OUTPUT}"
assert_contains "only applies to 'delete backups'" "${OUTPUT}" "la cible fautive est nommée"

# --- un arbre n'est jamais vidé ------------------------------------------
# 0h ne laisse rien : tous les snapshots sont plus vieux que l'instant présent.
run_capture bsng delete backups --older-than 0h --yes
assert_eq "4" "${RC}" "un âge qui emporterait tout un arbre => préflight : ${OUTPUT}"
assert_contains "refusing to empty" "${OUTPUT}" "le refus dit ce qu'il refuse"
assert_is_dir "${SYSSNAPS}/${recent_sys}" "rien n'a été supprimé"

# --- non interactif : la barrière refuse, --yes n'y change rien ----------
run_capture bsng delete backups --older-than 400d --yes
assert_eq "9" "${RC}" "sans terminal, la barrière annule : ${OUTPUT}"
assert_is_dir "${SYSSNAPS}/${old_id}" "le vieux snapshot est toujours là"

# --- dry-run : il faut le mot du dépôt, et rien ne part -------------------
# Deux réponses, comme « delete backups all » : la confirmation qui montre la
# liste (par défaut NON), puis le mot du dépôt que --yes ne remplace pas.
run_tty_capture "$(printf 'yes\n%s' "${repo_name}")" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups --older-than 400d --dry-run
assert_eq "0" "${RC}" "dry-run avec le mot du dépôt : ${OUTPUT}"
assert_contains "2020-01-01T03-00-00+0000" "${OUTPUT}" "le dry-run nomme ce qu'il emporterait"
assert_is_dir "${SYSSNAPS}/${old_id}" "dry-run : rien n'a été supprimé"
assert_is_dir "${DATASNAPS}/${old_id}" "dry-run : rien n'a été supprimé (data)"

# --- la vraie suppression -------------------------------------------------
run_tty_capture "${repo_name}" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups --older-than 400d --yes
assert_eq "0" "${RC}" "suppression réelle : ${OUTPUT}"
assert_missing "${SYSSNAPS}/${old_id}"
assert_missing "${DATASNAPS}/${old_id}"
assert_is_dir "${SYSSNAPS}/${recent_sys}" "le snapshot récent reste"
assert_is_dir "${DATASNAPS}/${recent_data}" "le snapshot récent reste (data)"

# --- plus rien à supprimer n'est pas une erreur ---------------------------
run_tty_capture "${repo_name}" "${BSNG_BIN}" --no-color --config "${CONF}" delete backups --older-than 400d --yes
assert_eq "0" "${RC}" "deuxième passe : ${OUTPUT}"
assert_contains "no snapshot older than" "${OUTPUT}" "l'absence de candidat est dite"

ok "delete backups --older-than : âge lu dans l'identifiant, barrière tenue, arbre jamais vidé"
