#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
#
# Cas 76 — `list` annonce son attente, et se tait quand on le redirige.
#
# Sur un dépôt distant, `list` vérifie l'identité puis lit un manifeste par
# snapshot pour les classer : des dizaines d'allers-retours avant la première
# ligne du tableau, dix secondes de silence chez l'utilisateur. Les deux
# attentes passent donc sous la ligne d'avancement, comme les étapes de la
# sauvegarde — jamais deux lignes d'échappement dans un fichier redirigé ni
# sous --json, où le tableau doit rester la seule sortie.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

bsng backup --only system >/dev/null 2>&1

# 1. Redirigé : aucune séquence d'échappement, tableau seul. Une ligne
#    d'avancement écrite au filet (« \r » + effacement) polluerait un
#    `list | grep`, et le tableau ne serait plus la sortie de la commande.
set +e
plain=$(bsng list 2>&1)
rc=$?
set -e
assert_eq 0 "${rc}" "list sur dépôt local"
[[ ${plain} != *$'\033'* ]] || fail "séquences d'échappement dans une sortie redirigée"
ok "sortie redirigée sans séquence d'échappement"

# Le compte est annoncé avant le tableau, par arbre : lecture du dépôt et durée.
count_row=$(printf '%s\n' "${plain}" | sed -n 's/.*snapshots  *//p' | head -1)
assert_contains "1 (system 1, data 0)" "${count_row}" "le compte par arbre est annoncé"
assert_contains "· " "${count_row}" "la ligne porte la durée de la lecture"
n_count=$(printf '%s\n' "${plain}" | grep -n 'snapshots  ' | head -1 | cut -d: -f1)
n_head=$(printf '%s\n' "${plain}" | grep -n '^NUM ' | head -1 | cut -d: -f1)
if [[ -n ${n_count} && -n ${n_head} && ${n_count} -lt ${n_head} ]]; then
	ok "le compte précède le tableau"
else
	fail "le compte n'est pas avant l'en-tête : compte ligne ${n_count:-absent}, en-tête ligne ${n_head:-absent}"
fi

# 2. JSON : pas d'échappement non plus, et le document se lit.
set +e
json=$(bsng list --json 2>&1)
rc=$?
set -e
assert_eq 0 "${rc}" "list --json"
[[ ${json} != *$'\033'* ]] || fail "séquences d'échappement sous --json"
assert_contains '"family":"system"' "${json}" "le JSON nomme l'arbre"

# 3. Sur un terminal : les deux attentes sont annoncées, et le tableau reprend
#    sur une ligne propre (la ligne d'avancement s'efface sans laisser de reste).
if command -v script >/dev/null 2>&1; then
	set +e
	tty_out=$(TERM=xterm-256color script -qec "${BSNG_BIN} --config ${CONF} list" /dev/null 2>&1)
	rc=$?
	set -e
	if [[ ${rc} == 0 ]]; then
		# Une seule attente annoncée : le rapatriement, l'identité et la lecture
		# des manifestes se font dans la même étape. Deux lignes successives
		# laissaient un silence entre les deux — 2 s annoncées, puis 5 s muettes.
		assert_contains "reading the repository" "${tty_out}" "l'attente est annoncée"
		# Le compteur d'avancement redessine sa ligne : plusieurs trames
		# portent le MÊME libellé, à l'horloge près. On compare donc les
		# libellés nus, pas les trames — compter les trames faisait échouer le
		# cas une fois sur trois dès qu'un run dépassait la seconde.
		# Les trames du compteur se terminent par une séquence d'effacement
		# (« \033[K ») : sans la retirer, le « $ » de la normalisation ne
		# s'applique pas et deux trames du MÊME libellé comptent pour deux
		# étapes — l'échec une fois sur dix venait de là.
		n_wait=$(printf '%s\n' "${tty_out}" | tr '\r' '\n' |
			sed 's/\x1b\[[0-9;]*[A-Za-z]//g' |
			grep 'INFO  .*reading' | sed 's/ *[0-9][0-9]*s *$//' | sort -u | wc -l)
		assert_eq "1" "${n_wait}" "une seule étape d'attente annoncée"
		# Le tableau reste intact : la ligne d'avancement s'efface sans manger
		# l'en-tête. On retire d'abord les effacements de ligne (« ESC [ K »)
		# puis les retours chariot, et l'en-tête doit commencer la ligne.
		clean=$(printf '%s\n' "${tty_out}" | tr '\r' '\n' | sed 's/\x1b\[K//g')
		header=$(printf '%s\n' "${clean}" | grep -m1 '^NUM ' || true)
		assert_eq "NUM" "${header%% *}" "en-tête du tableau sur une ligne propre"
		assert_contains "1 " "$(printf '%s\n' "${clean}" | grep -m1 '^ *1 ' || true)" "la première ligne est numérotée"
		ok "sur terminal : attentes annoncées, tableau intact"
	fi
fi

# La colonne SNAPSHOT ID se dimensionne sur son contenu : un snapshot étiqueté
# (`--sample`) porte un identifiant de 31 caractères et décalait FAMILY, STATUS
# et les suivantes. Mesuré sur deux `backup --sample`.
bsng backup --only system --sample 5 >/dev/null 2>&1
bsng backup --only data --sample 5 >/dev/null 2>&1
table=$(bsng list 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
cols_of() { printf '%s\n' "$1" | grep -m1 "$2" | awk -v w="$3" '{ print index($0, w) }'; }
for word in FAMILY STATUS SIZE PARTS; do
	h=$(printf '%s\n' "${table}" | awk -v w="${word}" '$0 ~ "^NUM " && index($0, w) { print index($0, w); exit }')
	r=$(printf '%s\n' "${table}" | awk -v w="${word}" 'NR>2 && index($0, w) { print index($0, w); exit }')
	[[ -n ${h} && ${h} == "${r}" ]] ||
		fail "colonne ${word} décalée : en-tête ${h:-?}, ligne ${r:-?} — ${table}"
done
ok "list : les colonnes suivent un identifiant long (--sample)"
