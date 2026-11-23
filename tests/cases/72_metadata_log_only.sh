#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : les relevés de métadonnées vont au journal, pas à l'écran.
#
# Demandé après une vraie sauvegarde : « file capabilities 13 binaries », « mise
# tools (root) 31 tools », « npm packages », « flatpak (system) », « environment
# (mbanjieu) », « systemd timers (mbanjieu) 13 units enabled »… Ces lignes sont
# des PIÈCES du snapshot (des fichiers de ${meta}/), pas des événements du run :
# elles n'ont pas à occuper la sortie d'une sauvegarde ordinaire. Elles restent
# dans le journal, et reviennent à l'écran avec --verbose.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

sandbox_init

# --- 1. run ordinaire : on garde sa sortie ET son journal --------------------
run_capture bsng backup
assert_eq 0 "${RC}" "run ordinaire : ${OUTPUT}"
ordinary=${OUTPUT}
# Le journal du run vit dans l'arbre de la partie. Les relevés de métadonnées
# appartiennent à la partie SYSTEM quand elle tourne ; sinon au data.
log=""
if [[ -d ${SYSSNAPS} ]] && (($(find "${SYSSNAPS}" -maxdepth 1 -mindepth 1 -type d 2>/dev/null | wc -l) > 0)); then
	log="${SYSSNAPS}/$(latest_id system)/logs/backup.log"
elif [[ -d ${DATASNAPS} ]]; then
	log="${DATASNAPS}/$(latest_id data)/logs/backup.log"
fi
[[ -n ${log} && -r ${log} ]] || fail "journal du run introuvable (system puis data)"

# --- 2. les relevés réellement produits par ce bac à sable ------------------
# La liste dépend des outils présents sur la machine : on la mesure au lieu de
# la supposer, en --verbose (c'est là qu'ils sont à l'écran).
run_capture bsng --verbose backup
assert_eq 0 "${RC}" "run verbeux : ${OUTPUT}"
present=()
for label in "environment (" "systemd timers" "file capabilities" "mise tools" \
	"npm packages" "cargo tools" "flatpak (" "SELinux"; do
	if [[ ${OUTPUT} == *"${label}"* ]]; then
		present+=("${label}")
	fi
done
if ((${#present[@]} == 0)); then
	fail "aucun relevé de métadonnées en --verbose : le cas ne prouverait rien"
fi
ok "--verbose montre les relevés : ${present[*]}"

# --- 3. le journal les garde, la console d'un run ordinaire non -------------
for label in "${present[@]}"; do
	if ! grep -qF -- "${label}" "${log}"; then
		fail "« ${label} » manque au journal ${log}"
	fi
	if [[ ${ordinary} == *"${label}"* ]]; then
		fail "le relevé « ${label} » occupe la console au lieu du journal"
	fi
done
ok "les relevés sont au journal (${log##*/}) et pas sur la console"

# --- les métadonnées font partie du snapshot : pas de ligne vide avant ------
# Le transfert, son relevé d'exclusions et le relevé de métadonnées sont UNE
# étape du run : une ligne vide entre eux séparait deux choses qui vont
# ensemble (les métadonnées sont dans le même snapshot).
if printf '%s\n' "${ordinary}" | awk '
	/^[[:space:]]*$/ { blank = 1; next }
	/metadata/ && blank { found = 1 }
	{ blank = 0 }
	END { exit(found ? 0 : 1) }'; then
	fail "une ligne vide sépare encore les métadonnées du bloc précédent"
fi
ok "les métadonnées suivent le transfert sans ligne vide"
