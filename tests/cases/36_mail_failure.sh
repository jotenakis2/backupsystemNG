#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : courriel d'échec, changement de destination, désinstallation complète.
#
# Trois manques de l'audit du 20/11 : une sauvegarde ratée ne prévenait
# personne (le minuteur n'écrit nulle part), `init --destination` déplaçait un
# dépôt existant sans un mot, et `make uninstall` laissait `bsng-mail` derrière
# lui.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. un échec de sauvegarde envoie une alerte ------------------------
# Faux MTA : il note ses arguments, puis rend le code demandé.
mkdir -p -- "${TS}/bin"
cat >"${TS}/bin/faux-mta" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${MAIL_TRACE}"
cat >/dev/null
exit 0
EOF
chmod +x -- "${TS}/bin/faux-mta"

MAIL_TRACE="${TS}/mta.trace"
export MAIL_TRACE
bsng config set EMAIL "alerte@example.invalid" >/dev/null
bsng config set MAIL_COMMAND "${TS}/bin/faux-mta" >/dev/null
# espace libre dérisoire : le préflight refuse, donc le run échoue avant rsync
bsng config set MIN_FREE "9999T" >/dev/null

set +e
run_capture bsng backup --only system
set -e
[[ ${RC} != 0 ]] || fail "le run aurait dû échouer (MIN_FREE 9999T) : ${OUTPUT}"
assert_exists "${TS}/mta.trace"
if ! grep -q 'FAILED' "${TS}/mta.trace"; then
	fail "l'alerte d'échec doit porter « ÉCHEC » dans le sujet : $(cat "${TS}/mta.trace")"
fi
grep -q 'alerte@example.invalid' "${TS}/mta.trace" ||
	fail "destinataire absent de l'alerte : $(cat "${TS}/mta.trace")"

# et un run réussi n'envoie PAS d'alerte d'échec
: >"${TS}/mta.trace"
bsng config set MIN_FREE "1M" >/dev/null
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup réussi : ${OUTPUT}"
if grep -q 'FAILED' "${TS}/mta.trace" 2>/dev/null; then
	fail "aucune alerte d'échec ne doit partir sur un run réussi"
fi

# --- 2. changer la destination demande un accord ------------------------
sandbox_init
old_dest=${DEST}
mkdir -p -- "${TS}/autre-dest"
# non interactif sans --yes : refus, et la configuration ne bouge pas
set +e
run_capture bsng init --destination "${TS}/autre-dest"
set -e
[[ ${RC} != 0 ]] || fail "init --destination sur un dépôt existant aurait dû demander confirmation"
grep -q "DESTINATION=\"${old_dest}\"" "${CONF}" ||
	fail "la destination a changé malgré le refus : $(grep DESTINATION= "${CONF}")"
# avec --yes : accepté
run_capture bsng --yes init --destination "${TS}/autre-dest"
assert_eq "0" "${RC}" "init --destination --yes : ${OUTPUT}"
grep -q "DESTINATION=\"${TS}/autre-dest\"" "${CONF}" ||
	fail "la destination n'a pas été changée : $(grep DESTINATION= "${CONF}")"

# --- 3. make uninstall retire aussi bsng-mail --------------------------
if [[ -f ${BSNG_ROOT}/Makefile ]]; then
	plan=$(make -s -C "${BSNG_ROOT}" -n uninstall DESTDIR="${TS}/pkg" 2>/dev/null) ||
		fail "make -n uninstall a échoué"
	case ${plan} in
	*bsng-mail*) : ;;
	*) fail "make uninstall ne retire pas bsng-mail : ${plan}" ;;
	esac
fi

exit 0
