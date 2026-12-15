#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : montrer, créer et tester une archive depuis la TUI, et les deux
# commandes CLI derrière ces écrans — `list archives` et `archive --test`.
#
# Le test décompresse l'archive dans ~/.cache/testbsng : le dossier est vidé
# d'abord, et une archive chiffrée `.age` exige la clé privée age (`--key`);
# une archive en clair refuse une clé donnée. Ne touche ni au dépôt ni à la
# configuration.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

bsng backup --only system,data >/dev/null
sys_id=$(latest_id system)
data_id=$(latest_id data)
mkdir -p -- "${TS}/out"
bsng archive --snapshot "${sys_id}" --part system --output "${TS}/out" >/dev/null
archive=$(compgen -G "${TS}/out/*.tar.zst" | head -1)
[[ -n ${archive} ]] || fail "aucune archive produite : $(ls -- "${TS}/out")"
name=$(basename -- "${archive}")

# --- 1. `list archives` : tableau, JSON, dossier vide ---------------------
run_capture bsng list archives --output "${TS}/out"
assert_eq "0" "${RC}" "list archives — ${OUTPUT}"
assert_contains "${name}" "${OUTPUT}" "le tableau nomme l'archive"
assert_contains "${TS}/out" "${OUTPUT}" "le tableau nomme le dossier"
assert_contains "ENCRYPTED" "${OUTPUT}" "le tableau dit si elle est chiffrée"

set +e
out_json=$(bsng list archives --output "${TS}/out" --json 2>/dev/null)
rc_json=$?
set -e
assert_eq "0" "${rc_json}" "list archives --json"
printf '%s' "${out_json}" | jq -e . >/dev/null || fail "JSON illisible : ${out_json}"
assert_contains "\"directory\":\"${TS}/out\"" "${out_json}" "le JSON nomme le dossier"
assert_contains "\"name\":\"${name}\"" "${out_json}" "le JSON nomme l'archive"
assert_contains '"encrypted":false' "${out_json}" "le JSON dit l'archive en clair"

mkdir -p -- "${TS}/vide"
run_capture bsng list archives --output "${TS}/vide"
assert_eq "0" "${RC}" "dossier sans archive : pas une erreur"
assert_contains "none in" "${OUTPUT}" "le dossier vide le dit"
run_capture bsng --quiet list archives --output "${TS}/out"
assert_contains "list archives: 1 archive" "${OUTPUT}" "la conclusion --quiet compte les archives"

# --- 2. `archive --test` : décompression dans le cache, dossier vidé ------
cache="${TS}/cache"
missing=$(compgen -G "${TS}/out/*.tar.zst" | head -1)
run_capture env XDG_CACHE_HOME="${cache}" bsng archive --test "${missing}"
assert_eq "0" "${RC}" "archive --test en clair — ${OUTPUT}"
assert_exists "${cache}/testbsng/${sys_id}/system/etc/motd" "l'arbre est décompressé dans ~/.cache/testbsng"
# Un reste d'un essai précédent ne survit pas : le dossier est vidé d'abord.
printf 'vieux\n' >"${cache}/testbsng/reste.txt"
run_capture env XDG_CACHE_HOME="${cache}" bsng archive --test "${missing}"
assert_eq "0" "${RC}" "archive --test rejoué"
assert_missing "${cache}/testbsng/reste.txt" "le dossier de test est vidé avant la décompression"

run_capture env XDG_CACHE_HOME="${cache}" bsng --quiet archive --test "${missing}"
assert_contains "archive test: ${name}" "${OUTPUT}" "la conclusion --quiet nomme l'archive testée"
assert_contains "${cache}/testbsng" "${OUTPUT}" "la conclusion nomme le dossier de sortie"

# --- 3. refus : option hors périmètre, fichier absent, --key sans chiffré --
run_capture bsng archive --test "${TS}/absente.tar.zst"
assert_eq "4" "${RC}" "archive absente => préflight 4"
run_capture bsng archive --test "${missing}" --snapshot "${sys_id}"
assert_eq "2" "${RC}" "--snapshot avec --test => usage 2"
run_capture bsng backup --test "${missing}"
assert_eq "2" "${RC}" "--test hors de archive => usage 2"
run_capture bsng archive --key "${TS}/key.txt"
assert_eq "2" "${RC}" "--key sans --test => usage 2"
run_capture bsng archive --test "${missing}" --key "${TS}/key.txt"
assert_eq "2" "${RC}" "--key sur une archive en clair => usage 2"
assert_contains "in clear" "${OUTPUT}" "le refus dit que l'archive n'est pas chiffrée"

# --- 4. archive chiffrée : clé obligatoire, puis décompression ------------
if command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
	age-keygen -o "${TS}/key.txt" 2>/dev/null
	chmod 600 -- "${TS}/key.txt"
	age-keygen -y "${TS}/key.txt" >"${TS}/recipients.txt"
	bsng config set AGE_KEY "${TS}/recipients.txt" >/dev/null
	mkdir -p -- "${TS}/out-age"
	bsng archive --snapshot "${data_id}" --part data --output "${TS}/out-age" >/dev/null 2>&1
	enc=$(compgen -G "${TS}/out-age/*.tar.zst.age" | head -1)
	[[ -n ${enc} ]] || fail "aucune archive chiffrée : $(ls -- "${TS}/out-age")"

	run_capture bsng list archives --output "${TS}/out-age"
	assert_contains "yes" "${OUTPUT}" "le tableau marque l'archive chiffrée"
	set +e
	enc_json=$(bsng list archives --output "${TS}/out-age" --json 2>/dev/null)
	set -e
	assert_contains '"encrypted":true' "${enc_json}" "le JSON marque l'archive chiffrée"

	run_capture env XDG_CACHE_HOME="${cache}" bsng archive --test "${enc}"
	assert_eq "2" "${RC}" "archive chiffrée sans --key => usage 2"
	assert_contains "--key" "${OUTPUT}" "le refus nomme --key"
	run_capture env XDG_CACHE_HOME="${cache}" bsng archive --test "${enc}" --key "${TS}/absent.key"
	assert_eq "4" "${RC}" "clé absente => préflight 4"

	run_capture env XDG_CACHE_HOME="${cache}" bsng archive --test "${enc}" --key "${TS}/key.txt"
	assert_eq "0" "${RC}" "archive chiffrée avec sa clé — ${OUTPUT}"
	assert_exists "${cache}/testbsng/${data_id}/data/alice/notes.txt" \
		"l'archive chiffrée est déchiffrée et décompressée"

	# Mauvaise clé : age échoue, et le test ne rend pas un faux succès.
	age-keygen -o "${TS}/autre.key" 2>/dev/null
	run_capture env XDG_CACHE_HOME="${cache}" bsng archive --test "${enc}" --key "${TS}/autre.key"
	assert_eq "7" "${RC}" "mauvaise clé => échec archive/cloud 7"
fi

# --- 5. le sous-menu Archive de la TUI offre les trois gestes -------------
fake=${TS}/fakebin
mkdir -p -- "${fake}"
export GUM_LOG=${TS}/gum.log
: >"${GUM_LOG}"
cat >"${fake}/gum" <<'FAKE'
#!/bin/sh
case ${1:-} in
choose)
	shift
	for a in "$@"; do printf '%s\n' "$a" >>"${GUM_LOG:-/dev/null}"; done
	exit 1
	;;
*) : ;;
esac
exit 0
FAKE
chmod +x -- "${fake}/gum"

probe_menu=$(PATH="${fake}:${PATH}" BSNG_TUI_PLAIN=1 BSNG_LIB_DIR="${BSNG_ROOT}/lib" \
	bash -c '
		set -Eeuo pipefail
		lib=$1 bin=$2 conf=$3
		BSNG_LIB_DIR=${lib}
		for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
		source "${lib}/cmd_tui.sh"
		BSNG_CONFIG_FILE="${conf}" ctx_load
		TUI_BIN=${bin} TUI_ARGS=(--config "${conf}") TUI_CONF=${conf}
		CFG[TUI_LANGUAGE]=en
		_tui_icons
		tui_i18n_init
		_tui_archive
	' _ "${BSNG_ROOT}/lib" "${BSNG_BIN}" "${CONF}" 2>&1) || true
assert_contains "Show the archives" "$(cat -- "${GUM_LOG}")" "le sous-menu propose Afficher"
assert_contains "Create an archive" "$(cat -- "${GUM_LOG}")" "le sous-menu propose Créer"
assert_contains "Test an archive" "$(cat -- "${GUM_LOG}")" "le sous-menu propose Tester"

# --- 6. « Tester » demande la clé pour une archive .age et la transmet ----
if command -v age >/dev/null 2>&1 && [[ -n ${enc:-} ]]; then
	queue=${TS}/queue.txt
	printf '%s\n%s\n' "${TS}/out-age" "${TS}/key.txt" >"${queue}"
	cat >"${fake}/gum" <<'FAKE'
#!/bin/sh
case ${1:-} in
choose)
	shift
	dernier=""
	for a in "$@"; do
		dernier=$a
		case $a in *"${CHOIX}"*) printf '%s\n' "$a"; exit 0 ;; esac
	done
	printf '%s\n' "${dernier}"
	;;
input)
	if [ -s "${GUM_INPUT_QUEUE:-/dev/null}" ]; then
		IFS= read -r ligne <"${GUM_INPUT_QUEUE}"
		tail -n +2 -- "${GUM_INPUT_QUEUE}" >"${GUM_INPUT_QUEUE}.next"
		mv -- "${GUM_INPUT_QUEUE}.next" "${GUM_INPUT_QUEUE}"
		printf '%s\n' "${ligne}"
	else
		printf '%s\n' "${GUM_INPUT:-}"
	fi
	;;
confirm) exit 0 ;;
pager) cat ;;
style)
	shift
	printf '%s\n' "$*"
	;;
*) : ;;
esac
exit 0
FAKE
	chmod +x -- "${fake}/gum"
	run_capture env PATH="${fake}:${PATH}" GUM_INPUT_QUEUE="${queue}" CHOIX="$(basename -- "${enc}")" \
		XDG_CACHE_HOME="${cache}" BSNG_TUI_PLAIN=1 BSNG_LIB_DIR="${BSNG_ROOT}/lib" \
		bash -c '
			set -Eeuo pipefail
			lib=$1 bin=$2 conf=$3
			BSNG_LIB_DIR=${lib}
			for m in util core ui config snapshot dest repo tui-i18n; do source "${lib}/${m}.sh"; done
			source "${lib}/cmd_tui.sh"
			BSNG_CONFIG_FILE="${conf}" ctx_load
			TUI_BIN=${bin} TUI_ARGS=(--config "${conf}") TUI_CONF=${conf}
			CFG[TUI_LANGUAGE]=en
			_tui_icons
			tui_i18n_init
			_tui_archive_test
		' _ "${BSNG_ROOT}/lib" "${BSNG_BIN}" "${CONF}"
	assert_eq "0" "${RC}" "le parcours Tester (chiffrée) aboutit — ${OUTPUT}"
	assert_contains "archive --test" "${OUTPUT}" "la commande affichée est archive --test"
	assert_contains "--key" "${OUTPUT}" "la clé est transmise à archive --test"
	assert_exists "${cache}/testbsng/${data_id}/data/alice/notes.txt" \
		"le test depuis la TUI a bien décompressé l'archive chiffrée"
fi

ok "archives : list archives, archive --test (clé si chiffré), sous-menu TUI afficher/créer/tester"
