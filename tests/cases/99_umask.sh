#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 99 — le dépôt naît fermé, quel que soit l'umask ambiant.
#
# `UMASK` était une clé de configuration, donc une promesse (« backups may contain
# secrets »). Mesuré avant retrait, avec un masque permissif : 49 chemins suivaient
# la valeur — les fichiers de `meta/` (crontabs, environnements de shell, listes de
# paquets, `root-files.list`), `logs/changes.txt.gz`, `logs/exclusions.txt`, le
# verrou, les racines `snapshots/{system,data}` et l'archive — et aucune gate ne le
# signalait. Le masque est maintenant un invariant posé par `ctx_load` : ce cas
# l'éprouve depuis un environnement en 0000, le pire cas, et vérifie qu'une
# configuration d'avant 2.1.2 qui porte encore la ligne est lue, ignorée, et le dit.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# L'umask ambiant est hérité par le processus lancé : un run de minuteur part du
# 0022 de systemd, un shell permissif peut être à 0000. 0000 ne pardonne rien —
# aucun droit n'est retiré par accident, donc aucun mode mesuré ne peut être
# attribué au hasard.
umask 0000
assert_eq "0000" "$(umask)" "le cas tourne bien sous un masque permissif"

run_capture bsng --quiet backup
assert_eq "0" "${RC}" "backup complet : ${OUTPUT}"
id_d=$(latest_id data)
id_s=$(latest_id system)

# 1. Les racines d'arbre et les fichiers de métadonnées : ce que le masque
#    gouvernait, et ce qu'un secret peut traverser (crontab, env de shell,
#    liste de paquets).
assert_eq "700" "$(stat -c %a "${DATASNAPS}")" "racine de l'arbre data"
assert_eq "700" "$(stat -c %a "${SYSSNAPS}")" "racine de l'arbre system"
assert_eq "700" "$(stat -c %a "${DATASNAPS}/${id_d}/meta")" "dossier meta du snapshot data"
assert_eq "600" "$(stat -c %a "${DATASNAPS}/${id_d}/meta/summary.env")" "summary.env"
assert_eq "600" "$(stat -c %a "${SYSSNAPS}/${id_s}/meta/root-files.list")" "root-files.list"
assert_eq "700" "$(stat -c %a "${SYSSNAPS}/${id_s}/meta/shell")" "inventaire des environnements"
assert_eq "600" "$(stat -c %a "${DATASNAPS}/${id_d}/logs/exclusions.txt")" "exclusions.txt"
assert_eq "600" "$(stat -c %a "${DATASNAPS}/${id_d}/logs/changes.txt.gz")" "changes.txt.gz"
# Ceux-là ne suivaient déjà pas le masque (mode explicite) : le cas les fige au
# passage, pour qu'un futur « simplifier les modes » ne les ouvre pas.
assert_eq "600" "$(stat -c %a "${DATASNAPS}/${id_d}/manifest.env")" "manifest.env figé à 600"
assert_eq "700" "$(stat -c %a "${DATASNAPS}/${id_d}")" "dossier du snapshot figé à 700"

# 2. L'archive : un tar de tout le système en 644 sur un disque, c'est le cas
#    qui rendait la clé utile — et celui qui la rend dangereuse si elle baisse.
mkdir -p -- "${TS}/out"
run_capture bsng --quiet archive --snapshot "${id_s}" --part system --output "${TS}/out"
assert_eq "0" "${RC}" "archive du système : ${OUTPUT}"
shopt -s nullglob
archives=("${TS}/out"/*.tar.zst)
shopt -u nullglob
assert_eq "1" "${#archives[@]}" "une archive produite"
assert_eq "600" "$(stat -c %a "${archives[0]}")" "archive non chiffrée en 600"
assert_eq "600" "$(stat -c %a "${archives[0]}.sha256")" "empreinte en 600"

# 3. Une configuration d'avant 2.1.2 porte encore UMASK="0022". Elle doit être
#    LUE (un minuteur qui meurt sur sa configuration ne sauvegarde plus), la
#    valeur ignorée, et l'avertissement dit une fois ce qui la remplace. Le
#    message ne sort PAS sous --quiet, comme tout avertissement : c'est
#    'config check' (ou doctor) qui le montre, et le run minuté, lui, continue.
printf 'UMASK="0022"\n' >>"${CONF}"
run_capture bsng config check
assert_eq "0" "${RC}" "un fichier qui porte encore UMASK n'est pas refusé : ${OUTPUT}"
assert_contains "deprecated key ignored: UMASK" "${OUTPUT}" "la clé retirée est signalée"
assert_contains "umask 0077" "${OUTPUT}" "le message dit ce qui la remplace"
run_capture bsng --quiet backup
assert_eq "0" "${RC}" "un run minuté passe malgré la ligne retirée : ${OUTPUT}"
id_d2=$(latest_id data)
assert_eq "700" "$(stat -c %a "${DATASNAPS}/${id_d2}/meta")" "la valeur permissive n'a rien ouvert"

# 4. La configuration ne propose plus la clé, et elle n'existe plus pour ceux
#    qui la cherchent : le gabarit livré ne la porte pas, et 'config get' la
#    refuse en la nommant « unknown ».
if grep -q '^UMASK=' "${BSNG_ROOT}/share/templates/backupsystemNG.conf"; then
	fail "le gabarit livré propose encore UMASK : la clé n'est plus un réglage"
fi
run_capture bsng config get UMASK
assert_contains "unknown key" "${OUTPUT}" "config get UMASK est refusé"

# 5. Le contenu d'un snapshot porte le mode de sa source — c'est ce qu'une
#    restauration doit rendre : un `/` restauré en 2700 au lieu de 555 ne serait
#    pas utilisable. Et avec LOG_GROUP, les journaux s'ouvrent au groupe pendant
#    que les deux meta/ se ferment pareil (700, root:root) : le groupe ne doit
#    pas même LISTER crontabs, environnements de shell et listes de paquets.
conf_put LOG_GROUP "$(id -gn)"
run_capture bsng --quiet backup
assert_eq "0" "${RC}" "backup avec LOG_GROUP : ${OUTPUT}"
id_d3=$(latest_id data)
id_s3=$(latest_id system)
assert_eq "$(stat -c %a "${ROOT_SRC}")" "$(stat -c %a "${SYSSNAPS}/${id_s3}/system")" \
	"la racine du contenu system garde le mode de la source"
assert_eq "$(stat -c %a "${HOME_SRC}")" "$(stat -c %a "${DATASNAPS}/${id_d3}/data")" \
	"la racine du contenu data garde le mode de la source"
assert_eq "2750" "$(stat -c %a "${SYSSNAPS}/${id_s3}")" "le dossier du snapshot est partagé"
assert_eq "2750" "$(stat -c %a "${SYSSNAPS}/${id_s3}/logs")" "les journaux sont partagés"
assert_eq "700" "$(stat -c %a "${SYSSNAPS}/${id_s3}/meta")" "meta system fermé au groupe"
assert_eq "700" "$(stat -c %a "${DATASNAPS}/${id_d3}/meta")" "meta data fermé comme celui de system"
# `chmod 700` ne retire pas le setgid d'un dossier (mesuré : il ressortait en
# 2700 sous un parent setgid, et continuait d'étiqueter ce qu'on y créait) :
# c'est chmod_exact qui garantit le 700 nu.
meta_mode=$(stat -c %a "${DATASNAPS}/${id_d3}/meta")
if [[ ${meta_mode} == 2700 || ${meta_mode} == 2750 ]]; then
	fail "meta data garde le setgid : ${meta_mode}"
fi
conf_put LOG_GROUP ""

ok "le dépôt naît fermé, et une ancienne ligne UMASK est ignorée en le disant"
