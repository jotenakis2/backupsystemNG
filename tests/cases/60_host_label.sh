#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
#
# Cas : étiquette d'hôte (HOST_LABEL).
#
# Elle ne nomme QUE le répertoire du dépôt. Son défaut est le nom court de la
# machine, et elle n'existe que pour une raison : une même machine peut avoir
# deux configurations — deux racines de données — et sans étiquette distincte
# les deux écriraient dans le même dépôt. Le verrou, lui, continue de raisonner
# sur le nom RÉEL : une étiquette modifiable ne doit pas pouvoir faire passer un
# verrou vivant d'une autre machine pour un verrou mort.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

host=$(uname -n)
host=${host//[^A-Za-z0-9._-]/_}
assert_exists "${DEST}/${host}" "défaut : le dépôt porte le nom court de la machine"

run_capture bsng backup --only data
assert_eq "0" "${RC}" "sauvegarde sous l'étiquette par défaut"

# --- une seconde étiquette, c'est un second dépôt -------------------------
run_capture bsng config set HOST_LABEL "second-depot"
assert_eq "0" "${RC}" "l'étiquette se règle"
run_capture bsng init --config-dir "${CFG_DIR}" --destination "${DEST}" --transport local
assert_eq "0" "${RC}" "init sous une seconde étiquette"
run_capture bsng backup --only data
assert_eq "0" "${RC}" "sauvegarde sous la seconde étiquette"
assert_exists "${DEST}/second-depot/snapshots/data" "le second dépôt existe"
assert_exists "${DEST}/${host}/snapshots/data" "le premier dépôt est intact"
assert_contains "initialized under the label" "$(bsng list snapshots 2>&1)" \
	"l'écart d'étiquette est nommé"

# --- une étiquette n'est pas un chemin ------------------------------------
refuse() {
	local value=$1 label=$2
	run_capture bsng config set HOST_LABEL "${value}"
	# « config set » refuse une valeur invalide en usage (2) : c'est le contrat de
	# la commande, la validation du fichier (3) vient par un autre chemin.
	[[ ${RC} == 2 ]] || fail "étiquette ${label} : code 2 attendu, obtenu ${RC}"
	assert_contains "HOST_LABEL must be a single path component" "${OUTPUT}" \
		"le refus nomme la règle (${label})"
}
refuse "avec/espace" "avec une barre"
refuse "avec espace" "avec une espace"
refuse "." "point"
refuse ".." "double point"
refuse "$(printf 'a%.0s' {1..65})" "trop long"

# --- le dépôt rangé par étiquette se retrouve par l'étiquette -------------
run_capture bsng config set HOST_LABEL "second-depot"
run_capture bsng list snapshots
assert_eq "0" "${RC}" "list retrouve le second dépôt"
# L'identité appartient à la DESTINATION et n'est pas réécrite par un second
# init : elle garde donc l'étiquette du premier, et c'est ce qui permet de
# nommer l'écart plutôt que de laisser croire à un dépôt vide.
assert_contains '"host_label"' "$(cat "${DEST}/.backupsystem/identity.json")" \
	"l'identité enregistre une étiquette"
assert_contains "\"host_label\": \"${host}\"" "$(cat "${DEST}/.backupsystem/identity.json")" \
	"l'identité garde l'étiquette du premier init"

printf 'étiquette : ok\n'
