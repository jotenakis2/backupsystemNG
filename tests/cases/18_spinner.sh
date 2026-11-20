#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck disable=SC2016 # expressions évaluées par le bash enfant qui source ui.sh
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- frames : braille en UTF-8, ASCII sinon -------------------------------
run_capture bash -c 'LANG=fr_FR.UTF-8; source "${BSNG_ROOT}/lib/ui.sh"; ui_spinner_frames'
assert_eq "10" "$(printf '%s\n' "${OUTPUT}" | wc -l)" "dix frames braille en UTF-8"
assert_contains "⠋" "${OUTPUT}" "première frame braille"
run_capture bash -c 'LC_ALL=C; source "${BSNG_ROOT}/lib/ui.sh"; ui_spinner_frames'
assert_eq "4" "$(printf '%s\n' "${OUTPUT}" | wc -l)" "quatre frames ASCII en locale C"
assert_contains "|" "${OUTPUT}" "frame ASCII en locale C"

# Signature du spinner : le tag [INFO] (littéral — les crochets sont des classes
# de caractères dans un glob, donc à quoter), UNE frame quelconque (braille en
# UTF-8, ASCII sinon), puis le libellé. La simple présence du libellé ne prouve
# rien : le message de journal le contient aussi, sans frame.
# ESC[K termine chaque ligne d'avancement : c'est ce qui distingue le rendu
# terminal du rendu muet, sans dépendre des chemins affichés.
ESC_K=$(printf '\033')[K

spinner_seen() {
	local out=$1 esc f
	# ESC construit par printf : aucune séquence d échappement à écrire en
	# dur dans le fichier (deux niveaux de citation s y perdent).
	esc=$(printf '\033')'[K'
	# braille (UTF-8) et les trois frames ASCII sans ambiguïté ; la barre
	# oblique inversée n est pas listée, elle ferme la liste de frames.
	for f in ⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏ "|" "/" "-"; do
		[[ ${out} == *"${f}${esc}"* ]] && return 0
	done
	return 1
}

# --- hors terminal : aucune décoration ------------------------------------
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "backup sans terminal"
if spinner_seen "${OUTPUT}"; then
	fail "spinner affiché hors terminal"
fi

if ! command -v script >/dev/null 2>&1; then
	printf 'spinner : script(1) absent, contrôle du terminal ignoré\n'
	printf 'spinner : ok\n'
	exit 0
fi

# Exécute la commande sous un pseudo-terminal, comme un vrai utilisateur.
# TERM est posé explicitement : le harnais de test tourne en TERM=dumb, où le
# spinner doit justement rester muet.
run_tty() {
	local cmd
	cmd=$(printf '%q ' "$@")
	set +e
	OUTPUT=$(TERM=xterm-256color script -qec "${cmd}" /dev/null 2>&1)
	RC=$?
	set -e
}

# --- pseudo-terminal : le libellé d'avancement apparaît -------------------
run_tty "${BSNG_BIN}" --no-color --config "${CONF}" backup --only specific
assert_eq "0" "${RC}" "backup sous pseudo-terminal"
if ! spinner_seen "${OUTPUT}"; then
	fail "spinner absent sur un terminal"
fi
assert_contains "B/s" "${OUTPUT}" "débit affiché sur la ligne du spinner"

# --- locale C : frames ASCII, pas de braille illisible -------------------
cmd=$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" backup --only specific)
set +e
OUTPUT=$(LC_ALL=C TERM=xterm-256color script -qec "${cmd}" /dev/null 2>&1)
RC=$?
set -e
assert_eq "0" "${RC}" "backup sous LC_ALL=C"
if ! spinner_seen "${OUTPUT}"; then
	fail "spinner absent en locale C"
fi
# L'indicateur ferme la ligne : en locale C ce sont les frames ASCII, et
# aucune frame braille ne doit apparaître.
case ${OUTPUT} in
*"|"${ESC_K}* | *"/"${ESC_K}* | *"-"${ESC_K}*) ;;
*) fail "en locale C, les frames doivent rester ASCII" ;;
esac
case ${OUTPUT} in
*"⠋"* | *"⠙"* | *"⠹"*) fail "frame braille en locale C" ;;
*) ;;
esac

# --- terminal muet (TERM=dumb) : pas de spinner --------------------------
cmd=$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" backup --only specific)
set +e
OUTPUT=$(TERM=dumb script -qec "${cmd}" /dev/null 2>&1)
RC=$?
set -e
assert_eq "0" "${RC}" "backup sous TERM=dumb"
if spinner_seen "${OUTPUT}"; then
	fail "spinner affiché sur un terminal muet (TERM=dumb)"
fi

# --- --quiet : silence même sur un terminal ------------------------------
run_tty "${BSNG_BIN}" --no-color --quiet --config "${CONF}" backup --only specific
assert_eq "0" "${RC}" "backup --quiet sous pseudo-terminal"
if spinner_seen "${OUTPUT}"; then
	fail "spinner affiché en --quiet"
fi

# --- --progress : rsync tient le compteur, pas de spinner ----------------
run_tty "${BSNG_BIN}" --no-color --progress --config "${CONF}" backup --only specific
assert_eq "0" "${RC}" "backup --progress sous pseudo-terminal"
if spinner_seen "${OUTPUT}"; then
	fail "spinner affiché en --progress (rsync affiche déjà son compteur)"
fi

# --- le transfert s'est bien fait dans les six cas -----------------------
n=$(find "${SNAPS}" -mindepth 1 -maxdepth 1 -type d | wc -l)
assert_eq "6" "${n}" "six snapshots créés"
id=$(latest_id)
assert_exists "${SNAPS}/${id}/specific${HOME_SRC}/alice/notes.txt"

# --- progression : fichier volatile local, recopié dans le snapshot --------
run_capture bsng backup --only specific
assert_eq "0" "${RC}" "backup pour la progression"
id=$(latest_id)
assert_exists "${SNAPS}/${id}/logs/progress.txt"
progress=$(cat "${SNAPS}/${id}/logs/progress.txt")
assert_contains "écrits" "${progress}" "volume écrit consigné"
assert_contains "terminé" "${progress}" "ligne de fin de progression"
# heure locale avec son décalage, pas un « Z » : on lit ces lignes à l'œil
case ${progress} in
*[+-][0-9][0-9]:[0-9][0-9]*) ;;
*) fail "horodatage de progression sans décalage horaire : ${progress}" ;;
esac
# l'identifiant du snapshot porte l'heure locale et son décalage : il nomme des
# dossiers, donc on doit pouvoir le lire sans convertir de tête. Le décalage est
# à position fixe (après les 19 caractères de date-heure), un éventuel suffixe
# anti-collision « -2 » venant après.
if [[ ! ${id:19:5} =~ ^[+-][0-9]{4}$ ]]; then
	fail "identifiant de snapshot sans décalage horaire : ${id}"
fi
# rien de volatile n'est écrit dans le dépôt lui-même
assert_missing "${DEST}/.backupsystem/logs/${id}.progress"

printf 'spinner : ok\n'
