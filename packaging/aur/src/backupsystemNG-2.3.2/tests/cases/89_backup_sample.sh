#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# backup --sample N : un instantané de TEST minuscule.
#
# Pour éprouver les transports (local, nfs, ssh, archive, push), verify, list et
# restore en quelques secondes, la sauvegarde ne copie que N fichiers tirés au
# hasard, chacun de moins de 10 Mio. L'instantané reste un vrai snapshot :
# manifeste, métadonnées, empreintes — sinon verify refuserait de le lire.
sandbox_init

BSNG_LIB_DIR=${BSNG_ROOT}/lib
mkdir -p "${HOME_SRC}/alice/docs"
# 25 fichiers ordinaires + 1 fichier au-delà de la limite de taille : il doit
# être écarté du tirage.
for i in $(seq 1 25); do head -c 512 /dev/urandom >"${HOME_SRC}/alice/f${i}.bin"; done
for i in $(seq 1 5); do head -c 512 /dev/urandom >"${HOME_SRC}/alice/docs/d${i}.txt"; done
head -c 11000000 /dev/zero >"${HOME_SRC}/alice/huge.bin"
bsng config set BACKUP_SYSTEM false >/dev/null

# --- 1. dix fichiers, pas plus --------------------------------------------
run_capture bsng backup --only data --sample 10
assert_eq "0" "${RC}" "sauvegarde échantillonnée"
id=$(latest_id data)
sampled=$(find "${REPO}/snapshots/data/${id}/data" -type f 2>/dev/null | wc -l)
assert_eq "10" "${sampled}" "dix fichiers copiés, pas les trente et un"

# --- 2. aucun fichier au-delà de 10 Mio -----------------------------------
[[ -d "${REPO}/snapshots/data/${id}/data" ]] ||
	fail "l'arbre data du snapshot n'existe pas : l'assertion qui suit ne prouverait rien"
assert_eq "0" "$(find "${REPO}/snapshots/data/${id}/data" -type f -size +10M 2>/dev/null | wc -l)" \
	"le fichier de 11 Mio est écarté"

# --- 3. l'instantané se nomme et se lit comme un instantané ---------------
assert_contains "-sample" "${id}" "l'identifiant porte le tag sample"
assert_contains "TEST snapshot, not a backup" "${OUTPUT}" \
	"le run dit qu'il n'est pas une sauvegarde"
assert_exists "${REPO}/snapshots/data/${id}/manifest.env"
assert_exists "${REPO}/snapshots/data/${id}/checksums.sha256"

# --- 4. verify, list et restore travaillent dessus ------------------------
run_capture bsng verify --part data --snapshot "${id}"
assert_eq "0" "${RC}" "verify sur l'instantané échantillonné"
assert_contains "verified" "${OUTPUT}" "les empreintes ont été produites avec le snapshot"

run_capture bsng list
assert_contains "${id}" "${OUTPUT}" "list le voit"

mkdir -p "${TS}/restored"
run_capture bsng restore --part data --snapshot "${id}" --to "${TS}/restored" --yes
assert_eq "0" "${RC}" "restore sur l'instantané échantillonné"
assert_eq "10" "$(find "${TS}/restored" -type f | wc -l)" "les dix fichiers reviennent"

# --- 5. --sample garde son sens : des fichiers à copier, un entier positif
run_capture bsng backup --only data --sample 0
assert_eq "2" "${RC}" "--sample 0 est refusé (aucun fichier n'aurait de sens)"
assert_contains "positive integer" "${OUTPUT}" "le refus dit quoi mettre"

run_capture bsng backup --only data --sample abc
assert_eq "2" "${RC}" "--sample abc est refusé"

# Ailleurs qu'à backup et verify, --sample ne s'applique pas : l'accepter en
# silence laisserait croire à un run réduit.
run_capture bsng list --sample 5
assert_eq "2" "${RC}" "--sample est refusé sur list"
assert_contains "applies to backup" "${OUTPUT}" "le refus nomme les commandes concernées"

ok "backup --sample : N fichiers, plafond de taille, tag, verify et restore"
