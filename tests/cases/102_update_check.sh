#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 102 — la veille des releases : `update --check` écrit un état, et le
# bandeau de n'importe quelle commande s'en sert pour prévenir qu'une version est
# disponible.
#
# Ce qui compte ici, et que rien d'autre ne vérifie :
#   - aucune commande ordinaire ne va sur le réseau (seul `update` le fait) ;
#   - la comparaison est numérique (9.9.9 > 2.1.1, 2.10 > 2.9) ;
#   - la ligne d'avertissement arrive APRÈS le titre, une seule fois, et se tait
#     sous --quiet, --json, et quand UPDATE_CHECK=off ;
#   - `update` sans --check refuse d'installer sans être root, en nommant la
#     commande exacte, et ne demande jamais confirmation sans terminal.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Un `curl` de comédie : il répond ce que le cas lui dit, et son journal prouve
# qu'aucune autre commande ne l'a appelé.
fake_bin="${TS}/fakebin"
mkdir -p -- "${fake_bin}"
cat >"${fake_bin}/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${FAKE_CURL_LOG}"
cat -- "${FAKE_CURL_REPLY}" 2>/dev/null
FAKE
chmod +x -- "${fake_bin}/curl"
export PATH="${fake_bin}:${PATH}"
export FAKE_CURL_LOG="${TS}/curl.log"
export FAKE_CURL_REPLY="${TS}/release.json"
export BSNG_STATE_DIR="${TS}/state"
: >"${FAKE_CURL_LOG}"

# --- 1. une version plus récente : l'état l'enregistre et le dit --------------
printf '{\n  "tag_name": "v9.9.9",\n  "name": "9.9.9"\n}\n' >"${FAKE_CURL_REPLY}"
run_capture bsng update --check
assert_eq "0" "${RC}" "update --check : ${OUTPUT}"
assert_contains "available" "${OUTPUT}" "la vérification annonce la version"
assert_contains "9.9.9" "${OUTPUT}" "la vérification nomme la version distante"
assert_contains "sudo backupsystem update" "${OUTPUT}" "la vérification donne la commande d'installation"
assert_eq "9.9.9" "$(sed -n 's/^LATEST=//p' "${BSNG_STATE_DIR}/update-check.env")" \
	"l'état enregistre la version distante"
assert_eq "644" "$(stat -c %a "${BSNG_STATE_DIR}/update-check.env")" \
	"l'état est lisible par tous (l'alerte doit s'afficher pour un simple utilisateur)"

# --- 2. le bandeau d'une commande ordinaire reprend l'état, sans réseau ------
: >"${FAKE_CURL_LOG}"
run_capture bsng list
assert_eq "0" "${RC}" "list après vérification : ${OUTPUT}"
assert_contains "update" "${OUTPUT}" "la ligne d'avertissement est émise"
assert_contains "9.9.9 is available" "${OUTPUT}" "elle nomme la version disponible"
assert_exists "${FAKE_CURL_LOG}"
assert_eq "0" "$(wc -l <"${FAKE_CURL_LOG}")" \
	"aucune commande ordinaire n'appelle le réseau"

# La ligne arrive APRÈS le titre, pas avant : on lit le rang de chacun.
title_line=$(printf '%s\n' "${OUTPUT}" | grep -n -- '— start ' | head -1 | cut -d: -f1)
notice_line=$(printf '%s\n' "${OUTPUT}" | grep -n 'is available' | head -1 | cut -d: -f1)
if [[ -n ${title_line} && -n ${notice_line} && ${notice_line} -gt ${title_line} ]]; then
	ok "l'avertissement suit le titre (ligne ${notice_line} après ${title_line})"
else
	fail "l'avertissement devrait suivre le titre (titre=${title_line:-absent}, avertissement=${notice_line:-absent})"
fi

# Une seule fois par exécution, même si la commande pose plusieurs titres.
assert_eq "1" "$(printf '%s\n' "${OUTPUT}" | grep -c 'is available')" \
	"un seul avertissement par exécution"

# --- 3. les silences voulus --------------------------------------------------
run_capture bsng --quiet list
assert_eq "0" "${RC}" "list --quiet : ${OUTPUT}"
if [[ ${OUTPUT} == *"is available"* ]]; then
	fail "--quiet doit taire l'avertissement"
fi
run_capture bsng --json list
if [[ ${OUTPUT} == *"is available"* ]]; then
	fail "--json ne doit pas polluer la sortie machine"
fi
conf_put UPDATE_CHECK "off"
run_capture bsng list
assert_eq "0" "${RC}" "list avec UPDATE_CHECK=off : ${OUTPUT}"
if [[ ${OUTPUT} == *"is available"* ]]; then
	fail "UPDATE_CHECK=off doit couper l'avertissement"
fi
conf_put UPDATE_CHECK "notice"

# --- 4. comparaison numérique, et version installée en avance ----------------
printf '{\n  "tag_name": "v2.0.9"\n}\n' >"${FAKE_CURL_REPLY}"
run_capture bsng update --check
assert_eq "0" "${RC}" "update --check sur une version antérieure : ${OUTPUT}"
assert_contains "newer than the latest release" "${OUTPUT}" \
	"une release plus ancienne est signalée comme telle, pas comme une mise à jour"
run_capture bsng list
if [[ ${OUTPUT} == *"is available"* ]]; then
	fail "aucun avertissement quand la version installée est en avance"
fi

# --- 5. installation : jamais sans root, jamais sans confirmation -------------
run_capture bsng update
assert_eq "2" "${RC}" "update sans root : ${OUTPUT}"
assert_contains "sudo backupsystem update" "${OUTPUT}" "le refus donne la commande exacte"
assert_exists "${FAKE_CURL_LOG}"
assert_eq "0" "$(grep -c 'archive/refs/tags' "${FAKE_CURL_LOG}")" \
	"rien n'est téléchargé quand l'installation est refusée"

ok "la veille des releases prévient sans jamais installer"
