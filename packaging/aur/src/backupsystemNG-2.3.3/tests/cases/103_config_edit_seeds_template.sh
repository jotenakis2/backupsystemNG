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
