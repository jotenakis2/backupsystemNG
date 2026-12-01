#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck disable=SC2310 # prédicats testés dans une condition : set -e n'a pas de prise sur leurs corps
# shellcheck source=../lib.sh
# shellcheck disable=SC2016 # les extraits sont écrits dans un fichier pour être lus
#                          # plus tard : « ${lib} » doit rester littéral ici.
#
# Cas : les primitives du dépôt, dans les deux moteurs.
#
# Le point à verrouiller : une primitive doit se comporter à l'identique que le
# dépôt soit un chemin local ou un serveur joint par ssh. C'est ce qui permettra
# plus tard de n'avoir AUCUN point de montage en transport ssh — une primitive
# qui ne fonctionnerait qu'en local ramènerait le montage en douce.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Racine « serveur » : ici la même arborescence, atteinte par un faux ssh qui
# exécute la commande sur place (comme le ferait un serveur pour son propre
# disque). Le code, lui, ne voit qu'un hôte et un chemin distants.
bin=${TS}/bin
mkdir -p -- "${bin}"
cat >"${bin}/ssh" <<'FAKE'
#!/bin/sh
# POSIX strict : /bin/sh est dash sur Debian/Ubuntu.
while [ $# -gt 0 ]; do
	case $1 in
	-o | -i) shift 2 ;;
	-*) shift ;;
	*) break ;;
	esac
done
host=$1
shift
[ "${1:-}" = "--" ] && shift
cmd="$*"
cmd=${cmd#sudo }
exec sh -c "$cmd"
FAKE
chmod +x -- "${bin}/ssh"

# Exécute un extrait de code avec les modules chargés, dans un mode donné.
# Le code passe par un fichier : évite l'empilement de guillemets d'un « bash -c »
# construit à la volée, qui casse dès qu'un extrait contient des quotes.
# $1 = local|ssh, $2 = code à évaluer
dans_le_depot() {
	local mode=$1 code=$2 extrait=${TS}/extrait.sh
	{
		printf 'set -Eeuo pipefail\n'
		printf 'lib=%q\n' "${BSNG_ROOT}/lib"
		printf 'source "${lib}/util.sh"\n'
		printf 'source "${lib}/ui.sh"\n'
		printf 'source "${lib}/core.sh"\n'
		printf 'source "${lib}/dest.sh"\n'
		printf 'source "${lib}/repo.sh"\n'
		printf 'declare -A CFG=()\n'
		printf 'CFG[DEST_TRANSPORT]=%s\n' "${mode}"
		printf 'CFG[SSH_HOST]=fauxhote\n'
		printf 'CFG[SSH_OPTS]=""\n'
		printf 'CFG[SSH_PATH]=%q\n' "${DEPOT}"
		printf 'CFG[SSH_RSYNC_PATH]="sudo rsync"\n'
		printf 'CFG[LOG_GROUP]=""\n'
		printf 'DEST_RAW=%q\n' "${DEPOT}"
		printf 'DEST_META=%q\n' "${DEPOT}/.backupsystem"
		printf 'DEST_REPO=%q\n' "${DEPOT}/hote"
		printf 'SNAP_ROOT=%q\n' "${DEPOT}/hote/snapshots"
		printf 'LOG_DIR=%q\n' "${DEPOT}/.backupsystem/logs"
		printf '%s\n' "${code}"
	} >"${extrait}"
	PATH="${bin}:${PATH}" bash "${extrait}"
}

export DEPOT=${TS}/depot
mkdir -p -- "${DEPOT}/hote/snapshots/system/2026-01-01T00-00-00+0100" \
	"${DEPOT}/hote/snapshots/system/2026-01-02T00-00-00+0100" \
	"${DEPOT}/hote/snapshots/system/incomplet"
printf 'id=1\n' >"${DEPOT}/hote/snapshots/system/2026-01-01T00-00-00+0100/manifest.env"
printf 'id=2\n' >"${DEPOT}/hote/snapshots/system/2026-01-02T00-00-00+0100/manifest.env"
printf 'pay\n' >"${TS}/payload"

for mode in local ssh; do
	rm -f -- "${DEPOT}/hote/snapshots/system/latest" # le mode précédent a pu en laisser un
	# --- listing : seuls les snapshots avec manifeste ---------------------
	out=$(dans_le_depot "${mode}" 'repo_list_snapshots | tr "\n" " "')
	assert_eq "2026-01-01T00-00-00+0100 2026-01-02T00-00-00+0100 " "${out}" \
		"${mode} : seuls les snapshots complets sont listés"

	# --- existence --------------------------------------------------------
	dans_le_depot "${mode}" 'repo_dir_exists snapshots/system/2026-01-01T00-00-00+0100' ||
		fail "${mode} : un dossier de snapshot doit exister"
	if dans_le_depot "${mode}" 'repo_dir_exists snapshots/system/inexistant'; then
		fail "${mode} : un dossier absent ne doit pas exister"
	fi

	# --- dépôt / récupération d'un petit fichier --------------------------
	out=$(dans_le_depot "${mode}" 'repo_cat snapshots/system/2026-01-02T00-00-00+0100/manifest.env')
	assert_eq "id=2" "${out}" "${mode} : lecture d'un manifeste"

	# --- écriture ---------------------------------------------------------
	dans_le_depot "${mode}" "repo_put ${TS}/payload hote-test/fichier 600" ||
		fail "${mode} : dépôt d'un fichier"
	assert_eq "pay" "$(cat -- "${DEPOT}/hote/hote-test/fichier")" "${mode} : fichier arrivé à destination"
	assert_eq "600" "$(stat -c %a -- "${DEPOT}/hote/hote-test/fichier")" "${mode} : mode appliqué"

	# --- listing d'un dossier : type et nom ------------------------------
	out=$(dans_le_depot "${mode}" 'repo_list hote-test')
	assert_eq "$(printf 'f\tfichier')" "${out}" "${mode} : listing typé d'un dossier"

	# --- lecture d'un fichier absent : échec, pas silence ----------------
	if dans_le_depot "${mode}" 'repo_cat snapshots/system/inexistant/manifest.env'; then
		fail "${mode} : repo_cat doit échouer sur un fichier absent"
	fi

	# --- lien « latest » : raccourci local, absent côté serveur ----------
	dans_le_depot "${mode}" 'repo_set_latest 2026-01-02T00-00-00+0100' ||
		fail "${mode} : écriture de latest"
	if [[ ${mode} == local ]]; then
		assert_eq "2026-01-02T00-00-00+0100" "$(dans_le_depot local 'repo_get_latest')" \
			"local : latest se lit"
	elif [[ -L ${DEPOT}/hote/snapshots/system/latest ]]; then
		fail "ssh : latest ne doit pas créer de lien (personne ne peut le lire sans montage)"
	fi
	done

# --- un lien « latest » mort ne doit pas être cru -------------------------
# « readlink -f » résout aussi un lien mort et sort 0 : sans vérification de la
# cible, on rendrait l'identifiant d'un snapshot disparu.
ln -sfn -- "snapshots/2026-01-01T00-00-00+0100" "${DEPOT}/hote/latest"
rm -rf -- "${DEPOT}/hote/snapshots/system/2026-01-01T00-00-00+0100"
if dans_le_depot local 'repo_get_latest'; then
	fail "local : un lien mort ne doit pas désigner un snapshot"
fi

# --- serveur injoignable : erreur, jamais « dépôt vide » -----------------
# Un dépôt vu vide par erreur de réseau ferait écrire un run par-dessus un
# dépôt qu'il n'a pas lu. Le cas est simulé par un ssh qui échoue comme ssh.
cat >"${bin}/ssh" <<'FAKE'
#!/bin/sh
exit 255
FAKE
chmod +x -- "${bin}/ssh"
set +e
sortie=$(dans_le_depot ssh 'repo_list_snapshots' 2>&1)
rc=$?
set -e
[[ ${rc} != 0 ]] || fail "ssh injoignable : le listing doit échouer, pas rendre une liste vide"
case ${sortie} in
*"unreachable"*) : ;;
*) fail "ssh injoignable : la cause doit être nommée (obtenu : ${sortie})" ;;
esac

exit 0
