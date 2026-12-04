#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : Ctrl+C (SIGINT) interrompt proprement.
#
# Constaté : le run mourait sur place. Aucun message, la ligne d'avancement
# restait à moitié dessinée, et le dossier du snapshot en cours subsistait sans
# manifeste — le run suivant le supprimait en silence (« snapshot interrompu
# supprimé »), avec la même allure qu'un crash.
#
# Attendu : code 9 (annulé), un message, le snapshot en cours supprimé, le
# verrou libéré, et aucun courriel d'alerte (une interruption n'est pas un
# échec).
#
# Fragilité corrigée : le cas signalait le run dès que le dossier du snapshot
# apparaissait, c'est-à-dire pendant le démarrage — sur une machine chargée, le
# signal pouvait arriver avant que le piège INT ne soit armé (il l'est à
# cmd_backup.sh:1366, bien avant le transfert), et le run mourait alors sans
# nettoyage. Le signal d'attente est maintenant le démarrage du TRANSFERT, qui
# prouve que le piège est en place. La sortie est en plus attendue avec une
# borne : un run qui ignorerait SIGINT doit être un échec nommé, pas un gate
# figé.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Faux rsync : il écrit un jeton puis dort, ce qui laisse le temps d'interrompre
# le run pendant le transfert. Il ne reçoit pas le signal (on l'envoie au seul
# processus bsng) et n'écrit rien, donc la suppression du dossier ne court
# aucun risque.
mkdir -p -- "${TS}/bin"
export BSNG_TEST_MARKER=${TS}/transfert-commence
cat >"${TS}/bin/rsync" <<'FAKE'
#!/bin/sh
: >"${BSNG_TEST_MARKER}"
# Il dure plus longtemps que le cas : le descripteur du flock est hérité par les
# enfants (c'est voulu — un run ne doit pas être doublé pendant qu'un de ses
# transferts vit encore), donc ce faux rsync garde le verrou après la mort du
# parent. C'est précisément ce que la fin du cas éprouve : le run suivant doit
# REPRENDRE ce verrou, pas se croire doublé.
sleep 20
exit 0
FAKE
chmod +x -- "${TS}/bin/rsync"
export PATH="${TS}/bin:${PATH}"

# Un travail lancé en arrière-plan par un shell non interactif démarre avec
# SIGINT ignoré, et POSIX interdit alors de le rattraper : « env
# --default-signal=INT » remet la disposition par défaut avant l'exécution,
# comme le fait un vrai Ctrl+C depuis un terminal.
# Un seul signal par TENTATIVE. Sous charge, le premier peut arriver avant la
# pose du gestionnaire : le run termine alors son snapshot, et ce n'est pas un
# défaut du produit. Le répéter pendant le nettoyage, à l'inverse, le tue par
# SIGINT (code 130) au lieu de le laisser rendre son code d'annulation. C'est le
# MOMENT de l'envoi qui est incertain, pas le comportement : on recommence la
# tentative entière, et on le dit quand c'est arrivé.
rc=0
out=""
tentative=0
while ((tentative < 3)); do
	tentative=$((tentative + 1))
	rm -f -- "${BSNG_TEST_MARKER}"
	env --default-signal=INT "${BSNG_BIN}" --no-color --config "${CONF}" \
		backup --only data >"${TS}/out" 2>&1 &
	pid=$!

	# Attendre le DÉMARRAGE DU TRANSFERT, pas l'apparition du dossier : le dossier
	# est créé avant que le piège INT ne soit armé, donc s'y fier laissait une
	# course ouverte sur une machine lente ou chargée.
	pret=0
	for _ in {1..600}; do
		if [[ -e ${BSNG_TEST_MARKER} ]]; then
			pret=1
			break
		fi
		kill -0 "${pid}" 2>/dev/null || break
		sleep 0.05
	done
	((pret != 0)) || fail "le transfert n'a jamais commencé : $(cat -- "${TS}/out" 2>/dev/null | tail -3)"

	kill -INT "${pid}" 2>/dev/null || true

	# Attente bornée : un run qui n'obéit pas au signal est un défaut à nommer.
	interrompu=0
	for _ in {1..400}; do
		if ! kill -0 "${pid}" 2>/dev/null; then
			interrompu=1
			break
		fi
		sleep 0.05
	done
	if ((interrompu == 0)); then
		kill -KILL "${pid}" 2>/dev/null || true
		fail "le run n'a pas réagi à SIGINT en 20 s"
	fi

	set +e
	wait "${pid}"
	rc=$?
	set -e
	out=$(cat -- "${TS}/out")
	if grep -q "run interrupted" <<<"${out}"; then
		break
	fi
	# Le run a fini normalement : le signal est arrivé avant le gestionnaire.
	printf 'essai %d : signal arrivé avant le gestionnaire, on recommence\n' "${tentative}"
done

assert_eq "9" "${rc}" "Ctrl+C => code 9 (annulé) : ${out}"
assert_eq "9" "${rc}" "Ctrl+C => code 9 (annulé) : ${out}"
assert_contains "run interrupted" "${out}" "message d'interruption"
assert_contains "SIGINT" "${out}" "signal nommé"
assert_contains "incomplete snapshot removed" "${out}" "suppression annoncée"

# Plus de dossier de snapshot : le run suivant n'aura pas à le nettoyer.
n=$(find "${SNAPS}" -mindepth 2 -maxdepth 2 -type d 2>/dev/null | wc -l)
assert_eq "0" "${n}" "snapshot en cours supprimé"
# Un run interrompu ne devient pas « latest ».
[[ -L ${SYSSNAPS}/latest || -L ${DATASNAPS}/latest ]] && fail "latest ne doit pas être posé par un run interrompu"

# Le verrou doit être REPRENABLE : un run interrompu ne condamne pas les
# suivants. On n'exige pas que le flock soit libre — le transfert orphelin tient
# le descripteur hérité encore quelques secondes — mais qu'un run réel passe :
# c'est le comportement qui compte, et il couvre justement la reprise du verrou
# périmé (détenteur de cette machine, pid disparu).
cat >"${TS}/bin/rsync" <<'FAKE'
#!/bin/sh
exit 0
FAKE
chmod +x -- "${TS}/bin/rsync"
run_capture bsng backup --only data
assert_eq "0" "${RC}" "un run reprend après une interruption (pas de code 8) : ${OUTPUT}"

printf 'interruption : ok\n'
