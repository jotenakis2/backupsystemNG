#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# `config edit` sur une machine qui n'a jamais été initialisée ouvrait un tampon
# VIDE : `make install` ne dépose rien dans /etc, c'est `init` qui écrit la
# configuration, et un premier utilisateur ne trouvait donc rien à régler. Le
# message de fin de `make install` renvoie maintenant vers `config edit` : il
# doit partir du gabarit livré, et ne jamais toucher un fichier existant.
sandbox_init

neuf=${TS}/cfg-vierge
run_capture env EDITOR=/bin/true "${BSNG_BIN}" --no-color --config-dir "${neuf}" config edit
assert_eq "0" "${RC}" "config edit réussit sans configuration"
assert_exists "${neuf}/backupsystemNG.conf" "le fichier de configuration est créé"
assert_contains "created" "${OUTPUT}" "la création est annoncée"

# Le fichier créé est le gabarit livré, aux modes de `init` : 750 pour le
# répertoire, 600 pour un fichier qui nomme un hôte, un utilisateur, un courriel.
cmp -s "${BSNG_ROOT}/share/templates/backupsystemNG.conf" "${neuf}/backupsystemNG.conf"
assert_eq "0" "$?" "le contenu est celui du gabarit"
assert_eq "750" "$(stat -c '%a' "${neuf}")" "répertoire en 750"
assert_eq "600" "$(stat -c '%a' "${neuf}/backupsystemNG.conf")" "configuration en 600"

# Deuxième passage : la configuration de l'opérateur survit intacte.
printf 'HOST_LABEL="modifie"\n' >"${neuf}/backupsystemNG.conf"
run_capture env EDITOR=/bin/true "${BSNG_BIN}" --no-color --config-dir "${neuf}" config edit
assert_eq "0" "${RC}" "config edit réussit sur une configuration existante"
assert_eq 'HOST_LABEL="modifie"' "$(cat "${neuf}/backupsystemNG.conf")" \
	"un fichier existant n'est pas remplacé"
if grep -q created <<<"${OUTPUT}"; then
	fail "un fichier existant ne doit pas être annoncé comme créé"
fi

# Le refus quand le gabarit manque (code 3, « template not found ») n'est pas
# jouable ici : le binaire cherche aussi dans /usr/local/share et /usr/share, et
# une machine qui a déjà installé l'outil les trouve. La branche reste une garde
# lisible dans lib/cmd_config.sh, pas un tampon vide ouvert en silence.

# $EDITOR peut porter des ARGUMENTS : Omarchy livre « omarchy-launch-editor
# --inline ». La valeur entière était testée comme un nom de commande, d'où
# « editor not found: omarchy-launch-editor --inline » alors que l'éditeur était
# installé. Le programme est le premier mot, le reste lui appartient.
cat >"${TS}/faux-editeur" <<'FAKE'
#!/bin/sh
# trace chaque argument reçu, un par ligne
for a in "$@"; do printf 'ARG:%s\n' "$a" >>"${EDITOR_LOG}"; done
FAKE
chmod +x -- "${TS}/faux-editeur"
log=${TS}/editeur.log
run_capture env EDITOR="${TS}/faux-editeur --inline" EDITOR_LOG="${log}" \
	"${BSNG_BIN}" --no-color --config-dir "${neuf}" config edit
assert_eq "0" "${RC}" "un éditeur accompagné d'un argument est exécuté"
assert_eq "ARG:--inline" "$(sed -n 1p "${log}" 2>/dev/null)" \
	"l'argument donné dans EDITOR est transmis"
assert_eq "ARG:${neuf}/backupsystemNG.conf" "$(sed -n 2p "${log}" 2>/dev/null)" \
	"le fichier reste le dernier argument"

# Absent, l'éditeur se nomme par sa commande : citer « pas-de-cet-editeur
# --inline » entiers désignait un binaire qui n'existe pas plus que l'autre.
run_capture env EDITOR="pas-de-cet-editeur --inline" \
	"${BSNG_BIN}" --no-color --config-dir "${neuf}" config edit
assert_eq "3" "${RC}" "un éditeur absent est un refus"
assert_contains "editor not found: pas-de-cet-editeur" "${OUTPUT}" \
	"le nom de la commande absente est cité, sans ses arguments"

