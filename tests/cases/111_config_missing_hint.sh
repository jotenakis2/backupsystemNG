#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 111 — le conseil d'amorçage porte `sudo` quand il le faut.
#
# Sur une installation système, /etc/backupsystemNG appartient à root (750) :
# un simple utilisateur qui suit « run 'backupsystem init' » tombe sur un
# « permission denied », puis sur une seconde erreur qui ne dit rien de plus.
# Le message doit donc nommer la commande qu'il peut réellement taper.
#
# Le cas ne peut pas toucher /etc : il simule les deux situations avec
# --config-dir — un répertoire rendu non inscriptible (chmod 555, comme /etc
# pour un non-root) et un répertoire inscriptible (le cas --config-dir libre).

ro=$(mktemp -d "${TS}/lecture-seule.XXXXXX")
chmod 555 -- "${ro}"

run_capture "${BSNG_BIN}" --no-color --config-dir "${ro}" list
assert_eq "3" "${RC}" "fichier absent dans un répertoire root : code de configuration attendu — ${OUTPUT}"
assert_contains "sudo backupsystem init" "${OUTPUT}" \
	"répertoire non inscriptible : le conseil porte sudo"
if [[ ${OUTPUT} == *"run 'backupsystem init'"* ]]; then
	fail "répertoire non inscriptible : le conseil ne doit pas omettre sudo"
fi

rw=$(mktemp -d "${TS}/inscriptible.XXXXXX")
run_capture "${BSNG_BIN}" --no-color --config-dir "${rw}" list
assert_eq "3" "${RC}" "fichier absent dans un répertoire inscriptible : même code — ${OUTPUT}"
assert_contains "run 'backupsystem init'" "${OUTPUT}" \
	"répertoire inscriptible : le conseil reste sans sudo"
if [[ ${OUTPUT} == *"sudo"* ]]; then
	fail "répertoire inscriptible : sudo n'a rien à y faire"
fi

# `config set` sur un fichier absent donne le même conseil, pas un code nu.
run_capture "${BSNG_BIN}" --no-color --config-dir "${ro}" config set HOST_LABEL essai
assert_eq "3" "${RC}" "config set sans fichier : code de configuration attendu — ${OUTPUT}"
assert_contains "sudo backupsystem init" "${OUTPUT}" \
	"config set : le conseil porte sudo lui aussi"

chmod 755 -- "${ro}"

# Un répertoire qui existe mais n'est pas traversable — l'équivalent, vu d'un
# simple utilisateur, d'un /etc/backupsystemNG en 750 root. `-f` ne peut pas
# répondre : le fichier est pourtant là. Le message doit le dire, et surtout ne
# pas envoyer recréer une configuration qui existe déjà.
cache=$(mktemp -d "${TS}/non-traversable.XXXXXX")
printf 'HOST_LABEL=existant\n' >"${cache}/backupsystemNG.conf"
chmod 600 -- "${cache}"

run_capture "${BSNG_BIN}" --no-color --config-dir "${cache}" list
assert_eq "3" "${RC}" "répertoire non traversable : code de configuration attendu — ${OUTPUT}"
assert_contains "configuration directory unreadable" "${OUTPUT}" \
	"répertoire non traversable : le diagnostic porte sur le répertoire"
if [[ ${OUTPUT} == *"backupsystem init"* ]]; then
	fail "répertoire non traversable : init n'a rien à y faire, le fichier existe"
fi

run_capture "${BSNG_BIN}" --no-color --config-dir "${cache}" config set HOST_LABEL autre
assert_eq "3" "${RC}" "config set dans un répertoire non traversable : même diagnostic — ${OUTPUT}"
assert_contains "configuration directory unreadable" "${OUTPUT}" \
	"config set : le répertoire est nommé, pas le fichier"

chmod 700 -- "${cache}"

# --- en --user, ni sudo ni option oubliée ---------------------------------
# Le centre appartient au compte : `sudo backupsystem init` y serait refusé par
# le mode lui-même. Ce message est la première chose que lit un lanceur de
# bureau ouvert sur un compte qui n'a pas encore initialisé son dépôt.
userhome=$(mktemp -d "${TS}/home-user.XXXXXX")
run_capture env HOME="${userhome}" XDG_CONFIG_HOME="${userhome}/.config" \
	BSNG_TEST_HOME="${userhome}" "${BSNG_BIN}" --no-color --user list
assert_eq "3" "${RC}" "en --user, fichier absent : code de configuration — ${OUTPUT}"
assert_contains "backupsystem --user init" "${OUTPUT}" \
	"en --user, le conseil nomme l'option"
if [[ ${OUTPUT} == *sudo* ]]; then
	fail "en --user, le conseil ne doit pas porter sudo : ${OUTPUT}"
fi

# Le répertoire du centre illisible : « run with sudo » n'y changerait rien.
mkdir -p "${userhome}/.config/backupsystemNG"
printf 'HOST_LABEL=existant\n' >"${userhome}/.config/backupsystemNG/backupsystemNG.conf"
chmod 600 -- "${userhome}/.config/backupsystemNG"
run_capture env HOME="${userhome}" XDG_CONFIG_HOME="${userhome}/.config" \
	BSNG_TEST_HOME="${userhome}" "${BSNG_BIN}" --no-color --user list
assert_eq "3" "${RC}" "en --user, répertoire non traversable : même code — ${OUTPUT}"
assert_contains "configuration directory unreadable" "${OUTPUT}" \
	"en --user, le répertoire est nommé"
if [[ ${OUTPUT} == *sudo* ]]; then
	fail "en --user, un répertoire illisible ne se répare pas avec sudo : ${OUTPUT}"
fi
chmod 700 -- "${userhome}/.config/backupsystemNG"
