#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 129 — « local » ne veut pas dire « sur le disque système ».
#
# `init` recopiait le transport dans un champ `kind` de l'identité, et `doctor`
# s'en servait pour annoncer « backup on the same filesystem as / ». Une
# destination sur un second disque, simplement déclarée `DEST_TRANSPORT=local`
# (ce qui ne veut dire que « je n'exige pas de volume monté »), recevait donc un
# avertissement faux — alors que la ligne `filesystem` juste au-dessus, elle,
# comparait les UUID et disait vrai.
#
# La relation au disque système se mesure maintenant sur les systèmes de
# fichiers réels. Ce cas l'éprouve des deux côtés : disque distinct → aucune
# alerte, même disque → l'alerte reste.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# --- 1. la destination est sur un autre disque ------------------------------
# On ne peut pas monter un disque dans le bac à sable : un faux findmnt décrit
# /space sur /dev/sdb1 pour la destination, et laisse la racine au vrai outil.
stub="${TS}/fsstub"
mkdir -p -- "${stub}"
cat >"${stub}/findmnt" <<'F'
#!/usr/bin/env bash
# Ne décrit que le chemin du cas ; tout le reste va au vrai findmnt.
orig=("$@")
field="" target=""
while (($#)); do
	case $1 in
	-o) field=$2 ; shift 2 ;;
	-T | --target) target=$2 ; shift 2 ;;
	*) shift ;;
	esac
done
if [[ -n ${target} && -n ${FAKE_DEST_PREFIX:-} ]]; then
	if [[ ${target} == "${FAKE_DEST_PREFIX}" || ${target} == "${FAKE_DEST_PREFIX}"/* ]]; then
		case ${field} in
		TARGET) printf '/space\n' ;;
		UUID) printf 'SECOND-DISK-UUID\n' ;;
		SOURCE) printf '/dev/sdb1\n' ;;
		FSTYPE) printf 'ext4\n' ;;
		*) printf '\n' ;;
		esac
		exit 0
	fi
fi
exec /usr/bin/findmnt "${orig[@]}"
F
chmod +x -- "${stub}/findmnt"

export FAKE_DEST_PREFIX=${DEST}
chemin=${PATH}
PATH="${stub}:${PATH}"
export PATH

# Le bac à sable a déjà enregistré l'identité du disque de test. On la refait
# sous le faux findmnt : sinon `init` refuserait le changement de système de
# fichiers — ce refus est une autre garantie, éprouvée ailleurs, et il
# empêcherait ici de simuler la situation qu'on veut décrire.
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
run_capture bsng --no-color init
assert_eq "0" "${RC}" "init avec la destination sur un autre disque : ${OUTPUT}"

# doctor sort en 4 pour d'autres raisons dans le bac à sable (btrfs illisible
# sans root, espace libre) : ce cas n'éprouve que la ligne de disque.
run_capture bsng --no-color doctor
assert_contains "own filesystem" "${OUTPUT}" "le disque distinct est nommé"
assert_contains "/dev/sdb1" "${OUTPUT}" "le périphérique réel est cité"
if [[ ${OUTPUT} == *"same filesystem as /"* ]]; then
	# shellcheck disable=SC2086
	PATH=${chemin}
	export PATH
	fail "alerte « même système de fichiers que / » alors que la destination est sur /dev/sdb1"
fi
ok "disque distinct : aucune alerte de disque système"

# --- 2. la destination est réellement sur la racine ------------------------
# Même bac à sable, mais sans le faux findmnt : ${DEST} est bien sur le système
# de fichiers qui porte /. L'alerte doit revenir — sinon le correctif
# n'aurait fait que supprimer un contrôle.
PATH=${chemin}
export PATH
unset FAKE_DEST_PREFIX
run_capture bsng --no-color doctor
assert_contains "on the same filesystem as /" "${OUTPUT}" "même disque : l'alerte reste"

exit 0
