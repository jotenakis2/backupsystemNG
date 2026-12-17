#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : la liste des archives que la TUI propose d'envoyer (`push`).
#
# Elle vient de `list archives --json` — la même source que « Afficher » et que
# le choix de « Tester ». Un `find` sur `*.tar.zst` oubliait les archives
# chiffrées (`.tar.zst.age`), que `push` accepte pourtant : le menu ne proposait
# jamais ce qu'on venait de chiffrer.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Faux binaire : il journalise ses arguments et répond au seul appel qui nous
# intéresse, `list archives --json`, par une archive en clair ET une chiffrée.
fake=${TS}/fakebin
mkdir -p -- "${fake}"
cli_log=${TS}/cli.log
: >"${cli_log}"
cat >"${fake}/tui-bin" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${TUI_ARGV_LOG}"
case " $* " in
*" list archives "*)
	printf '%s\n' '{"directory":"/srv/out","archives":[{"name":"hote-system-2026-01-02.tar.zst.age","size_bytes":1,"mtime":2,"encrypted":true},{"name":"hote-data-2026-01-01.tar.zst","size_bytes":1,"mtime":1,"encrypted":false}]}'
	;;
esac
exit 0
FAKE
chmod +x -- "${fake}/tui-bin"

gum_log=${TS}/gum.log
: >"${gum_log}"
cat >"${fake}/gum" <<'FAKE'
#!/bin/sh
case ${1:-} in
choose)
	shift
	for a in "$@"; do printf '%s\n' "$a" >>"${GUM_LOG:-/dev/null}"; done
	for a in "$@"; do
		case $a in *"${CHOIX}"*) printf '%s\n' "$a"; exit 0 ;; esac
	done
	exit 1
	;;
input) printf '%s\n' "${GUM_INPUT:-remote:}" ;;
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

run_capture env PATH="${fake}:${PATH}" GUM_LOG="${gum_log}" TUI_ARGV_LOG="${cli_log}" \
	GUM_INPUT="monremote:" CHOIX=".tar.zst.age" BSNG_TUI_PLAIN=1 BSNG_LIB_DIR="${BSNG_ROOT}/lib" \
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
		_tui_push
	' _ "${BSNG_ROOT}/lib" "${fake}/tui-bin" "${CONF}"
assert_eq "0" "${RC}" "le parcours push aboutit — ${OUTPUT}"

# Les deux archives sont proposées : la chiffrée n'est plus écartée du menu.
menu=$(cat -- "${gum_log}")
assert_contains "hote-system-2026-01-02.tar.zst.age" "${menu}" "l'archive chiffrée est proposée"
assert_contains "hote-data-2026-01-01.tar.zst" "${menu}" "l'archive en clair reste proposée"

# La liste est demandée à `list archives`, pas recomposée par un `find`.
calls=$(cat -- "${cli_log}")
assert_contains "list archives" "${calls}" "la liste vient de la commande list archives"

# Le choix porté sur l'archive chiffrée part telle quelle à `push --archive`.
assert_contains "push --archive " "${calls}" "la commande push est lancée"
assert_contains "hote-system-2026-01-02.tar.zst.age" "${calls}" "l'archive chiffrée choisie est envoyée"

ok "push en TUI propose aussi les archives chiffrées (.age)"
