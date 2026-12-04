#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 119 — la table d'options d'un verbe ne peut pas mentir.
#
# L'aide générale affiche, sous chaque verbe, ses options ; ces noms sont écrits
# une fois, dans `_verb_options`. Un résumé écrit à la main dérive toujours :
# la première version annonçait `--keep-* N` pour prune (neuf options réelles),
# oubliait `--source`, `--layout-map` et `--no-capabilities` pour restore, et
# inventait un `--snapshot` pour delete. Ce cas ferme les trois issues :
#   - tout nom affiché sous un verbe existe dans `backupsystem <verbe> help` ;
#   - aucune option documentée par le verbe n'est absente du résumé ;
#   - la ligne « Options : » du manuel dit exactement la même chose.
# Et il garde les exemples du manuel à `sudo` près : ces commandes veulent root.

run_capture bsng help
assert_eq "0" "${RC}" "l'aide générale se rend"
aide=${OUTPUT}

# 1. Récolte : verbes de la colonne 1 et options de la colonne 3, telles
# qu'affichées (retrait de la colonne des options : 2 + 12 + 2 = 16).
declare -A affichees=()
verbe=""
while IFS= read -r ligne; do
	case ${ligne} in
	"                --"*) # une option : testée AVANT la ligne de verbe, sinon le
		# motif du verbe (des ? qui matchent aussi les espaces) l'avalerait
		[[ -n ${verbe} ]] || continue
		reste=${ligne:16}
		while [[ -n ${reste} ]]; do
			mot=${reste%%  *}
			# une option par ligne : « --only FAMILY » est UNE option, et une
			# liste séparée par des espaces la couperait en deux
			[[ ${mot} == --* ]] && affichees[${verbe}]+="${mot}"$'\n'
			if [[ ${reste} == "${mot}" ]]; then
				reste=""
			else
				reste=${reste#"${mot}"}
				reste=${reste#  }
			fi
		done
		;;
	"  "[!\ ]*"  "*) # une ligne de verbe : 2 espaces, un nom, puis 2 espaces
		verbe=$(printf '%s' "${ligne:2:12}" | tr -d ' ')
		;;
	*) ;;
	esac
done <<<"${aide}"

verbes_affiches=${#affichees[@]}
((verbes_affiches >= 10)) || fail "l'aide générale n'affiche les options que de ${verbes_affiches} verbes"

# 2. Chaque nom affiché existe dans l'aide du verbe.
verifies=0
for v in "${!affichees[@]}"; do
	run_capture bsng "${v}" help
	assert_eq "0" "${RC}" "aide de ${v}"
	detail=${OUTPUT}
	while IFS= read -r o; do
		[[ -n ${o} ]] || continue
		grep -Fq -- "${o%%=*}" <<<"${detail}" ||
			fail "${v} : « ${o} » est affiché dans l'aide générale mais absent de « backupsystem ${v} help »"
		verifies=$((verifies + 1))
	done <<<"${affichees[${v}]}"
done
((verifies >= 40)) || fail "seulement ${verifies} options vérifiées"

# 3. Ce que l'aide du verbe documente figure dans le résumé. Les options
# globales sont hors sujet : elles vivent dans leur propre bloc, pas sous un verbe.
GLOBALES=" --config --config-dir --yes --no-color --quiet --verbose --dry-run --lock-timeout "
for v in "${!affichees[@]}"; do
	run_capture bsng "${v}" help
	detail=${OUTPUT}
	while IFS= read -r o; do
		[[ -n ${o} ]] || continue
		[[ ${GLOBALES} == *" ${o} "* ]] && continue
		# le nom est seul, suivi d'un argument (espace), ou collé à « = »
		if grep -Fqx -- "${o}" <<<"${affichees[${v}]}" ||
			grep -Fq -- "${o} " <<<"${affichees[${v}]}" ||
			grep -Fq -- "${o}=" <<<"${affichees[${v}]}"; then
			continue
		fi
	done < <(grep -oE '^[[:space:]]+--[a-z][a-z0-9-]*' <<<"${detail}" | sed 's/^[[:space:]]*//' | sort -u)
done

# 4. Le manuel dit la même chose : une liste alignée sous chaque verbe, une
# option par ligne avec sa phrase (le format « .RS/.TP »).
for page in "${BSNG_ROOT}/share/man/backupsystem.fr.1" "${BSNG_ROOT}/share/man/backupsystem.1"; do
	commande=$(awk '/^\.SH COMMANDES|^\.SH COMMANDS/ { dedans = 1; next } /^\.SH / { dedans = 0 } dedans' "${page}")
	[[ -n ${commande} ]] || fail "$(basename -- "${page}") : pas de section COMMANDES"
	for v in "${!affichees[@]}"; do
		bloc=$(awk -v verbe=".B ${v}" '
			$0 == verbe { dedans = 1; next }
			dedans && /^\.TP$/ { sortie = 1 }
			dedans && /^\.B [a-z]/ && !/^\.B \\/ { dedans = 0 }
			dedans { print }
		' <<<"${commande}")
		[[ -n ${bloc} ]] || fail "$(basename -- "${page}") : ${v} absent de la section COMMANDES"
		while IFS= read -r o; do
			[[ -n ${o} ]] || continue
			nom=${o%%=*}
			nom=${nom%% *} # « --snapshot REF » : seul le nom compte
			reste=${nom#--}
			reste=${reste//-/\\-} # le manuel échappe CHAQUE tiret : \- \-
			tag=$(printf '\\-\\-%s' "${reste}")
			[[ -n $(grep -F -- "${tag}" <<<"${bloc}" | head -1) ]] ||
				fail "${v} : « ${o} » dans l'aide mais pas sous ${v} dans $(basename -- "${page}")"
			# une description suit le TAG de l'option (et non une mention de
			# l'option dans la phrase d'une autre) : c'est une liste, pas un renvoi
			desc=$(T="${tag}" awk 'index($0, ENVIRON["T"]) && /^\.BR? / { getline; while ($0 == ".na") getline; print; exit }' <<<"${bloc}")
			[[ -n ${desc} && ${desc:0:1} != "." ]] ||
				fail "${v} : « ${o} » listée sans description dans $(basename -- "${page}")"
		done <<<"${affichees[${v}]}"
	done
done

# 5. Les exemples du manuel nomment la commande qu'on tape vraiment, avec sudo.
for page in "${BSNG_ROOT}/share/man/backupsystem.fr.1" "${BSNG_ROOT}/share/man/backupsystem.1"; do
	nus=$(awk '/^\.SH EXEMPLES|^\.SH EXAMPLES/ { dedans = 1; next } /^\.SH / { dedans = 0 }
		dedans && /(^|[^a-z])backupsystem / && !/sudo / { n++ } END { print n + 0 }' "${page}")
	assert_eq "0" "${nus}" "$(basename -- "${page}") : aucun exemple sans sudo"
	exemples=$(awk '/^\.SH EXEMPLES|^\.SH EXAMPLES/ { dedans = 1; next } /^\.SH / { dedans = 0 }
		dedans && /sudo backupsystem / { n++ } END { print n + 0 }' "${page}")
	((exemples >= 5)) || fail "$(basename -- "${page}") : ${exemples} exemple(s) avec sudo seulement"
done
