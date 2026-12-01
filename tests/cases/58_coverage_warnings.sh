#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : exclusion de /home et avertissements de couverture.
#
# L'arbre système exclut /home EN ENTIER (et chaque entrée de DATA_PATHS). Ce
# qui reste sous /home et qu'aucune entrée ne couvre n'est donc sauvegardé par
# personne : c'est dit, une ligne par compte, jamais fatal. Un compte
# entièrement couvert ne dit rien, un compte partiellement couvert nomme ce qui
# l'est.
#
# L'exclusion se vérifie par le CONTENU : un fichier de /home ne doit pas
# apparaître dans l'arbre système — pas parce qu'un message l'annonce.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Le /home du système sauvegardé, sous la racine factice du harnais.
SYS_HOME="${ROOT_SRC}/home"
mkdir -p -- "${SYS_HOME}/user1/Documents" "${SYS_HOME}/user2/Documents" "${SYS_HOME}/user3"
printf 'secret-user1\n' >"${SYS_HOME}/user1/notes.txt"
printf 'secret-user1-doc\n' >"${SYS_HOME}/user1/Documents/d.txt"
printf 'secret-user2\n' >"${SYS_HOME}/user2/notes.txt"
printf 'secret-user2-doc\n' >"${SYS_HOME}/user2/Documents/d.txt"
printf 'secret-user3\n' >"${SYS_HOME}/user3/notes.txt"

# user1 entièrement couvert, user2 partiellement, user3 pas du tout.
# Les deux clés changent ensemble : une entrée relative est validée CONTRE sa
# racine, donc `config set` ne peut pas les déplacer l'une après l'autre.
conf_put DATA_ROOT "${SYS_HOME}"
conf_put DATA_PATHS "user1 user2/Documents"

# --- 1. couverture : silence, partiel, rien ---------------------------------
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup des deux familles : ${OUTPUT}"
id=$(latest_id data)

assert_contains "account user2" "${OUTPUT}" "un compte partiellement couvert est nommé"
assert_contains "only ${SYS_HOME}/user2/Documents is covered" "${OUTPUT}" \
	"un compte partiellement couvert nomme ce qui est couvert"
assert_contains "account user3" "${OUTPUT}" "un compte non couvert est nommé"
assert_contains "${SYS_HOME}/user3 is in no backup" "${OUTPUT}" "le compte non couvert dit ce qui manque"
case ${OUTPUT} in
*"account user1"*) fail "un compte entièrement couvert doit rester silencieux : ${OUTPUT}" ;;
*) ;;
esac
# une ligne par compte, pas une par fichier ni une par arbre
n_acct=$(printf '%s\n' "${OUTPUT}" | grep -c 'account user[0-9]')
assert_eq "2" "${n_acct}" "deux lignes de compte (user2 partiel, user3 absent)"

# --- 2. l'exclusion est RÉELLE : par le contenu, pas par le message --------
# /home lui-même est CAPTURÉ, vide : un système restauré sans /home n'est pas
# conforme au FHS. Ce sont ses contenus qui appartiennent à la famille data —
# l'assertion suivante le prouve par le contenu, pas par le message.
assert_exists "${SYSSNAPS}/${id}/system/home"
assert_eq "0" "$(find "${SYSSNAPS}/${id}/system/home" -mindepth 1 2>/dev/null | wc -l)" \
	"/home présent mais vide dans l'arbre système"
assert_eq "0" "$(grep -rl -- 'secret-user' "${SYSSNAPS}/${id}/system" 2>/dev/null | wc -l)" \
	"aucun fichier de /home dans l'arbre système (recherche par contenu)"
# et la famille data, elle, les porte
assert_exists "${DATASNAPS}/${id}/data/user1/notes.txt"
assert_eq "secret-user1" "$(cat -- "${DATASNAPS}/${id}/data/user1/notes.txt")" "user1 sauvegardé par la famille data"
assert_exists "${DATASNAPS}/${id}/data/user2/Documents/d.txt"
assert_missing "${DATASNAPS}/${id}/data/user2/notes.txt"

# --- 3. --only system : l'avertissement nomme /home ET les entrées ---------
run_capture bsng backup --only system
assert_eq "0" "${RC}" "--only system : ${OUTPUT}"
assert_contains "will not be backed up at all" "${OUTPUT}" "l'avertissement dit que rien n'est sauvé"
assert_contains "${SYS_HOME}" "${OUTPUT}" "l'avertissement nomme /home du système"
assert_contains "${SYS_HOME}/user1" "${OUTPUT}" "l'avertissement nomme la première entrée"
assert_contains "${SYS_HOME}/user2/Documents" "${OUTPUT}" "l'avertissement nomme la seconde entrée"
assert_contains "--only system" "${OUTPUT}" "l'avertissement dit d'où vient la restriction"

# --- 4. WARN_UNCOVERED_HOME=false tait tout --------------------------------
bsng config set WARN_UNCOVERED_HOME false >/dev/null
run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "backup avec avertissements coupés : ${OUTPUT}"
case ${OUTPUT} in
*"account user"* | *"will not be backed up at all"*)
	fail "WARN_UNCOVERED_HOME=false doit taire les avertissements de couverture : ${OUTPUT}"
	;;
*) ;;
esac
bsng config set WARN_UNCOVERED_HOME true >/dev/null

# --- 5. les motifs sont ANCRÉS : un homonyme plus loin n'est pas écarté ----
# DATA_ROOT=/srv, DATA_PATHS=data : « /srv/data » sort du système, mais
# /opt/srv/data — même suffixe, autre chemin — doit rester, et le reste de
# /srv aussi (seule l'entrée est exclue, pas son parent).
mkdir -p -- "${ROOT_SRC}/srv/data" "${ROOT_SRC}/srv/autre" "${ROOT_SRC}/opt/srv/data"
printf 'vraies-donnees\n' >"${ROOT_SRC}/srv/data/garde.txt"
printf 'hors-entree\n' >"${ROOT_SRC}/srv/autre/garde.txt"
printf 'homonyme\n' >"${ROOT_SRC}/opt/srv/data/garde.txt"
bsng config set WARN_UNCOVERED_HOME false >/dev/null
conf_put DATA_ROOT "${ROOT_SRC}/srv"
conf_put DATA_PATHS "data"
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup système avec DATA_ROOT=/srv : ${OUTPUT}"
id=$(latest_id system)
assert_missing "${SYSSNAPS}/${id}/system/srv/data"
assert_eq "0" "$(grep -rl -- 'vraies-donnees' "${SYSSNAPS}/${id}/system" 2>/dev/null | wc -l)" \
	"/srv/data exclu du système (par le contenu)"
assert_exists "${SYSSNAPS}/${id}/system/srv/autre/garde.txt"
assert_exists "${SYSSNAPS}/${id}/system/opt/srv/data/garde.txt"
assert_eq "homonyme" "$(cat -- "${SYSSNAPS}/${id}/system/opt/srv/data/garde.txt")" \
	"le motif ancré n'écarte pas /opt/srv/data"

# --- 5. la racine système « / » ne produit pas « //home » --------------------
# Défaut constaté en conditions réelles : avec la source « / », le chemin du
# /home devenait « //home » ; la comparaison avec les entrées normalisées ne
# correspondait plus, et un compte couvert par DATA_PATHS="." était annoncé
# « in no backup ». Le harnais ne peut pas sauvegarder « / » : on éprouve donc
# la fonction seule, avec une source imposée. Pas d'assertion sur la sortie d'un
# run — elle serait vraie pour d'autres raisons, donc sans valeur.
cat >"${TS}/home_dir.sh" <<'EOS'
source "${BSNG_ROOT}/lib/cmd_backup.sh"
system_source() { printf '%s\n' "${SRC_OVERRIDE:-/}"; }
_system_home_dir
EOS
out=$(BSNG_ROOT="${BSNG_ROOT}" SRC_OVERRIDE=/ bash "${TS}/home_dir.sh" 2>/dev/null)
assert_eq "/home" "${out}" "source « / » : le /home du système reste /home"
out=$(BSNG_ROOT="${BSNG_ROOT}" SRC_OVERRIDE=/srv/ bash "${TS}/home_dir.sh" 2>/dev/null)
assert_eq "/srv/home" "${out}" "source « /srv/ » : un seul slash"

printf 'avertissements de couverture : ok\n'
