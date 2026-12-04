#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 132 — autofs : le montage n'existe qu'à partir du premier accès.
#
# Avec systemd .automount (ou autofs), `findmnt` décrit d'abord la PORTE :
# fstype autofs, source systemd-1. Le contrôle d'identité lisait cela comme le
# système de fichiers du dépôt et refusait un export NFS parfaitement valide —
# sur la seule foi d'un montage qui n'avait pas encore été réveillé.
#
# La règle éprouvée ici : une réponse autofs déclenche un accès puis une relecture
# unique ; si la seconde réponse est encore autofs, c'est un vrai échec et le run
# doit s'arrêter, pas boucler.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

stub="${TS}/autofsstub"
mkdir -p -- "${stub}"
compteur="${TS}/probes"
cat >"${stub}/findmnt" <<'F'
#!/usr/bin/env bash
# Le premier sondage décrit l'automontage ; les suivants, l'export réel.
orig=("$@")
field="" target=""
while (($#)); do
	case $1 in
	-o | -no | -on | --output) field=$2 ; shift 2 ;;
	-T | --target) target=$2 ; shift 2 ;;
	*) shift ;;
	esac
done
if [[ -n ${target} && ${target} != "/" && -n ${FAKE_WAKE:-} ]]; then
	# Chaque sondage compte : une passe complète (TARGET, UUID, SOURCE, FSTYPE)
	# décrit la porte, la suivante décrit l'export. C'est ce que fait un
	# automontage réel après le premier accès.
	printf 'x' >>"${FAKE_PROBES}"
	n=$(wc -c <"${FAKE_PROBES}" 2>/dev/null || echo 0)
	# etat 0 = la porte (autofs), 1 = le montage réel.
	etat=0
	if [[ ${FAKE_ALWAYS_AUTOFS:-0} != 1 ]] && ((n > 4)); then
		etat=1 # réveillé : le montage existe
	fi
	out=""
	IFS=',' read -r -a cols <<<"${field}"
	for c in "${cols[@]}"; do
		case ${c} in
		TARGET)
			if ((etat == 1)); then v="/mnt/nas"; else v="/mnt/nas"; fi
			;;
		UUID) v="${FAKE_UUID:-}" ;;
		SOURCE)
			if ((etat == 1)); then v="nas.lan:/data"; else v="systemd-1"; fi
			;;
		FSTYPE)
			if ((etat == 1)); then v="nfs4"; else v="autofs"; fi
			;;
		*) v="" ;;
		esac
		out+="${out:+ }${v}"
	done
	printf '%s\n' "${out}"
	exit 0
fi
exec /usr/bin/findmnt "${orig[@]}"
F
chmod +x -- "${stub}/findmnt"
export PATH="${stub}:${PATH}"
export FAKE_WAKE=1 FAKE_PROBES="${compteur}"

# --- 1. l'identité est enregistrée sur le montage réel ---------------------
# Deux sondages d'avance : l'init décrit d'abord la porte, on réveille, on relit.
# L'identité posée par le bac à sable décrit le disque de test : on la refait,
# puisque la destination est maintenant décrite comme un export NFS.
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
: >"${compteur}"
printf 'xxxx' >>"${compteur}"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init sur le montage NFS déjà réveillé : ${OUTPUT}"


# --- 1bis. le cas réel : l'identité a enregistré un UUID --------------------
# Capture de la machine d'Alain, 2.3.2 : « recorded 91e4388f…, found none
# (autofs …) ». L'export exposait un UUID, l'automontage n'en a aucun, et le
# contrôle concluait à un changement de disque. Après réveil, l'UUID doit
# réapparaître et l'identité concordent.
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
export FAKE_UUID="91e4388f-51a8-49d1-890b-ea4ce09af248"
: >"${compteur}"
printf 'xxxx' >>"${compteur}"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init avec un export qui expose un UUID : ${OUTPUT}"
: >"${compteur}" # redémarrage : seul l'automontage existe
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "sauvegarde après redémarrage, UUID enregistré : ${OUTPUT}"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot écrit malgré la porte autofs"

# La capture qui a motivé le cas : `doctor` après redémarrage. La première sonde
# peut avoir mémoïsé la porte ; la ligne « filesystem » doit quand même décrire
# l'export, et jamais reprocher un disque changé.
: >"${compteur}"
run_capture bsng --no-color doctor
if [[ ${OUTPUT} == *"found none (autofs"* ]]; then
	fail "doctor accuse encore le disque alors que seul l'automontage n'était pas réveillé"
fi
if [[ ${OUTPUT} == *"destination · filesystem"*"autofs"* ]]; then
	fail "doctor décrit encore la porte, pas le système de fichiers du dépôt"
fi
ok "doctor : export décrit après réveil, aucune erreur de disque"
unset FAKE_UUID

# --- 2. même chose sans UUID (export qui n'en expose aucun) ----------------
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
: >"${compteur}"
printf 'xxxx' >>"${compteur}"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init sans UUID : ${OUTPUT}"
# après un redémarrage, seul l'automontage existe
: >"${compteur}"
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "sauvegarde alors que le montage n'est pas encore réveillé : ${OUTPUT}"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est écrit après réveil"

# --- 3. un automontage qui ne rend jamais le montage doit échouer ----------
: >"${compteur}"
FAKE_ALWAYS_AUTOFS=1
export FAKE_ALWAYS_AUTOFS
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "automontage en panne : refus (${RC})"
assert_contains "filesystem" "${OUTPUT}" "le refus parle du système de fichiers"
case "${OUTPUT}" in
*"loop"* | *"boucl"*) fail "le run doit s'arrêter, pas réessayer en boucle" ;;
*) : ;;
esac

exit 0
