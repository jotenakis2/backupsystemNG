#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# run.sh — lance tous les cas de tests. Chaque cas est un processus isolé :
# exit 0 = succès, tout le reste = échec.
#
# Les cas tournent en parallèle (BSNG_JOBS, défaut : min(nproc, 8)) parce qu'ils
# sont indépendants : chacun construit son bac à sable dans SON répertoire
# temporaire. Un TMPDIR partagé ne serait pas seulement lent : deux cas
# écriraient dans le même ${TMPDIR}/backupsystem-test, et le cas 18 lit le
# fichier de progression qu'un autre aurait laissé.
#
# BSNG_JOBS=1 rejoue tout séquentiellement : c'est ce qu'on veut pour déboguer
# un cas qui n'échoue que sous charge.
#
# La sortie est réaffichée dans l'ordre des fichiers, pas dans l'ordre d'arrivée.

set -Eeuo pipefail
# Comme bin/backupsystem : un échec dans une substitution de commande remonte.
shopt -s inherit_errexit

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
BSNG_ROOT=$(cd -- "${here}/.." && pwd -P)
export BSNG_ROOT
export BSNG_BIN="${BSNG_ROOT}/bin/backupsystem"
export BSNG_TESTING=1
export NO_COLOR=1
# TMPDIR privé : les bacs à sable et les fichiers volatils des runs de test ne
# doivent jamais croiser ceux d'un run réel (ni entre deux passes).
_tmp_private=$(mktemp -d "${TMPDIR:-/tmp}/bsng-run.XXXXXX")
export TMPDIR=${_tmp_private}

# Isolation des EFFETS EXTÉRIEURS : une passe de tests ne doit rien afficher sur
# le bureau de la personne qui travaille, ni envoyer de courriel à un vrai
# compte. Mesuré le 2026-12-03 : chaque cas d'échec passait par notify_run_end
# et faisait apparaître une notification de bureau parmi celles du vrai
# service ; le compte msmtp de l'utilisateur était, lui, joignable par repli.
#   1. le bus de session est remplacé par une adresse morte : le démon de
#      notification de la session réelle est hors d'atteinte, notify-send ou
#      busctl échouent et le code prend la branche « rien à annoncer » ;
#   2. bsng-mail et msmtp, les deux seuls chemins qui savent parler à un vrai
#      compte, sont doublés par des gardes en tête de PATH : toute tentative
#      est refusée en le disant (les cas qui les éprouvent posent leurs propres
#      doublures dans $TS/bin, qui passe avant) ;
#   3. le /etc de référence des comptes est un répertoire vide du bac à sable.
_iso=${_tmp_private}/isolation
mkdir -p -- "${_iso}/bin" "${_iso}/etc"
export DBUS_SESSION_BUS_ADDRESS="unix:path=${_iso}/no-session-bus"
export BSNG_ETC_DIR="${_iso}/etc"
for _c in bsng-mail msmtp; do
	{
		printf '%s\n' '#!/bin/sh'
		printf '%s\n' '# Doublure du harnais : aucun envoi réel pendant les tests.'
		printf '%s\n' "printf 'test isolation: ${_c} refused\\n' >&2"
		printf '%s\n' 'exit 1'
	} >"${_iso}/bin/${_c}"
	chmod +x -- "${_iso}/bin/${_c}"
done
unset _c
export PATH="${_iso}/bin:${PATH}"

# Sortie des cas en échec, pour la CI : le bac à sable est supprimé en sortie de
# passe, donc un artefact qui lirait TMPDIR ne trouverait rien. Vide = pas
# d'artefact (exécution locale).
BSNG_ARTIFACTS=${BSNG_ARTIFACTS:-}
if [[ -n ${BSNG_ARTIFACTS} ]]; then
	mkdir -p -- "${BSNG_ARTIFACTS}" 2>/dev/null || BSNG_ARTIFACTS=""
fi

# Un cas qui pend bloquerait le gate entier : le délai transforme un blocage en
# échec diagnosticable. Le plus lent tourne en ~30 s ; 300 s ne coupe rien de
# légitime, même sur un runner à deux cœurs.
case_timeout=${BSNG_CASE_TIMEOUT:-300}

# Parallélisme : nproc - 1, pour laisser un cœur au reste de la machine (le
# bureau, le shell qui a lancé le gate). Mesuré sur 12 cœurs (8 performance +
# 4 efficacité), phase tests seule : 6 → 47,9 s · 8 → 36,4 s · 10 → 31,9 s ·
# 11 → 30,2 s · 12 → 31,0 s. Le dernier cœur ne rapporte rien et fait monter la
# variance, d'où le plafond.
#
# Sur 2 ou 3 cœurs, en revanche, se priver d'un cœur coûte plus que ça ne
# rapporte : on utilise tout (la CI à 2 vCPU tourne ainsi en 152 s, contre ~190 s
# en séquentiel).
#
# « Un cœur performance » ne se réserve pas depuis l'espace utilisateur : choisir
# 11 tâches ne dit pas au noyau laquelle reste libre. Ce qui est garanti ici,
# c'est qu'il reste une place ; le placement, lui, appartient à l'ordonnanceur,
# qui sur un SoC hybride préfère déjà les cœurs performance pour les tâches
# gourmandes — le cœur laissé de côté est donc un efficacité en pratique. Une
# réservation ferme demanderait un cpuset (systemd-run, AllowedCPUs), hors sujet
# pour un lanceur de tests.
jobs=${BSNG_JOBS:-}
if [[ -z ${jobs} ]]; then
	jobs=$(nproc 2>/dev/null || echo 4)
	if ((jobs >= 4)); then
		jobs=$((jobs - 1))
	fi
	((jobs > 16)) && jobs=16
fi
((jobs < 1)) && jobs=1

# Un répertoire par cas : il sert de TMPDIR au cas et reçoit sa sortie brute.
work=$(mktemp -d "${TMPDIR}/case.XXXXXX")
trap 'rm -rf -- "${_tmp_private}" "${work}"' EXIT

declare -a names=() dirs=()
# Compteur, pas une table de pid : « kill -0 » réussit sur un zombie, donc la
# table ne se vidait jamais et le pool se bloquait tout seul. « wait -n » rend
# un enfant, un point c'est tout.
declare -i running=0

# BSNG_CASES : sous-ensemble de cas, par préfixe de nom (« 26 », « 26,55,82 »,
# ou « 4 » pour toute la série des 4x). Vide = tous. Sert au « filet rapide »
# de check.sh --fast : on ne rejoue pas 82 cas après une virgule déplacée, mais
# la validation complète reste le gate avant publication.
want=${BSNG_CASES:-}
want=${want//,/ }

idx=0
for case_file in "${here}"/cases/*.sh; do
	name=$(basename -- "${case_file}")
	if [[ -n ${want} ]]; then
		selected=0
		for sel in ${want}; do
			[[ ${name} == "${sel}"* ]] && selected=1
		done
		((selected == 0)) && continue
	fi
	idx=$((idx + 1))
	dir=${work}/$(printf '%03d' "${idx}")
	mkdir -p -- "${dir}"
	names+=("${name}")
	dirs+=("${dir}")

	(
		# « || rc=$? » : sous errexit, un « bash cas » en échec sortait du
		# sous-shell avant l'écriture du fichier, et l'artefact annonçait
		# toujours « code : 1 » quel que soit le vrai code.
		rc=0
		TMPDIR=${dir} timeout "${case_timeout}" bash "${case_file}" >"${dir}/out" 2>&1 || rc=$?
		if ((rc == 124)); then
			printf 'délai de %s s dépassé — cas bloqué\n' "${case_timeout}" >>"${dir}/out"
		fi
		printf '%s\n' "${rc}" >"${dir}/rc"
	) &
	running=$((running + 1))

	# Plafond de parallélisme : on attend qu'un processus se libère.
	while ((running >= jobs)); do
		wait -n || true
		running=$((running - 1))
	done
done
wait || true

pass=0
fail=0
failed=()
for i in "${!names[@]}"; do
	name=${names[i]}
	dir=${dirs[i]}
	rc=$(cat -- "${dir}/rc" 2>/dev/null) || rc=1
	output=$(cat -- "${dir}/out" 2>/dev/null) || output=""
	if [[ ${rc} == "0" ]]; then
		printf 'ok    %s\n' "${name}"
		pass=$((pass + 1))
	else
		printf 'FAIL  %s\n' "${name}"
		printf '%s\n' "${output}" | sed 's/^/      /'
		if [[ -n ${BSNG_ARTIFACTS} ]]; then
			{
				printf 'cas  : %s\ncode : %s\n\n' "${name}" "${rc}"
				printf '%s\n' "${output}"
			} >"${BSNG_ARTIFACTS}/${name}.log" || true
		fi
		fail=$((fail + 1))
		failed+=("${name}")
	fi
done

if ((pass == 1)); then
	printf '\n1 test réussi, '
else
	printf '\n%s tests réussis, ' "${pass}"
fi
if ((fail == 1)); then
	printf '1 échec\n'
else
	printf '%s échecs\n' "${fail}"
fi
if ((fail > 0)); then
	printf 'échecs : %s\n' "${failed[*]}" >&2
	exit 1
fi
exit 0
