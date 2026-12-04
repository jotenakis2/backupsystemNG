#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas 132 — automontage : la porte n'est pas le système de fichiers.
#
# Deux formes réelles, mesurées sur une machine Debian en systemd .automount :
#
#   a) `findmnt -T` répond DEUX fois pour la même cible — la porte (autofs,
#      source systemd-1) puis l'export posé dessus (nfs4). L'outil lisait la
#      première ligne, décrivait autofs indéfiniment et accusait le disque
#      d'avoir changé : « recorded 91e4388f…, found none (autofs …) ».
#   b) rien n'est monté tant que rien n'a été touché : une seule ligne, autofs.
#      Un accès réveille le montage, et la relecture doit voir l'export.
#
# Ce cas éprouve les deux, plus l'automontage qui ne se résout jamais : il doit
# échouer franchement, pas tourner en boucle.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

stub="${TS}/autofsstub"
mkdir -p -- "${stub}"
releves="${TS}/releves"
cat >"${stub}/findmnt" <<'F'
#!/usr/bin/env bash
# Le PREMIER relevé de type ne voit que la porte ; les suivants voient l'export —
# c'est ce que produit le réveil. FAKE_STACKED=1 rend les deux lignes que findmnt
# imprime quand les deux montages coexistent.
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
	if [[ ${field} == FSTYPE ]]; then
		printf 'x' >>"${FAKE_PROBES}"
	fi
	n=$(wc -c <"${FAKE_PROBES}" 2>/dev/null || echo 0)
	etat=1
	if [[ ${FAKE_ALWAYS_AUTOFS:-0} == 1 ]] || ((n <= 1)); then
		etat=0
	fi
	if [[ ${FAKE_STACKED:-0} == 1 ]]; then
		for c in ${field//,/ }; do
			case ${c} in
			TARGET) printf '/mnt/nas\n' ;;
			UUID) printf ' \n' ;;
			SOURCE) printf 'systemd-1\n' ;;
			FSTYPE) printf 'autofs\n' ;;
			esac
		done
		[[ ${FAKE_DOOR_ONLY:-0} == 1 ]] || for c in ${field//,/ }; do
			case ${c} in
			TARGET) printf '/mnt/nas\n' ;;
			UUID) printf '%s\n' "${FAKE_UUID:-}" ;;
			SOURCE) printf 'nas.lan:/data\n' ;;
			FSTYPE) printf 'nfs4\n' ;;
			esac
		done
		exit 0
	fi
	for c in ${field//,/ }; do
		case ${c} in
		TARGET) printf '/mnt/nas\n' ;;
		UUID) if ((etat == 1)); then printf '%s\n' "${FAKE_UUID:-}"; else printf ' \n'; fi ;;
		SOURCE) if ((etat == 1)); then printf 'nas.lan:/data\n'; else printf 'systemd-1\n'; fi ;;
		FSTYPE) if ((etat == 1)); then printf 'nfs4\n'; else printf 'autofs\n'; fi ;;
		esac
	done
	exit 0
fi
exec /usr/bin/findmnt "${orig[@]}"
F
chmod +x -- "${stub}/findmnt"
export PATH="${stub}:${PATH}"
export FAKE_WAKE=1 FAKE_PROBES="${releves}" FAKE_UUID="91e4388f-51a8-49d1-890b-ea4ce09af248"

# --- 1. deux montages empilés : la capture d'origine ----------------------
: >"${releves}"
export FAKE_STACKED=1
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init avec la porte et l'export empilés : ${OUTPUT}"
run_capture bsng --no-color doctor
if [[ ${OUTPUT} == *"found none (autofs"* ]]; then
	fail "doctor lit la porte au lieu de l'export empilé"
fi
if [[ ${OUTPUT} == *"destination · filesystem"*"autofs"* ]]; then
	fail "doctor décrit la porte alors que l'export est monté dessus"
fi
assert_contains "nfs4" "${OUTPUT}" "doctor nomme l'export empilé"
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "sauvegarde avec deux montages empilés : ${OUTPUT}"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est écrit"
# La ligne « transport (mountpoint) » tient sur UNE ligne : avec deux montages
# empilés, findmnt -o TARGET en rend deux et la seconde arrivait nue, sans
# étiquette, juste sous le bilan.
if grep -qx "/mnt/nas" <<<"${OUTPUT}"; then
	fail "la ligne de transport déborde sur une seconde ligne sans étiquette"
fi
unset FAKE_STACKED

# --- 2. rien de monté : le réveil amène l'export ---------------------------
: >"${releves}"
rm -rf -- "${DEST:?}/.backupsystem" "${DEST:?}/$(uname -n)"
run_capture bsng --no-color init --transport mountpoint
assert_eq "0" "${RC}" "init après réveil : ${OUTPUT}"
# Redémarrage : le compteur repart à zéro, la première lecture ne voit que la
# porte, et c'est le réveil qui amène l'export.
: >"${releves}"
run_capture bsng --no-color backup --only data
assert_eq "0" "${RC}" "sauvegarde après redémarrage : ${OUTPUT}"
assert_contains "snapshot created" "${OUTPUT}" "le snapshot est écrit après réveil"

# --- 3. l'automontage qui ne se résout jamais ------------------------------
: >"${releves}"
FAKE_ALWAYS_AUTOFS=1
export FAKE_ALWAYS_AUTOFS
run_capture bsng --no-color backup --only data
assert_eq "4" "${RC}" "automontage en panne : refus (${RC})"
if [[ ${OUTPUT} == *"snapshot created"* ]]; then
	fail "un snapshot a été écrit sur une destination jamais montée"
fi

exit 0
