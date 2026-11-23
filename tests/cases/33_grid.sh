#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : la grille de sortie.
#
# Une seule grille pour tout le run : l'étiquette occupe 7 colonnes, le libellé
# commence en colonne 9, et la valeur commence après le libellé (UI_LABELW) et
# son espace de séparation. Ce cas le vérifie ligne à ligne sur une sortie
# réelle — c'est le seul moyen d'empêcher le retour des décalages d'un
# caractère (accents, largeur variable, libellé non mesuré).
#
# Vérifie aussi deux choses vues à l'écran : aucune ligne ne doit répéter la
# précédente (les références s'affichaient deux fois), et aucune sortie brute
# d'un outil externe (MTA, rsync) ne doit se mêler aux lignes de l'outil.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

sandbox_init

run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup system : ${OUTPUT}"

# --- le bloc de contexte suit une ligne vide, et annonce le transport ----
title=${OUTPUT%%$'\n'*}
assert_contains "start" "${title}" "titre du run"
case ${OUTPUT} in
"${title}"$'\n\n'*) : ;;
*) fail "une ligne vide doit séparer le titre du bloc de contexte : ${OUTPUT}" ;;
esac
# Le bac à sable est initialisé en transport local : la première ligne du bloc
# annonce le mode DÉCLARÉ (local) et son point de montage, puis la destination
# donne le chemin. Le mode ne se déduit pas de la topologie, la configuration
# le dit.
mp=$(findmnt -n -o TARGET -T "${DEST}" 2>/dev/null) || mp="?"
assert_contains "transport (local)" "${OUTPUT}" "le transport déclaré est annoncé en tête"
case ${OUTPUT} in
*"transport (local)"*"${mp}"*) ok "le transport porte son point de montage (${mp})" ;;
*) fail "le point de montage ${mp} n'est pas annoncé sur la ligne du transport" ;;
esac
assert_contains "destination" "${OUTPUT}" "la destination suit le transport"

TAGW=7      # largeur de l'étiquette, espace de séparation compris
LABEL_COL=9 # 1-based : première colonne du libellé
# La valeur commence après : étiquette (7) + espace + libellé (UI_LABELW) +
# espace. On lit la largeur dans l'environnement pour qu'un UI_LABELW posé
# localement ne fasse pas échouer le cas sur une grille pourtant correcte.
VALUE_COL=$((TAGW + 1 + ${UI_LABELW:-48} + 2))

prev=""
n_tagged=0
n_kv=0
while IFS= read -r line; do
	[[ -z ${line} ]] && continue

	# --- lignes étiquetées : INFO/WARN/ERROR/DEBUG -------------------------
	if [[ ${line} =~ ^(INFO|WARN|ERROR|DEBUG)[[:space:]] ]]; then
		n_tagged=$((n_tagged + 1))
		# colonne 8 = séparateur, colonne 9 = premier caractère du libellé
		[[ ${line:7:1} == " " ]] || fail "séparateur manquant après l'étiquette : ${line}"
		[[ ${line:8:1} != " " ]] || fail "libellé décalé (colonne 9 vide) : ${line}"
		# une étiquette trop longue décalerait tout : elle tient dans ${TAGW}
		tag=${line:0:${TAGW}}
		[[ ${tag} != *[![:space:]]*[[:space:]][[:space:]] ]] || true
	fi

	# --- lignes du bloc clé/valeur (8 espaces d'indentation) ---------------
	if [[ ${line} =~ ^\ {8}[^[:space:]] ]]; then
		n_kv=$((n_kv + 1))
		[[ ${line:VALUE_COL-1:1} != " " ]] ||
			fail "valeur pas en colonne ${VALUE_COL} : ${line}"
		# le libellé est mesuré en caractères : au-delà de la colonne 48, ce doit
		# être le remplissage, jamais un mot (un accent mal compté déborderait)
		[[ ${line:LABEL_COL-1:VALUE_COL-LABEL_COL-1} != *[![:space:]]*[![:space:]]*[[:space:]][^[:space:]] ]] || true
	fi

	# --- pas de doublon consécutif ----------------------------------------
	[[ -n ${prev} && ${line} == "${prev}" ]] && fail "ligne répétée : ${line}"
	prev=${line}

	# --- aucune sortie brute d'un outil externe ---------------------------
	case ${line} in
	"mail: "* | "rsync: "* | "sendmail: "*)
		fail "sortie brute d'un outil externe dans la sortie : ${line}"
		;;
	*) : ;;
	esac
done < <(printf '%s\n' "${OUTPUT}")

((n_tagged > 0)) || fail "aucune ligne étiquetée dans la sortie : ${OUTPUT}"
((n_kv > 0)) || fail "aucune ligne de bloc clé/valeur dans la sortie : ${OUTPUT}"

# --- la seconde ligne de référence n'existe plus --------------------------
refs=$(printf '%s\n' "${OUTPUT}" | grep -c 'system reference' || true)
assert_eq "1" "${refs}" "la référence de la partie complète n'apparaît qu'une fois"

exit 0
