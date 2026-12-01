#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck disable=SC2310 # prédicats testés dans une condition : set -e n'a pas de prise sur leurs corps
# shellcheck disable=SC2016 # expressions évaluées par le bash enfant qui source ui.sh
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
ok() { printf 'ok: %s\n' "$*"; }

sandbox_init

# Signature de la ligne d'avancement : sur UNE ligne (segments séparés par \r),
# le libellé du transfert et l'effacement de fin de ligne (ESC[K). Le libellé
# seul ne prouve rien — le journal le contient aussi, sans décoration — et ESC[K
# seul est émis au nettoyage final.
ESC_K=$(printf '\033')[K

line_seen() {
	local out=$1 seg
	local esc
	esc=$(printf '\033')'[K'
	while IFS= read -r seg; do
		[[ ${seg} == *"data backup of"* && ${seg} == *"${esc}"* ]] && return 0
	done < <(printf '%s' "${out}" | tr '\r' '\n')
	return 1
}

# --- hors terminal : aucune décoration ------------------------------------
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup sans terminal"
if line_seen "${OUTPUT}"; then
	fail "ligne d'avancement affichée hors terminal"
fi

if ! command -v script >/dev/null 2>&1; then
	printf 'spinner : script(1) absent, contrôle du terminal ignoré\n'
	printf 'spinner : ok\n'
	exit 0
fi

# Exécute la commande sous un pseudo-terminal, comme un vrai utilisateur.
# TERM est posé explicitement : le harnais de test tourne en TERM=dumb, où la
# ligne d'avancement doit justement rester muette. NO_COLOR est retiré (run.sh
# l'exporte pour les cas hors TTY) : sous un pseudo-terminal, un utilisateur
# normal voit les couleurs, et c'est ce rendu-là qu'on vérifie.
run_tty() {
	local cmd
	cmd=$(printf '%q ' "$@")
	set +e
	OUTPUT=$(env -u NO_COLOR TERM=xterm-256color script -qec "${cmd}" /dev/null 2>&1)
	RC=$?
	set -e
}

# --- pseudo-terminal : le libellé d'avancement apparaît -------------------
run_tty "${BSNG_BIN}" --no-color --config "${CONF}" backup --only data
assert_eq "0" "${RC}" "backup sous pseudo-terminal"
if ! line_seen "${OUTPUT}"; then
	fail "ligne d'avancement absente sur un terminal"
fi
assert_contains "B/s" "${OUTPUT}" "débit affiché sur la ligne d'avancement"

# --- le titre du run est coloré sur un terminal --------------------------
# Les runs ci-dessus passent --no-color ; celui-ci vérifie le rendu par défaut
# (run_tty retire NO_COLOR, que run.sh exporte pour les cas hors TTY).
bold_blue=$(printf '\033[1m\033[34m')
run_tty "${BSNG_BIN}" --config "${CONF}" backup --dry-run --only data
assert_eq "0" "${RC}" "backup --dry-run sous pseudo-terminal"
if [[ ${OUTPUT} != *"${bold_blue}"* ]]; then
	fail "le titre du run devrait être en gras + bleu sur un terminal"
fi
# --no-color : même rendu qu'un journal, aucune séquence
run_tty "${BSNG_BIN}" --no-color --config "${CONF}" backup --dry-run --only data
assert_eq "0" "${RC}" "backup --dry-run --no-color"
if [[ ${OUTPUT} == *"${bold_blue}"* ]]; then
	fail "--no-color ne doit pas colorer le titre"
fi

# --- locale C : la ligne reste lisible (aucun glyphe animé en jeu) --------
cmd=$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" backup --only data)
set +e
OUTPUT=$(LC_ALL=C TERM=xterm-256color script -qec "${cmd}" /dev/null 2>&1)
RC=$?
set -e
assert_eq "0" "${RC}" "backup sous LC_ALL=C"
if ! line_seen "${OUTPUT}"; then
	fail "ligne d'avancement absente en locale C"
fi

# --- terminal muet (TERM=dumb) : pas de ligne ----------------------------
cmd=$(printf '%q ' "${BSNG_BIN}" --no-color --config "${CONF}" backup --only data)
set +e
OUTPUT=$(TERM=dumb script -qec "${cmd}" /dev/null 2>&1)
RC=$?
set -e
assert_eq "0" "${RC}" "backup sous TERM=dumb"
if line_seen "${OUTPUT}"; then
	fail "ligne d'avancement affichée sur un terminal muet (TERM=dumb)"
fi

# --- --quiet : silence même sur un terminal ------------------------------
run_tty "${BSNG_BIN}" --no-color --quiet --config "${CONF}" backup --only data
assert_eq "0" "${RC}" "backup --quiet sous pseudo-terminal"
if line_seen "${OUTPUT}"; then
	fail "ligne d'avancement affichée en --quiet"
fi

# --- --progress : rsync tient le compteur, pas de ligne maison -----------
run_tty "${BSNG_BIN}" --no-color --progress --config "${CONF}" backup --only data
assert_eq "0" "${RC}" "backup --progress sous pseudo-terminal"
if line_seen "${OUTPUT}"; then
	fail "ligne d'avancement affichée en --progress (rsync affiche déjà son compteur)"
fi

# --- le transfert s'est bien fait dans les six cas -----------------------
n=$(find "${DATASNAPS}" -mindepth 1 -maxdepth 1 -type d | wc -l)
assert_eq "6" "${n}" "six snapshots créés"
id=$(latest_id data)
assert_exists "${DATASNAPS}/${id}/data/alice/notes.txt"

# --- progression : fichier volatile local, recopié dans le snapshot --------
run_capture bsng backup --only data
assert_eq "0" "${RC}" "backup pour la progression"
id=$(latest_id data)
assert_exists "${DATASNAPS}/${id}/logs/progress.txt"
progress=$(cat "${DATASNAPS}/${id}/logs/progress.txt")
assert_contains "written" "${progress}" "volume écrit consigné"
# Le compteur de fichiers ne voit un fichier qu'une fois TERMINÉ. À zéro, il n'a
# rien à dire : la colonne reste vide (« - ») plutôt que d'annoncer « 0 files »
# pendant tout le transfert d'un gros fichier, ce qui se lit comme un gel. Quand
# il y a un compte, le mot « done » dit ce qu'il mesure.
case ${progress} in
*"0 files"*)
	fail "le compteur annonce encore « 0 files » : ${progress}"
	;;
*) : ;;
esac
case ${progress} in
*" files · "*)
	fail "un compte de fichiers doit dire « done » : ${progress}"
	;;
*) : ;;
esac
case ${progress} in
*"files done"* | *"| -"*)
	ok "compteur de fichiers : soit vide, soit « done »"
	;;
*) fail "colonne des fichiers inattendue : ${progress}" ;;
esac
assert_contains "finished" "${progress}" "ligne de fin de progression"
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
