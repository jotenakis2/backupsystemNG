#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck disable=SC2310 # prédicats testés dans une condition : set -e n'a pas de prise sur leurs corps
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- commentaire en fin de ligne -----------------------------------------
printf 'KEEP_SYSTEM_LAST="2"   # deux snapshots\n' >>"${CONF}"
run_capture bsng config get KEEP_SYSTEM_LAST
assert_eq "2" "${OUTPUT}" "commentaire de fin de ligne accepté"
sed -i '/^KEEP_SYSTEM_LAST="2"/d' "${CONF}"

# un '#' sans espace ne coupe pas la valeur
printf 'EMAIL="a#b@example.com"\n' >>"${CONF}"
run_capture bsng config get EMAIL
assert_eq "a#b@example.com" "${OUTPUT}" "'#' collé conservé"
sed -i '/^EMAIL="a#b@example.com"/d' "${CONF}"

# --- config set : antislash préservé, guillemet refusé -------------------
bsng config set EMAIL 'a\b@example.com' >/dev/null
run_capture bsng config get EMAIL
assert_eq 'a\b@example.com' "${OUTPUT}" "antislash préservé"
run_capture bsng config set EMAIL 'a"b'
assert_eq "2" "${RC}" "guillemet refusé"
bsng config set EMAIL "" >/dev/null

# --- --only vide ----------------------------------------------------------
run_capture bsng backup --only ""
assert_eq "2" "${RC}" "--only vide => code usage"

# --- restaurations incohérentes ------------------------------------------
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup de référence"
run_capture bsng restore --part meta --only /etc/motd --to "${TS}/r"
assert_eq "2" "${RC}" "--only avec la partie meta supprimée => usage"
mkdir -p -- "${TS}/r"
run_capture bsng restore --part system --only /etc/../etc/motd --to "${TS}/r"
assert_eq "2" "${RC}" "composant .. refusé"

# --- rétention non numérique ---------------------------------------------
run_capture bsng prune --keep-system-last abc --yes
assert_eq "2" "${RC}" "keep-last non numérique => usage"

# --- archive dans l'arborescence des snapshots ---------------------------
run_capture bsng archive --output "${SNAPS}"
assert_eq "2" "${RC}" "archive dans les snapshots => refus"

# --- sorties JSON valides ------------------------------------------------
if command -v jq >/dev/null 2>&1; then
	run_capture bsng list snapshots --json
	assert_eq "0" "${RC}" "list --json"
	printf '%s' "${OUTPUT}" | jq -e . >/dev/null || fail "list --json n'est pas du JSON valide"

	run_capture bsng verify --health --json
	assert_eq "0" "${RC}" "verify --health --json"
	printf '%s' "${OUTPUT}" | jq -e . >/dev/null || fail "verify --json n'est pas du JSON valide"

	run_capture bsng doctor --json
	if [[ ${RC} != 0 && ${RC} != 4 ]]; then
		fail "doctor --json : code inattendu ${RC}"
	fi
	printf '%s' "${OUTPUT}" | jq -e . >/dev/null || fail "doctor --json n'est pas du JSON valide"
fi

# --- --quiet : la conclusion, et RIEN d'autre ----------------------------
# Un run lancé par minuteur est silencieux à dessein, mais une sortie
# entièrement vide rendait « a bien tourné » indistinguable de « n'a rien fait »
# dans journalctl. La conclusion est la seule ligne que --quiet laisse passer.
run_capture bsng backup --only system --quiet
assert_eq "0" "${RC}" "backup --quiet"
assert_contains "backupsystemNG: backup " "${OUTPUT}" "la conclusion est écrite sous --quiet"
stray=$(printf '%s\n' "${OUTPUT}" | grep -vc '^backupsystemNG: ' || true)
assert_eq "0" "${stray}" "aucune autre ligne que la conclusion sous --quiet"

# --- clé obsolète : un seul avertissement, hors de la sortie machine ------
printf 'ARCHIVE_COMPRESS="zstd -T0"\n' >>"${CONF}"
run_capture bsng doctor
warns=$(printf '%s\n' "${OUTPUT}" | grep -c -- "deprecated key ignored") || warns=0
assert_eq "1" "${warns}" "clé obsolète : un seul avertissement malgré le double chargement"

run_capture bsng config check
assert_eq "0" "${RC}" "config check avec clé obsolète"
assert_contains "deprecated key ignored" "${OUTPUT}" "avertissement conservé"

if command -v jq >/dev/null 2>&1; then
	# stdout seul : l'avertissement doit partir sur la sortie d'erreur
	set +e
	stdout_json=$(bsng doctor --json 2>"${TS}/doctor.err")
	json_rc=$?
	set -e
	if [[ ${json_rc} != 0 && ${json_rc} != 4 ]]; then
		fail "doctor --json avec clé obsolète : code inattendu ${json_rc}"
	fi
	printf '%s' "${stdout_json}" | jq -e . >/dev/null ||
		fail "doctor --json pollué par l'avertissement de clé obsolète"
fi

run_capture bsng config check --quiet
if [[ ${OUTPUT} == *"clé obsolète"* ]]; then
	fail "clé obsolète : l'avertissement doit se taire en mode quiet"
fi
sed -i '/^ARCHIVE_COMPRESS=/d' "${CONF}"

# --- doctor : tableau aligné malgré les accents ---------------------------
# Le champ libellé doit occuper exactement 28 caractères visuels, suivi d'une
# espace. Mesure en octets sous locale C : `printf '%-28s'` remplit sur les
# octets, donc un libellé accentué décalait la colonne d'un cran par accent.
_aligned() {
	local line=$1
	local LC_ALL=C
	local -i i=7 vis=0 n=${#line} b
	while ((i < n && vis < 28)); do
		printf -v b '%d' "'${line:i:1}"
		i=$((i + 1))
		if ((b < 128 || b > 191)); then
			vis=$((vis + 1))
		fi
	done
	((vis == 28)) || return 1
	[[ ${line:i:1} == " " ]]
}

run_capture bsng doctor
while IFS= read -r line; do
	case ${line} in
	"[WARN] "* | "[FAIL] "*) ;;
	*) continue ;;
	esac
	_aligned "${line}" || fail "ligne du tableau doctor mal alignée : ${line}"
done < <(printf '%s\n' "${OUTPUT}")

# --- init --dry-run n'écrit rien -----------------------------------------
run_capture bsng init --config-dir "${TS}/etc-dry" --destination "${TS}/dest-dry" --dry-run
assert_eq "0" "${RC}" "init --dry-run"
assert_missing "${TS}/etc-dry/backupsystemNG.conf"
assert_missing "${TS}/dest-dry"

# --- delete config fonctionne même si la configuration est cassée ---------
printf 'ligne totalement invalide\n' >>"${CONF}"
run_capture bsng delete config --yes
assert_eq "0" "${RC}" "delete config avec configuration cassée"
assert_missing "${CONF}"

# --- suppression des alias de l'ancienne CLI -----------------------------
run_capture bsng --help
assert_eq "0" "${RC}" "help"
if [[ ${OUTPUT} == *"ÉQUIVALENCES AVEC L'ANCIENNE VERSION"* ]]; then
	fail "les équivalences de l'ancienne CLI ne doivent plus être documentées"
fi
run_capture bsng -R
assert_eq "2" "${RC}" "option ancienne inconnue => usage"
assert_contains "migrate to the current commands" "${OUTPUT}" "message de migration"

printf 'audit : ok\n'
