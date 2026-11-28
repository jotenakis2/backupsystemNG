#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : archives chiffrées avec age.
#
# L'archive est ce qui sort de la machine — vers un nuage, une clé USB, un
# disque chez quelqu'un. `AGE_KEY` nomme un fichier de clés PUBLIQUES ; la clé
# privée n'est jamais ici, elle reste là où l'on restaure.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
# Le cas a besoin de age lui-même ; sans lui, il ne prouve rien et le dit.
if ! command -v age >/dev/null 2>&1 || ! command -v age-keygen >/dev/null 2>&1; then
	ok "age absent : chiffrement non exercé"
	exit 0
fi

# Clé de test : privée dans le bac à sable, publique dans un fichier de
# destinataires (c'est ce fichier que AGE_KEY doit nommer).
age-keygen -o "${TS}/key.txt" 2>/dev/null
chmod 600 -- "${TS}/key.txt"
age-keygen -y "${TS}/key.txt" >"${TS}/recipients.txt"

bsng backup --only system --sample 5 >/dev/null 2>&1
mkdir -p -- "${TS}/out"

# --- 1. sans AGE_KEY : archive en clair, et pas de ligne de chiffrement ------
bsng archive --part system --output "${TS}/out" >/dev/null 2>&1
if ! compgen -G "${TS}/out/*.tar.zst" >/dev/null; then
	fail "une archive en clair était attendue : $(ls -- "${TS}/out")"
fi
if compgen -G "${TS}/out/*.age" >/dev/null; then
	fail "aucune archive chiffrée ne devait être produite sans AGE_KEY"
fi
set +e
run_capture bsng doctor
set -e
[[ ${OUTPUT} != *"archive · encryption"* ]] ||
	fail "sans AGE_KEY, doctor ne doit pas annoncer de chiffrement : ${OUTPUT}"

# --- 2. avec AGE_KEY : .tar.zst.age, déchiffrable, et le clair n'existe pas --
bsng config set AGE_KEY "${TS}/recipients.txt" >/dev/null
mkdir -p -- "${TS}/out2"
bsng archive --part system --output "${TS}/out2" >/dev/null 2>&1
if ! compgen -G "${TS}/out2/*.tar.zst.age" >/dev/null; then
	fail "une archive .tar.zst.age était attendue : $(ls -- "${TS}/out2")"
fi
if compgen -G "${TS}/out2/*.tar.zst" >/dev/null; then
	fail "le clair ne doit pas rester sur le disque : $(ls -- "${TS}/out2")"
fi
if ! compgen -G "${TS}/out2/*.sha256" >/dev/null; then
	fail "l'empreinte de l'archive chiffrée manque"
fi

archive=$(compgen -G "${TS}/out2/*.tar.zst.age" | head -1)
age -d -i "${TS}/key.txt" -o "${TS}/plain.tar.zst" "${archive}" ||
	fail "l'archive ne se déchiffre pas avec la clé privée"
entries=$(tar -tf "${TS}/plain.tar.zst" 2>/dev/null | wc -l)
((entries > 0)) || fail "l'archive déchiffrée est vide"

# …et l'empreinte porte bien sur le fichier chiffré, pas sur le clair
(cd -- "${TS}/out2" && sha256sum -c --quiet -- "$(basename -- "${archive}").sha256") ||
	fail "l'empreinte ne correspond pas à l'archive chiffrée"

# doctor annonce le chiffrement et le nombre de destinataires
set +e
run_capture bsng doctor
set -e
[[ ${OUTPUT} == *"archive · encryption"*"1 recipient"* ]] ||
	fail "doctor n'annonce pas le destinataire : ${OUTPUT}"

# --- 2b. --no-encrypt l'emporte sur AGE_KEY, pour UNE archive ---------------
mkdir -p -- "${TS}/out2b"
set +e
run_capture bsng archive --part system --output "${TS}/out2b" --no-encrypt
set -e
if ! compgen -G "${TS}/out2b/*.tar.zst" >/dev/null; then
	fail "une archive en clair était attendue avec --no-encrypt : $(ls -- "${TS}/out2b")"
fi
if compgen -G "${TS}/out2b/*.age" >/dev/null; then
	fail "--no-encrypt a quand même chiffré : $(ls -- "${TS}/out2b")"
fi
[[ ${OUTPUT} == *"not encrypted (--no-encrypt)"* ]] ||
	fail "le run ne dit pas qu'il a laissé l'archive en clair : ${OUTPUT}"

# --- 3. une clé PRIVÉE est refusée, en nommant la bonne ----------------------
set +e
out=$(bsng config set AGE_KEY "${TS}/key.txt" 2>&1)
rc=$?
set -e
[[ ${rc} != 0 ]] || fail "une clé privée aurait dû être refusée"
[[ ${out} == *"names a PRIVATE key"* ]] || fail "le refus ne nomme pas la clé privée : ${out}"

# --- 4. push : la politique s'applique aux archives en clair ----------------
bsng config set AGE_KEY "${TS}/recipients.txt" >/dev/null
bsng config set RCLONE_REMOTE "faux:chemin" >/dev/null
bsng config set UNENCRYPTED_PUSH refuse >/dev/null
plain=$(compgen -G "${TS}/out/*.tar.zst" | head -1)
set +e
out=$(bsng push --archive "${plain}" 2>&1)
rc=$?
set -e
[[ ${rc} != 0 ]] || fail "UNENCRYPTED_PUSH=refuse aurait dû refuser l'envoi"
[[ ${out} == *"refusing to push an unencrypted archive"* ]] ||
	fail "le refus d'envoi en clair n'est pas dit : ${out}"

bsng config set UNENCRYPTED_PUSH warn >/dev/null
set +e
out=$(bsng push --dry-run --archive "${plain}" 2>&1)
set -e
[[ ${out} == *"unencrypted archive"* ]] || fail "le mode warn n'avertit pas : ${out}"

# --- 5. une clé ecdsa est refusée par age, et l'échec est visible ------------
if command -v ssh-keygen >/dev/null 2>&1; then
	ssh-keygen -q -t ecdsa -N "" -f "${TS}/ecdsa" >/dev/null 2>&1
	if [[ -f ${TS}/ecdsa.pub ]]; then
		bsng config set AGE_KEY "${TS}/ecdsa.pub" >/dev/null
		mkdir -p -- "${TS}/out3"
		set +e
		out=$(bsng archive --part system --output "${TS}/out3" 2>&1)
		rc=$?
		set -e
		[[ ${rc} != 0 ]] || fail "une clé ecdsa aurait dû faire échouer l'archive"
		if ! compgen -G "${TS}/out3/*.age" >/dev/null; then
			: # rien produit : correct, l'échec est propre
		fi
	fi
fi

ok "age : archives chiffrées en une passe, empreinte sur le chiffré, clé privée refusée, push averti"
