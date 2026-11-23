#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : le relevé des outils est fait PAR COMPTE, explicitement.
#
# Constaté : le relevé héritait de l'environnement du run. `mise` remonte les
# parents du répertoire courant pour trouver `.config/mise/config.toml` ; lancé
# depuis le home de l'utilisateur, il listait ses outils, et depuis un timer
# (CWD=/) il n'en listait aucun. Même chose pour npm/cargo/rustup/pipx/pip, qui
# dépendent de HOME.
#
# Ici, deux comptes simulés (alice, bob) et root ; le faux runuser exécute la
# commande demandée, et les faux outils impriment un marqueur tiré de $HOME.
# Chaque compte doit produire SES fichiers, et le fichier sans suffixe (ancien
# nom) ne doit plus exister.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

mkdir -p -- "${TS}/fakebin" "${TS}/home-root" "${TS}/home-alice" "${TS}/home-bob"

# shellcheck source=../../lib/cmd_backup.sh
source "${BSNG_ROOT}/lib/cmd_backup.sh" 2>/dev/null || true

# Deux comptes de connexion, et un home pour chacun (getent ne les connaît pas).
system_users() { printf 'alice\nbob\n'; }
_user_home() { printf '%s\n' "${TS}/home-$1"; }

# Faux runuser : retire « -u compte -- », exécute le reste.
cat >"${TS}/fakebin/runuser" <<'EOS'
#!/usr/bin/env bash
while (($#)); do
	case $1 in
	-u) shift 2 ;;
	--) shift; break ;;
	*) break ;;
	esac
done
exec "$@"
EOS

# Faux outils : un marqueur par home, pour prouver que le compte a bien changé.
cat >"${TS}/fakebin/mise" <<'EOS'
#!/usr/bin/env bash
home=${HOME##*/}
[[ ${1:-} == ls ]] && printf '%s 1.0\n' "${home}"
exit 0
EOS
cat >"${TS}/fakebin/npm" <<'EOS'
#!/usr/bin/env bash
home=${HOME##*/}
[[ ${1:-} == ls ]] && printf '/usr/lib\n└── %s@1.0\n' "${home}"
exit 0
EOS
chmod +x -- "${TS}/fakebin/runuser" "${TS}/fakebin/mise" "${TS}/fakebin/npm"

# Faux zsh : il répond comme si les fichiers rc avaient été chargés.
cat >"${TS}/fakebin/zsh" <<'EOS'
#!/usr/bin/env bash
printf 'BSNG_PATH=%s\n' "${HOME}/bin:/usr/bin"
printf 'BSNG_ZDOTDIR=%s\n' "${HOME}/.config/zsh"
printf 'BSNG_FPATH\n'
printf '%s/completions\n' "${HOME}"
exit 0
EOS
chmod +x -- "${TS}/fakebin/runuser" "${TS}/fakebin/mise" "${TS}/fakebin/npm" "${TS}/fakebin/zsh"

out=$(PATH="${TS}/fakebin:${PATH}" bash -c '
	set -euo pipefail
	source "$1/util.sh"; source "$1/ui.sh"; source "$1/core.sh"
	source "$1/cmd_backup.sh"
	root_dir=$2
	# Les relevés de métadonnées ne s affichent qu en --verbose (sinon ils ne
	# vont qu au journal) : ce cas vérifie leur LIBELLÉ, donc il se place dans
	# les conditions où ils sont écrits à l écran.
	OPT_VERBOSE=1
	system_users() { printf "alice\nbob\n"; }
	_user_home() { printf "%s\n" "${root_dir}/home-$1"; }
	_backup_packages_tools "${root_dir}/meta"
	_backup_shell_env "${root_dir}/meta"
' _ "${BSNG_ROOT}/lib" "${TS}" 2>&1)

# --- un fichier par compte, avec SON contenu ------------------------------
# Le marqueur vient du basename du HOME : « home-alice » pour le compte alice.
for user in root alice bob; do
	list="${TS}/meta/packages/mise-${user}.list"
	assert_exists "${list}"
	assert_contains "mise install home-${user}@1.0" "$(cat -- "${list}")" "outil du compte ${user}"
	npm_list="${TS}/meta/packages/npm-${user}.list"
	assert_exists "${npm_list}"
	assert_contains "npm install -g home-${user}@1.0" "$(cat -- "${npm_list}")" "npm du compte ${user}"
done

# --- l'ancien nom, sans compte, n'existe plus ----------------------------
assert_missing "${TS}/meta/packages/mise.list"
assert_missing "${TS}/meta/packages/npm.list"

# --- la ligne de sortie nomme le compte ----------------------------------
assert_contains "mise tools (alice)" "${out}" "ligne mise du compte"
assert_contains "npm packages (bob)" "${out}" "ligne npm du compte"

# --- l'index renvoie aux fichiers par compte -----------------------------
assert_contains "mise-root.list" "$(cat -- "${TS}/meta/packages/README")" "index des relevés par compte"

# --- environnement de connexion : PATH et fpath par compte ----------------
for user in root alice bob; do
	env_file="${TS}/meta/shell/${user}.env"
	assert_exists "${env_file}"
	assert_contains "PATH='${TS}/home-${user}/bin:/usr/bin'" "$(cat -- "${env_file}")" \
		"PATH du compte ${user}"
	assert_contains "${TS}/home-${user}/completions" "$(cat -- "${env_file}")" \
		"fpath du compte ${user}"
	assert_contains "ZDOTDIR (read at zsh startup): ${TS}/home-${user}/.config/zsh" \
		"$(cat -- "${env_file}")" "ZDOTDIR du compte ${user}"
done
assert_contains "environment (alice)" "${out}" "ligne d'environnement du compte"

printf 'relevé par compte : ok\n'
