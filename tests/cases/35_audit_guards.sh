#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : garde-fous issus de l'audit du 20/11.
#
# Quatre défauts qui n'étaient couverts par aucun cas : `delete config` vidait
# un répertoire arbitraire, `--quiet` laissait passer des lignes, `doctor`
# mourait sur une configuration invalide au lieu de la diagnostiquer, et
# `config set` acceptait des valeurs que la validation refusera ensuite.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Les substitutions de commande héritent du set -e : un `flags_for` qui
# s'interromrait à mi-chemin ne peut plus rendre une sortie partielle qu'on
# comparerait à la valeur attendue.
shopt -s inherit_errexit

sandbox_init

# --- 1. delete config ne touche qu'à nos fichiers ------------------------
printf 'à moi\n' >"${CFG_DIR}/notes-perso.txt"
mkdir -p -- "${CFG_DIR}/mes-scripts"
run_capture bsng --yes delete config
assert_eq "0" "${RC}" "delete config : ${OUTPUT}"
assert_exists "${CFG_DIR}/notes-perso.txt"
assert_exists "${CFG_DIR}/mes-scripts"
assert_missing "${CFG_DIR}/backupsystemNG.conf"

# --- 2. delete config refuse un répertoire système -----------------------
# --config /etc/x.conf => le répertoire visé est /etc : refus AVANT toute
# écriture. --dry-run suffit à l'exercer (le garde-fou précède la simulation),
# donc pas besoin d'être root malgré le require_root de la commande.
run_capture bsng --dry-run --config /etc/backupsystemNG.conf delete config
assert_eq "2" "${RC}" "répertoire système : ${OUTPUT}"
case ${OUTPUT} in
*"system directory"*) : ;;
*) fail "le refus doit être explicite : ${OUTPUT}" ;;
esac
# et un répertoire ordinaire, hors chemins système, reste permis
mkdir -p -- "${TS}/etc-like"
printf 'X=1\n' >"${TS}/etc-like/backupsystemNG.conf"
mkdir -p -- "${TS}/etc-like/backupsystemNG.conf.d"
run_capture bash -c "
	printf 'y\n' | '${BSNG_BIN}' --no-color --dry-run --config '${TS}/etc-like/backupsystemNG.conf' delete config 2>&1
"
assert_exists "${TS}/etc-like/backupsystemNG.conf.d"

# --- 2b. --part et --only ne s'échangent pas d'une commande à l'autre ------
# Une option acceptée puis ignorée fait croire à un filtre appliqué : mesuré,
# `backup --part system` a écrit les DEUX arbres.
run_capture bsng backup --part system --dry-run
assert_eq "2" "${RC}" "backup --part => erreur d'usage"
assert_contains "--only system|data" "${OUTPUT}" "le remède est nommé"
run_capture bsng prune --part data
assert_eq "2" "${RC}" "prune --part => erreur d'usage"
run_capture bsng verify --only system
assert_eq "2" "${RC}" "verify --only => erreur d'usage"
assert_contains "--part system|data" "${OUTPUT}" "le remède est nommé (lecture)"

# --- 3. --quiet tient sa promesse ---------------------------------------
sandbox_init
# --quiet ne dit plus RIEN : il ne dit que la conclusion, une ligne par arbre
# ou par run. Une sortie vide rendait « a tourné » indistinguable de « mort »
# dans journalctl, qui est justement le lecteur des runs minutés.
out=$(bsng --quiet prune --dry-run 2>/dev/null) || true
assert_contains "backupsystemNG: prune (" "${out}" "prune --dry-run --quiet conclut"
assert_contains "transport local" "${out}" "la conclusion nomme le transport"
assert_contains "destination ${DEST}" "${out}" "la conclusion nomme la destination"
assert_contains "config: ${CONF}" "${out}" "la conclusion nomme le fichier de configuration"
out=$(bsng --quiet backup --dry-run --only system 2>/dev/null) || true
assert_contains "backupsystemNG: backup " "${out}" "backup --dry-run --quiet conclut"
assert_contains "transport local" "${out}" "la conclusion nomme le transport"
assert_contains "destination ${DEST}" "${out}" "la conclusion nomme la destination"
assert_contains "config: ${CONF}" "${out}" "la conclusion nomme le fichier de configuration"
brut=$(bsng --quiet backup --dry-run --only system 2>/dev/null) || true
stray=$(printf '%s\n' "${brut}" | grep -vc '^backupsystemNG: ' || true)
assert_eq "0" "${stray}" "aucune autre ligne que la conclusion sous --quiet"

# --- 4. config set refuse une valeur que la validation rejettera --------
run_capture bsng config set NICENESS 99
[[ ${RC} != 0 ]] || fail "config set NICENESS=99 aurait dû être refusé"
run_capture bsng config set DESTINATION /
[[ ${RC} != 0 ]] || fail "config set DESTINATION=/ aurait dû être refusé"
run_capture bsng config set NICENESS 10
assert_eq "0" "${RC}" "config set NICENESS=10 accepté : ${OUTPUT}"

# --- 5. --snapshot accepte un préfixe, refuse une sortie du dépôt -------
sandbox_init
mk_snap() {
	mkdir -p -- "${SYSSNAPS}/$1/system" "${DATASNAPS}/$1/data" "${SYSSNAPS}/$1/meta"
	printf 'SCHEMA=%s\nSTARTED_UTC=%s\nSTATUS=success\nPARTS=system\n' "${BSNG_TEST_SCHEMA:-3}" "$2" >"${SYSSNAPS}/$1/manifest.env"
}
mk_snap 2026-03-20T02-00-00Z 2026-03-20T02:00:00Z
run_capture bsng list files --snapshot 2026-03-20T02 --part system
assert_eq "0" "${RC}" "préfixe d'identifiant accepté : ${OUTPUT}"
run_capture bsng list files --snapshot ../..
assert_eq "2" "${RC}" "référence hors dépôt refusée : ${OUTPUT}"

# --- 6. après un run, latest désigne un dossier qui existe --------------
sandbox_init
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup complet : ${OUTPUT}"
assert_exists "${SYSSNAPS}/latest"
[[ -d $(readlink -f -- "${SYSSNAPS}/latest") ]] ||
	fail "latest ne résout pas vers un dossier : $(readlink -f -- "${SYSSNAPS}/latest")"

# --- 7. _restore_flags lit la monture de la CIBLE -----------------------
# Un faux « findmnt » et un faux « stat » suffisent : la fonction n'appelle
# rien d'autre. Le cas vfat est le plus parlant (aucune ACL possible).
mkdir -p -- "${TS}/shim"
cat >"${TS}/shim/stat" <<'EOF'
#!/bin/sh
# stat -f -c %T -- <chemin> : on ment sur le type de système de fichiers
printf '%s\n' "${FAKE_FS}"
EOF
cat >"${TS}/shim/findmnt" <<'EOF'
#!/bin/sh
# findmnt -n -o OPTIONS -T <chemin>
printf 'rw,relatime,vers=%s,addr=1.2.3.4\n' "${FAKE_VERS}"
EOF
chmod +x -- "${TS}/shim/stat" "${TS}/shim/findmnt"

flags_for() {
	PATH="${TS}/shim:${PATH}" FAKE_FS="$1" FAKE_VERS="$2" bash -c '
		source "$1/lib/util.sh"
		source "$1/lib/cmd_restore.sh"
		_restore_flags /tmp
	' _ "${BSNG_ROOT}"
}

assert_eq "-aH" "$(flags_for vfat '')" "cible vfat : ni ACL ni xattrs"
assert_eq "-aH" "$(flags_for nfs4 4.1)" "cible NFS 4.1 : xattrs nommés refusés"
assert_eq "-aHX" "$(flags_for nfs4 4.2)" "cible NFS 4.2 : xattrs conservés"
assert_eq "-aHAX" "$(flags_for ext4 '')" "cible locale : tout conservé"
# et pour de vrai sur ce système de fichiers
assert_eq "-aHAX" "$(bash -c 'source "$1/lib/util.sh"; source "$1/lib/cmd_restore.sh"; _restore_flags "$2"' _ "${BSNG_ROOT}" "${TS}")" \
	"disque local réel"

# --- 5. doctor diagnostique une configuration invalide ------------------
# (NICENESS=99 écrit directement : config set refuse désormais)
KEY=NICENESS VAL=99 awk '
	BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"] }
	$0 ~ "^[[:space:]]*" k "=" { printf "%s=\"%s\"\n", k, v; next }
	{ print }
' "${CONF}" >"${CONF}.tmp" && mv -f -- "${CONF}.tmp" "${CONF}"
set +e
run_capture bsng doctor
set -e
[[ ${RC} != 3 ]] || fail "doctor ne doit pas s'arrêter en code 3 sur une configuration invalide"
# Le verdict vit dans la COLONNE DES VALEURS (« configuration   invalid (…) ») :
# « configuration invalid » n'existe plus dans l'étiquette.
case ${OUTPUT} in
*"invalid (run 'backupsystem config check')"*) : ;;
*) fail "doctor devrait signaler la configuration invalide : ${OUTPUT}" ;;
esac

exit 0
