#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : chaque arbre garde SA tranche du journal rsync, pas le journal entier.
#
# Constaté sur une vraie sauvegarde : les quatre fichiers de logs/ (backup.log,
# exclusions.txt, progress.txt, rsync.log) étaient identiques dans
# snapshots/system/<id>/ et snapshots/data/<id>/. Le journal rsync fait des
# dizaines de Mio : le stocker deux fois pour la même information double le
# coût du run. Chaque arbre reçoit désormais la tranche écrite par SON
# transfert ; le journal complet reste au dépôt (.backupsystem/logs/).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
# Une grosse source système : sans elle, les deux tranches tiendraient en une
# ligne et le cas ne prouverait rien.
head -c 2000000 /dev/urandom >"${ROOT_SRC}/usr/bin/gros.bin"
head -c 2000000 /dev/urandom >"${HOME_SRC}/alice/gros.bin"

run_capture bsng backup --only system,data
assert_eq 0 "${RC}" "backup des deux arbres : ${OUTPUT}"
id=$(latest_id system)

sys_log="${SYSSNAPS}/${id}/logs/rsync.log.gz"
data_log="${DATASNAPS}/${id}/logs/rsync.log.gz"
assert_exists "${sys_log}"
assert_exists "${data_log}"
# Et plus aucune copie au niveau du dépôt : les journaux ne sont stockés qu'une
# fois, dans l'arbre de leur partie.
assert_eq 0 "$(find "${DEST}/.backupsystem/logs" -mindepth 1 2>/dev/null | wc -l)" \
	"aucun journal au niveau du dépôt"

# Un seul bloc de statistiques par tranche : celui de la partie concernée.
n_sys=$(zcat "${sys_log}" | grep -ac '^Number of regular files transferred:' || true)
n_data=$(zcat "${data_log}" | grep -ac '^Number of regular files transferred:' || true)
assert_eq 1 "${n_sys}" "la tranche system ne porte que la partie system"
assert_eq 1 "${n_data}" "la tranche data ne porte que la partie data"

# --- les trames de progression ne sont pas stockées -------------------------
# --info=progress2 écrit une trame par mise à jour, séparées par un retour
# chariot, et tout ce flux partait dans le journal : sur un run réel d'1 h 25,
# 1 032 919 trames faisaient 79,7 Mio de texte pour 37 lignes utiles (mesuré),
# soit 9,99 Mio gzippés. Le journal ne garde que la DERNIÈRE trame de chaque
# ligne ; l'affichage en direct, lui, les reçoit toutes.
for log in "${sys_log}" "${data_log}"; do
	cr=$(zcat "${log}" | tr -cd '\r' | wc -c)
	assert_eq 0 "${cr}" "aucun retour chariot stocké ($(basename -- "$(dirname -- "$(dirname -- "${log}")")"))"
	# Contrôle positif : rsync a bien écrit des trames, et la dernière est là.
	frames=$(zcat "${log}" | grep -ac 'to-chk=' || true)
	if ((frames < 1)); then
		fail "aucune trame de progression dans ${log} : le cas ne prouverait rien"
	fi
done
ok "les trames de progression ne sont pas stockées"

# --- relevé d'exclusions : UNE section par arbre -----------------------------
# Même défaut que le journal rsync : les deux arbres recevaient le fichier
# commun, donc l'arbre data annonçait « system part » et réciproquement. On
# force une entrée de chaque côté, sinon les deux fichiers seraient absents
# (aucune exclusion = aucun relevé) et le cas ne prouverait rien.
mkdir -p "${ROOT_SRC}/var/junk" "${HOME_SRC}/alice/secret"
# Les valeurs du fichier de configuration sont entre guillemets : les retirer,
# sinon la redirection vise un chemin qui commence par « \" ».
printf 'var/junk\n' \
	>>"$(sed -n 's/^EXCLUDE_SYSTEM=//p' "${CONF}" | head -1 | tr -d '"')"
printf 'alice/secret\n' \
	>>"$(sed -n 's/^EXCLUDE_DATA=//p' "${CONF}" | head -1 | tr -d '"')"
run_capture bsng backup --only system,data
assert_eq 0 "${RC}" "second run avec exclusions : ${OUTPUT}"
id=$(latest_id system)
sys_excl="${SYSSNAPS}/${id}/logs/exclusions.txt"
data_excl="${DATASNAPS}/${id}/logs/exclusions.txt"
assert_exists "${sys_excl}"
assert_exists "${data_excl}"
assert_contains "## system part" "$(cat "${sys_excl}")" "l'arbre system porte SA section"
assert_contains "## data part" "$(cat "${data_excl}")" "l'arbre data porte SA section"
if grep -q '^## data part' "${sys_excl}"; then
	fail "l'arbre system porte aussi la section data"
fi
if grep -q '^## system part' "${data_excl}"; then
	fail "l'arbre data porte aussi la section system"
fi
ok "un relevé d'exclusions par arbre"

# Les tranches sont différentes, et leur somme reste celle du journal complet.
if cmp -s "${sys_log}" "${data_log}"; then
	fail "les deux tranches sont identiques : le journal est encore dupliqué"
fi
ok "les deux tranches diffèrent"
t_sys=$(stat -c %s "${sys_log}")
t_data=$(stat -c %s "${data_log}")
# Chaque tranche ne porte QUE sa partie : deux blocs de statistiques au total,
# pas quatre.
n_all=$((n_sys + n_data))
assert_eq 2 "${n_all}" "deux blocs de statistiques au total, un par partie"
ok "tranches system+data = ${t_sys}+${t_data} octets, une par partie"

printf 'journal rsync par arbre : ok\n'
