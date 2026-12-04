#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 133 — la table de `--changed` couvre tous les fichiers du produit.
#
# `--changed` choisit les cas d'après les fichiers modifiés. Un fichier qui
# n'apparaît nulle part dans cette table fait tomber la gate sur la suite
# complète — c'est la règle de sûreté, mais elle ne sert QUE si les fichiers
# nouveaux sont ajoutés à la table. Sans ce cas, un `lib/cmd_xxx.sh` ajouté
# passerait silencieusement par le repli complet… ou pire, par un choix vide si
# quelqu'un l'ajoutait à la liste des fichiers ignorés.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

check="${BSNG_ROOT}/check.sh"
assert_exists "${check}"

manquants=""
for f in "${BSNG_ROOT}"/lib/*.sh; do
	rel="lib/${f##*/}"
	# soit une entrée de la table, soit la liste des fichiers centraux
	if grep -qF -- "[${rel}]=" "${check}"; then
		continue
	fi
	if grep -qF -- "${rel}" "${check}"; then
		continue
	fi
	manquants+=" ${rel}"
done
if [[ -n ${manquants} ]]; then
	fail "fichiers absents de la table de --changed :${manquants}"
fi
ok "chaque lib/*.sh est couvert par --changed"

# Les cas de test se jouent eux-mêmes : la règle est dans changed_selection,
# on vérifie qu'elle est toujours écrite.
if ! grep -qF -- "tests/cases/*.sh)" "${check}"; then
	fail "changed_selection ne traite plus un cas de test modifié"
fi
ok "un cas de test modifié se joue lui-même"

exit 0
