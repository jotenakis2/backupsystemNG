#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# check.sh — lint + tests. Aucune tolérance : shellcheck --enable=all doit
# sortir sans aucune remontée, y compris les règles de style.
#
# Usage :
#   ./check.sh            lint + tous les tests (le gate)
#   ./check.sh --lint     lint seul (quelques secondes)
#   ./check.sh --tests    tests seuls (variables de BSNG_JOBS)
#   ./check.sh --fast     lint + un filet de 8 cas (une vingtaine de secondes)
#   ./check.sh --only 26,55,82
#                         lint + les cas nommés (préfixe de nom)
#
# --fast est un FILET, pas une validation (≈ 20 s). Il couvre la suppression,
# les exclusions, la réparation de « latest », la mesure des fichiers écrits et
# le schéma du manifeste. Selon ce qu'on touche, viser avec --only :
# sauvegarde/restauration → 03,55,58 · vérification → 09,77 · archivage → 06,82 ·
# transport ssh → 29,46 · mise en page → 11,18. Le gate complet reste dû avant
# une publication, un changement de manifeste ou du transport.
#
# Jusqu'au 2026-11-19, la commande `shellcheck` de la machine était shuck en
# mode compatibilité, qui n'émet pas les optionnels de style
# (SC2248/2249/2250/2292/2312) et perd les erreurs de parsing. Le nom est
# revenu au vrai ShellCheck ; le gate vérifie donc explicitement qu'il parle au
# vrai binaire et échoue plutôt que de valider à vide.
#
# Mesure (2026-11-20) : -x NE remonte PAS les diagnostics des fichiers sourcés,
# seulement leurs définitions. ~7 400 lignes de lib/ échappaient donc au gate.
# Les modules sont lintés un par un. Deux familles d'exclusions, très
# différentes — ne pas les confondre :
#
# 1. Artefacts du lint par module (indiscutables, un module seul ne peut pas les
#    éviter) : SC2034 (variable posée ici, lue ailleurs), SC2154 (définie
#    ailleurs), SC1091 (source d'un chemin dynamique), SC2329 (fonction jamais
#    appelée : les doublures de test, chargées par PATH).
# 2. Un choix de style NON bloquant, mesuré : SC2312 seul, désormais (1 380
#    occurrences : 869 dans lib/, 452 dans les cas, 59 dans la VM). Les trois
#    autres ont été traités le 2026-12-01 et n'ont plus d'exclusion de famille —
#    SC2249 (60 bras `*) ;;`), SC2250 (273 accolades posées par
#    `shellcheck -f diff`), SC2016 (5 directives de ligne, chacune motivée). Une
#    occurrence NOUVELLE de ces trois-là rougira donc la porte.
#
#    SC2312 ne sera PAS ramené à zéro, et c'est une décision, pas un reste. Un
#    chantier d'analyse (quatre relectures indépendantes le 2026-12-01) a
#    classé les 1 380 sites : ~90 % sont des valeurs d'affichage (une
#    substitution morte donne un message incomplet, jamais une écriture fausse)
#    ou des codes déjà capturés. Ramener lib/ à zéro coûterait 15 à 25 h sur
#    869 lignes des chemins rsync, quoting vérifié à la main, et n'apporterait
#    RIEN à la porte : SC2312 reste exclu par famille, 1 380 ou 0 site ne change
#    pas l'exclusion. Dans les cas de test, zéro coûterait 2 à 3 h de `|| true`
#    — une suppression pure, sans un gramme de détection en plus.
#    Ce qui a été corrigé, c'est l'inverse : les SITES où le statut comptait
#    vraiment (15 trouvés, 2026-12-01) — `delete` qui annonçait un succès sur un
#    dépôt muet, une liste de points de montage tronquée, l'échantillon de
#    sommes de contrôle, la version NFS de la cible. Deux précisions mesurées
#    pour qui reprendrait le sujet : sous `set -Eeuo pipefail`, une substitution
#    en ARGUMENT n'abandonne pas le script (seule `x=$(cmd)` le fait), et dans
#    un TUBE le statut remonte déjà — l'amas « tube » n'est donc pas un vrai
#    positif. Ne pas rouvrir la chasse au zéro sans une mesure qui contredise
#    celle-ci.
#
# ShellCheck 0.12 (2026-12-03) a ajouté trois règles ; aucune n'est exclue :
#   - SC2311 (1 251 sites) est corrigé à la SOURCE par `shopt -s inherit_errexit`
#     dans bin/backupsystem, tests/run.sh et tests/lib.sh. Une substitution
#     `x=$(f)` ne masque plus l'échec de f. Les sites ne sont pas rustinés un à
#     un : le problème était que `set -e` ne traversait pas la substitution, et
#     il ne le traverse plus.
#   - SC2337 (4 sites) : les `cmd | grep -m1` des cas 70 et 76 sont passés en
#     here-string. Sous pipefail, `grep -m1` ferme le tube, le producteur meurt
#     de SIGPIPE, et le statut du pipeline dépendait de l'ordonnancement.
#   - SC2336 (1 site) : `cp -rL` → `cp -RL` pour /etc/cron.d. `-r` n'est pas
#     spécifié par POSIX ; `-L` reste, on veut le contenu des fichiers pointés,
#     pas des liens morts dans le snapshot. Ne pas suivre la suggestion
#     `cp -R` de ShellCheck, qui change le comportement.
#
# Les scripts qui tournent en root sur le NAS (share/nas) sont lintés SANS
# concession de style : une coquille y coûte l'accès au serveur.
#
# Performance : le point d'entrée n'est PAS linté avec -x. Il ne fait que
# définir six variables et appeler main() ; -x y forçait le parse complet des
# 14 modules (49 s) pour les relinter juste après (12 s). Sans -x, il coûte
# 0,1 s, au prix de deux exclusions (SC1091, SC2034) qui sont exactement ce que
# -x servait à éviter. Les cinq passes sont indépendantes : elles tournent en
# parallèle et leurs codes se cumulent.
LINT_ENTRY_EXCLUDES=(-e "SC1091,SC2034")
# La version de shellcheck décide du verdict : la CI l'épingle à celle-ci
# (.github/workflows/ci.yml, tarball officiel + empreinte). Un écart local n'est
# pas une faute — Arch avance — mais un rouge local qu'on ne comprend pas, ou un
# vert ici et rouge là-bas, se lit souvent là d'abord : le 0.11.0 d'ubuntu-latest
# rendait un SC2031 faux (les globales posées par tests/lib.sh, analysé dans le
# même passage, passaient pour « modifiées dans un sous-shell ») que le 0.12.0
# ne rend plus. Le lint nomme donc la version lue et l'écart.
LINT_CI_VERSION="0.12.0"
# Le harnais (check.sh, tests/lib.sh) n'a aucune raison d'avoir besoin des
# exclusions des cas : il ne définit pas de globales lues ailleurs. Une faute de
# frappe sur une variable y serait donc un vrai défaut, et doit rester visible.
LINT_HARNESS_EXCLUDES=(-e "SC1091")
# SC2312 : les cas passent des substitutions en argument d'assertion
# (`assert_eq "0000" "$(umask)" …`) ; le statut de la substitution n'est pas le
# signal, l'assertion l'est. Toléré ici une fois plutôt qu'en tête de chaque
# cas : 452 occurrences mesurées le 2026-12-01. Les modules portent la même
# tolérance, pour la même raison. Le pourquoi du NON-zéro est en tête de
# fichier (point 2) : c'est une décision chiffrée, pas un chantier en attente.
LINT_TEST_EXCLUDES=(-e "SC1091,SC2034,SC2154,SC2312,SC2329")
# Les quatre exclusions des modules, une par une, avec leur mesure du
# 2026-12-01 — c'est le bloc qui expliquait le moins, alors qu'il tolère le plus.
# SC2034 (129 sur les 146 du dépôt) : faux positif STRUCTUREL. Chaque module est
#   linté seul, donc une variable posée dans dest.sh et lue dans cmd_backup.sh
#   paraît morte. Une dizaine échappent même à un relevé par nom : elles se
#   lisent indirectement — nom construit (`opt="OPT_KEEP_…"` puis `${!opt}`),
#   contexte arithmétique (`((OPT_APPLY != 0))`), chaîne de `trap`
#   (`BSNG_GUEST_DONE`). Restent 15 réellement mortes, relevées ce jour-là
#   (`BSNG_LOG_LEVEL`, `meta_of`, `UPDATE_CURRENT`, `BACKUP_ATTR_FAILURES`,
#   `saved_flow`…), à enlever par un lot de ménage. Rétablir la règle ferait
#   rougir la porte en permanence pour 131 faux positifs.
# SC2154 (224) : même cause, et SANS remède par -x — mesuré : ShellCheck ne
#   rapporte pas les remontées d'un fichier sourcé, seulement leurs définitions.
#   Suivre les sources ne résout donc pas les globales des autres modules.
# SC2329 : fonction appelée depuis un autre module.
# SC2312 (869) : voir le point 2 en tête de fichier — non-zéro assumé.
LINT_MODULE_EXCLUDES=(-e "SC2034,SC2154,SC2329,SC2312")
# Scripts du NAS et assistants installés (`share/bin`, `share/nas`, complétion
# bash). Ils reçoivent leurs globales de l'appelant (`BSNG_*`, `CFG`) et
# sourcent des chemins calculés : mêmes artefacts qu'ailleurs, et mesurés — deux
# SC2154, aucun SC2034 depuis que `local cur prev words cword` a perdu ses deux
# variables mortes. Aucune tolérance de style au-delà.
LINT_SHARE_EXCLUDES=(-e "SC2034,SC2154,SC1091")
# Scripts de VM (outils de développement, jamais installés) : mêmes exclusions
# que les modules, sans plus — SC2249 et SC2250 y ont été traités le 2026-12-01
# (bras `*) ;;` et accolades), et les « ls | grep » corrigés bien avant
# (SC2010/SC2012) : eux pouvaient mentir sur un nom exotique.
LINT_VM_EXCLUDES=(-e "SC2034,SC2154,SC2312")
# Sixième passe, la seule qui voie le programme ENTIER : -x suit les sources et
# -a (--check-sourced) rapporte aussi leurs remontées. C'est ce qui rend SC2034
# et SC2154 utilisables — mesuré : 26 et 1 remontées ici, contre 146 et 235
# quand chaque module est jugé seul. Coût : 57 s (le parse complet des dix-sept
# modules), d'où les cinq autres passes qui, elles, restent immédiates.
#
# Limite à connaître : une variable lue SEULEMENT par un cas de test paraît
# morte ici (la passe ne voit que le programme). C'est ainsi que TUI_LANG a été
# signalée à tort — le cas 85 la lit. Avant de supprimer une remontée SC2034 de
# cette passe, un `grep` dans tests/ tranche.
#
# Trois codes y sont tolérés, pour une seule raison : ShellCheck fusionne les
# portées de même nom entre fichiers. `detail`, `label`, `keep`, `entries`,
# `out`, `timers`… sont une chaîne dans une fonction et un tableau dans une
# autre — chaque fois sous `local`, donc sans contact à l'exécution. SC2178
# (« variable used as an array »), SC2128 (« expanding an array without an
# index ») et SC2179 en découlent. SC2310/SC2312 : mêmes bruits qu'ailleurs.
LINT_WHOLE_EXCLUDES=(-e "SC2310,SC2312,SC2128,SC2178,SC2179")

set -Eeuo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
cd -- "${here}"

# Filet rapide : cinq cas courts qui attrapent le plus vite une régression de
# comportement ou de mise en page. Mesuré sur la machine de l'auteur (cas seul) :
# 38 → 5 s · 07 → 9 s · 54 → 9 s · 43 → 11 s · 26 → 14 s. Les cas lourds
# (03 backup+restore → 31 s, 09 verify → 36 s, 58 couverture → 24 s) se
# demandent nommément : --only 03,55,58.
FAST_CASES="07 26 38 43 54"

# --- --changed : les cas qui touchent ce qu'on vient de modifier ------------
# Un fichier modifié → les mots cherchés dans les NOMS de cas. Le choix se fait
# par nom, jamais par numéro : un cas ajouté reste couvert, une table de numéros
# vieillit en silence.
#
# Un fichier ABSENT de cette table fait tomber --changed sur la suite complète :
# un choix trop étroit rend un vert qui ne veut rien dire, et personne ne le
# remarque. C'est la seule règle acceptable ici.
declare -A CHANGED_TOKENS=(
	[lib/cmd_backup.sh]="backup snapshot two_trees data_root cache exclusions progress rsync metadata go_snapshot single guards sample"
	[lib/cmd_restore.sh]="restore layout"
	[lib/cmd_prune.sh]="prune retention"
	[lib/cmd_delete.sh]="delete remove"
	[lib/cmd_schedule.sh]="schedule calendar"
	[lib/cmd_doctor.sh]="doctor"
	[lib/cmd_init.sh]="init depot destination guards"
	[lib/cmd_verify.sh]="verify health"
	[lib/cmd_archive.sh]="archive push dryrun"
	[lib/cmd_config.sh]="config"
	[lib/cmd_update.sh]="update"
	[lib/cmd_list.sh]="list"
	[lib/cmd_tui.sh]="tui language"
	[lib/cmd_chroot.sh]="chroot"
	[lib/cmd_server.sh]="server"
	[lib/user.sh]="user"
	[lib/dest.sh]="dest transport mount restore ssh lock cifs nfs autofs identity"
	[lib/ui.sh]="ui help grid report title align completion"
	[lib/notify.sh]="notify mail"
	[lib/repo.sh]="repo depot lock"
	[lib/snapshot.sh]="snapshot metadata two_trees schema"
	[lib/layout.sh]="layout restore"
	[lib/util.sh]="util"
	[lib/tui-i18n.sh]="tui language"
	[share/templates/backupsystemNG.conf]="init config restore"
	[share/templates/RESTORE.md]="restore snapshot_docs"
	[share/templates/RESTORE-fr.md]="restore snapshot_docs"
	[share/completions/_backupsystem]="completion help contracts"
	[share/completions/backupsystem.bash]="completion help contracts"
	[share/man/backupsystem.1]="help contracts"
	[share/man/backupsystem.fr.1]="help contracts"
	[Makefile]="make install"
)

# Fichiers centraux : les toucher demande la suite entière, et le dire.
CHANGED_FULL=(
	bin/backupsystem lib/core.sh lib/cli.sh lib/config.sh
	tests/lib.sh tests/run.sh check.sh
)

# Remplit SELECTED_CASES (numéros) et SELECTED_REASON (pourquoi la suite
# complète). Pas de sortie sur stdout : un appel dans une substitution de
# commande désactive set -e pour tout le corps de la fonction, et cette fonction
# doit pouvoir mourir.
SELECTED_CASES=()
SELECTED_REASON=""
changed_selection() {
	local line path tokens num base c tok n
	local -a files=() seed=()
	local status_out=""
	SELECTED_CASES=()
	SELECTED_REASON=""
	read -r -a seed <<<"${FAST_CASES}"
	SELECTED_CASES=("${seed[@]}")
	status_out=$(git status --porcelain 2>/dev/null) || status_out=""
	while IFS= read -r line; do
		[[ -n ${line} ]] || continue
		files+=("${line:3}")
	done <<<"${status_out}"
	for path in "${files[@]}"; do
		case ${path} in
		tests/cases/*.sh)
			base=${path##*/}
			num=${base%%_*}
			[[ ${num} =~ ^[0-9]+$ ]] && SELECTED_CASES+=("${num}")
			continue
			;;
		*) : ;;
		esac
		for c in "${CHANGED_FULL[@]}"; do
			if [[ ${path} == "${c}" ]]; then
				SELECTED_REASON="suite complète : ${path} est central"
				return 0
			fi
		done
		tokens=${CHANGED_TOKENS[${path}]:-}
		if [[ -z ${tokens} ]]; then
			case ${path} in
			*.md | docs/* | .github/*) continue ;;
			*) : ;;
			esac
			SELECTED_REASON="suite complète : ${path} n'est pas dans la table"
			return 0
		fi
		for c in tests/cases/*.sh; do
			base=${c##*/}
			for tok in ${tokens}; do
				if [[ ${base} == *${tok}* ]]; then
					SELECTED_CASES+=("${base%%_*}")
					break
				fi
			done
		done
	done
	return 0
}

mode=all
fast_cases=""
case ${1:-} in
"") ;;
--lint) mode=lint ;;
--tests) mode=tests ;;
--fast)
	mode=all
	fast_cases=${FAST_CASES}
	;;
--changed)
	mode=all
	changed_selection
	if [[ -n ${SELECTED_REASON} ]]; then
		printf '%s\n' "${SELECTED_REASON}" >&2
		fast_cases=""
	else
		# Déduplication sans sous-shell : « mapfile < <(…) » masque le code de
		# retour de la substitution.
		declare -A seen=()
		listed=""
		n=""
		for n in "${SELECTED_CASES[@]}"; do
			[[ -n ${seen[${n}]:-} ]] && continue
			seen[${n}]=1
			listed+="${listed:+ }${n}"
		done
		fast_cases=${listed}
		printf 'cas choisis : %s\n' "${fast_cases}" >&2
		if [[ -z ${fast_cases} ]]; then
			printf 'aucun cas ne correspond : rien à jouer\n' >&2
			fast_cases=${FAST_CASES}
		fi
	fi
	;;
--only)
	mode=all
	fast_cases=${2:-}
	if [[ -z ${fast_cases} ]]; then
		printf '--only demande une liste de cas (ex. 26,55,82)\n' >&2
		exit 2
	fi
	;;
-h | --help)
	printf 'usage : %s [--lint|--tests|--fast|--changed|--only LIST]\n' "${0##*/}" >&2
	exit 0
	;;
*)
	printf 'argument inconnu : %s (attendu --lint, --tests, --fast, --changed, --only)\n' "$1" >&2
	exit 2
	;;
esac

status=0

# --- lint ---------------------------------------------------------------
if [[ ${mode} != "tests" ]]; then
	printf '== shellcheck ==\n'
	lint_bin=shellcheck
	# La version est lue UNE fois, hors de la condition : un « cmd | grep -q »
	# ou une substitution de processus dans un `elif` rend la garde elle-même
	# fragile (SC2312), et cette garde existe pour attraper les gardes molles.
	lint_version=""
	if command -v "${lint_bin}" >/dev/null 2>&1; then
		lint_version=$("${lint_bin}" --version 2>/dev/null) || lint_version=""
	fi
	if ! command -v "${lint_bin}" >/dev/null 2>&1; then
		printf 'shellcheck absent : lint impossible\n' >&2
		status=1
	elif [[ ${lint_version} != *"shell script analysis tool"* ]]; then
		printf 'shellcheck present but not the real ShellCheck (shuck compat mode): refusing to lint\n' >&2
		status=1
	else
		# Une passe par famille de fichiers, toutes en parallèle. Leurs sorties
		# sont recopiées telles quelles (shellcheck écrit sur stdout et stderr),
		# et le code agrégé décide.
		lint_num=$(awk '/^version:/ {print $2; exit}' <<<"${lint_version}") || lint_num=""
		printf 'version %s (CI : %s)\n' "${lint_num:-inconnue}" "${LINT_CI_VERSION}"
		tmp_lint=$(mktemp -d) || {
			printf 'répertoire temporaire impossible\n' >&2
			exit 1
		}
		trap 'rm -rf -- "${tmp_lint}"' EXIT

		run_lint() {
			local tag=$1
			shift
			"${lint_bin}" -P SCRIPTDIR --enable=all "$@" \
				>"${tmp_lint}/${tag}.out" 2>&1 || echo "${tag}" >"${tmp_lint}/${tag}.rc"
		}

		pids=()
		run_lint entry "${LINT_ENTRY_EXCLUDES[@]}" bin/backupsystem &
		pids+=($!)
		run_lint harness "${LINT_HARNESS_EXCLUDES[@]}" check.sh tests/lib.sh &
		pids+=($!)
		# tests/lib.sh figure aussi ici : shellcheck n'évalue SC2311 (set -e
		# désactivé dans une substitution) qu'en voyant le fichier qui pose
		# l'errexit. Sans lui, chaque cas isolé produirait cinq faux positifs.
		run_lint tests "${LINT_TEST_EXCLUDES[@]}" tests/run.sh tests/lib.sh tests/cases/*.sh tests/bin/* &
		pids+=($!)
		run_lint modules "${LINT_MODULE_EXCLUDES[@]}" lib/*.sh &
		pids+=($!)
		# La complétion bash est un programme, pas un document : livrée aux
		# utilisateurs, elle a longtemps échappé au lint parce que son nom ne
		# finit pas par « .sh » (27 remontées le jour où on l'a branchée).
		run_lint share "${LINT_SHARE_EXCLUDES[@]}" share/bin/bsng-mail share/nas/*.sh \
			share/completions/*.bash &
		pids+=($!)
		run_lint vm "${LINT_VM_EXCLUDES[@]}" tests/vm/*.sh &
		pids+=($!)
		# Le programme entier, en dernier : c'est la passe lente (57 s), et la
		# seule à voir SC2034/SC2154 sur le vrai code, globales connues.
		run_lint whole "${LINT_WHOLE_EXCLUDES[@]}" -x -a bin/backupsystem &
		pids+=($!)
		for pid in "${pids[@]}"; do
			wait "${pid}" || true
		done

		# Réaffichage dans un ordre stable, indépendant de l'ordre d'arrivée.
		for tag in entry harness tests modules share vm whole; do
			cat -- "${tmp_lint}/${tag}.out"
			if [[ -f ${tmp_lint}/${tag}.rc ]]; then
				status=1
			fi
		done
	fi
fi

# --- assertions à direction vide ----------------------------------------
# `assert_eq "0" "$(find … | wc -l)"` passe aussi quand le dossier n'existe
# pas : la commande échoue, ne rend rien, et « rien » est exactement ce que
# l'assertion attend. Même forme pour `assert_eq "" "$(comm …)"`, où une clé
# qui sort du format disparaît des deux côtés de la comparaison.
#
# La règle ne demande pas de renoncer à ces assertions : elle exige qu'une
# GARDE ait été posée plus tôt dans le même fichier — `assert_exists`,
# `assert_is_dir`, un `[[ -d … ]]`, ou le plancher de non-vacuité
# (`assert_eq "1" "$(( $(wc -l <… ) >= N ? 1 : 0 ))"`). C'est cette garde qui
# distingue « il n'y a rien » de « je n'ai pas pu regarder ».
if [[ ${mode} != "tests" ]]; then
	printf '\n== assertions à direction vide ==\n'
	vides=$(awk '
		FNR == 1 { garde = 0 }
		/assert_exists|assert_is_dir|assert_missing|\[\[ -[defn] / { garde = 1 }
		/assert_eq "1" "\$\(\( \$\(wc -l/ { garde = 1 }
		/assert_eq "(0)?" "\$\(/ && /(find|ls|comm|diff|grep -c|wc -l) [^\n]*/ { if (!garde) printf "%s:%d:%s\n", FILENAME, FNR, $0 }
	' tests/cases/*.sh 2>/dev/null || true)
	if [[ -n ${vides} ]]; then
		printf '%s\n' "${vides}"
		printf 'une assertion vide sur un listing passe quand la commande échoue :\n' >&2
		printf 'poser une garde avant (assert_exists, [[ -d … ]], ou un plancher de\n' >&2
		printf 'non-vacuité) — sinon « rien » et « pas regardé » sont indiscernables\n' >&2
		status=1
	fi
fi

# --- tubes qui mentent ---------------------------------------------------
# `producteur | grep -q` sous pipefail rend 141 dès que grep sort au premier
# résultat : le producteur prend un SIGPIPE et le tube entier est en échec.
# Un test « présent / absent » répond alors FAUX — vert sur une machine au
# repos, rouge sur un runner chargé — et dans lib/ l'outil se trompe lui-même
# (compte absent d'un groupe, clé crue inconnue). Le motif est interdit : un
# herestring (`grep -q PAT <<<"${var}"`) ou une substitution de processus
# (`grep -q PAT < <(cmd)`) font le même travail sans tuyau.
#
# Le motif est écrit avec une classe d'un caractère pour ne pas se dénoncer
# lui-même : ce fichier contient « gr[e]p », que l'expression ne reconnaît pas.
if [[ ${mode} != "tests" ]]; then
	printf '\n== tubes vers grep -q ==\n'
	tubes=$(grep -rnE --include='*.sh' --exclude-dir=.git -- "\|[[:space:]]*gr[e]p[[:space:]]+-[a-zA-Z]*q" . 2>/dev/null |
		grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
	if [[ -n ${tubes} ]]; then
		printf '%s\n' "${tubes}"
		printf 'un tube vers grep -q ment sous pipefail (SIGPIPE, code 141) :\n' >&2
		printf 'un herestring (<<<) ou une substitution de processus (< <(cmd)) font le même\n' >&2
		printf 'travail sans tuyau ; le producteur ne meurt plus du SIGPIPE\n' >&2
		status=1
	fi
fi

# --- sortie en deux colonnes --------------------------------------------
# Une ligne d'état ou de bilan passe par la grille (`log_info_row`,
# `log_ok_row`, `ui_dry_row`) : sujet court en colonne 1, fait en colonne 2. La
# phrase en une seule colonne casse l'alignement du bloc où elle tombe — mesuré
# dans `delete` : « INFO deleting snapshot … from the data tree » au milieu d'un
# tableau déjà aligné.
#
# `delete` est à ZÉRO (c'est la commande qui a posé la question, conversion
# faite). Ailleurs la dette est FIGÉE, fichier par fichier : un fichier ne peut
# pas en ajouter, et en retirer une demande de baisser son compte ici. La liste
# se raccourcit, elle ne s'allonge pas — sinon la règle ne dit rien du neuf.
if [[ ${mode} != "tests" ]]; then
	printf '\n== sortie en deux colonnes ==\n'
	declare -A dette=(
		[cmd_backup.sh]=5
		[cmd_chroot.sh]=1
		[cmd_config.sh]=3
		[cmd_init.sh]=19
		[cmd_list.sh]=1
		[cmd_prune.sh]=4
		[cmd_restore.sh]=17
		[cmd_schedule.sh]=15
		[cmd_server.sh]=22
		[cmd_verify.sh]=4
		[core.sh]=2
		[layout.sh]=9
	)
	ecarts=""
	for f in lib/*.sh; do
		base=${f##*/}
		n=$(grep -cE '(log_info|log_ok|ui_info|ui_dry) "' "${f}" 2>/dev/null || true)
		attendu=${dette[${base}]:-0}
		if ((n != attendu)); then
			ecarts+="${f} : ${n} ligne(s) en une colonne, ${attendu} attendue(s)"$'\n'
		fi
	done
	if [[ -n ${ecarts} ]]; then
		printf '%s' "${ecarts}"
		printf 'une ligne INFO/OK/DEBUG se lit en deux colonnes (log_info_row,\n' >&2
		printf 'log_ok_row, ui_dry_row) : la forme en une phrase casse l alignement\n' >&2
		printf 'du bloc ou elle tombe. Baisser le compte d un fichier en convertissant.\n' >&2
		status=1
	fi
fi

# --- tests --------------------------------------------------------------
if [[ ${mode} != "lint" ]]; then
	printf '\n== tests ==\n'
	if ! BSNG_CASES="${fast_cases}" bash tests/run.sh; then
		status=1
	fi
fi

if ((status == 0)); then
	printf '\nOK\n'
else
	printf '\nÉCHEC\n' >&2
fi
exit "${status}"
