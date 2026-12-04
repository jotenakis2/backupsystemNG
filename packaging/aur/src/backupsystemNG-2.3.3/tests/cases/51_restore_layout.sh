#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
#
# Cas : restauration « intelligente » — lire l'fstab et ne pas aplatir en silence.
#
# La sauvegarde est une image FICHIER : rsync traverse chaque point de montage.
# Une restauration dans un dossier écrit donc /boot/efi sur la racine, /home dans
# /, etc. Ce cas vérifie que l'outil le DIT, et qu'il refuse la disposition
# d'origine quand les périphériques manquent — plutôt que de produire un système
# à moitié fidèle.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

run_capture bsng backup --only system,data
assert_eq "0" "${RC}" "sauvegarde de départ"
id=$(latest_id)
# Les métadonnées sont toujours collectées : meta/fstab.txt est la copie qui
# fait foi (relevée au backup), et c'est elle que la restauration lit d'abord.
FSTAB="${SYSSNAPS}/${id}/meta/fstab.txt"

# Un fstab réaliste : racine, /boot, ESP, swap, réseau, tmpfs.
cat >"${FSTAB}" <<'EOF'
# /etc/fstab
UUID=1111-aaaa  /            ext4  defaults          0 1
UUID=2222-bbbb  /boot        ext4  defaults          0 2
UUID=3333-cccc  /boot/efi    vfat  umask=0077        0 2
UUID=4444-dddd  none         swap  sw                0 0
serveur:/export /mnt/nfs     nfs   defaults          0 0
tmpfs           /tmp         tmpfs defaults          0 0
EOF

# --- mode flat : assumé, et dit ------------------------------------------
run_capture bsng restore --snapshot "${id}" --to "${TS}/plat" --mkdir --part system --layout=flat
assert_eq "0" "${RC}" "restauration aplatie : succès"
assert_contains "FLATTENED" "${OUTPUT}" "l'aplatissement est annoncé en clair"
assert_contains "/boot/efi" "${OUTPUT}" "le point de montage concerné est nommé"
# Le tableau de la disposition est un bloc : une ligne vide le ferme, sinon
# l'avertissement d'aplatissement puis le transfert se collent à sa dernière
# ligne et le run se lit d'un trait.
apres_vfat=$(printf '%s\n' "${OUTPUT}" | grep -A1 '(vfat)' | tail -n1) || true
if [[ -n ${apres_vfat} ]]; then
	fail "pas de ligne vide après le tableau de la disposition d'origine"
fi

# --- mode smart : les périphériques n'existent pas -> refus --------------
# Hermétique : sans faux lsblk, la machine qui exécute le cas peut posséder une
# partition ext4 assez grande, l'outil la reconnaîtrait par capacité et le
# message parlerait d'elle au lieu de l'UUID — un résultat qui dépend de la
# machine n'est pas un test (constaté en CI : nvme0n1p1 de la machine virtuelle).
mkdir -p -- "${TS}/vide-bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"${TS}/vide-bin/lsblk"
printf '#!/usr/bin/env bash\nexit 2\n' >"${TS}/vide-bin/blkid"
chmod +x "${TS}/vide-bin/lsblk" "${TS}/vide-bin/blkid"
PATH="${TS}/vide-bin:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/smart" --mkdir --part system --layout=smart
assert_eq "4" "${RC}" "disposition exigée mais périphériques absents => 4"
assert_contains "UUID=2222-bbbb" "${OUTPUT}" "le périphérique manquant est nommé"
assert_contains "--layout=flat" "${OUTPUT}" "le refus nomme la sortie de secours"

# --- mode auto, périphériques absents : plat, mais pas muet --------------
run_capture bsng restore --snapshot "${id}" --to "${TS}/auto" --mkdir --part system
assert_eq "0" "${RC}" "auto non interactif : succès"
assert_contains "flattened restore" "${OUTPUT}" "l'aplatissement est dit"
assert_contains "not found" "${OUTPUT}" "le périphérique manquant est nommé"

# --- mode auto sans terminal, disposition RÉSOLUBLE : dit qu'il aplatit ---
# Un faux blkid rend les UUID de l'fstab résolubles : la branche « non
# interactive » est alors atteinte (sinon le refus vient des périphériques
# absents). Aucun montage ne doit avoir lieu sans terminal.
mkdir -p -- "${TS}/faux-bin"
cat >"${TS}/faux-bin/blkid" <<'FAUX'
#!/usr/bin/env bash
case "$*" in
*2222-bbbb*) printf '/dev/faux-boot\n' ;;
*) exit 2 ;;
esac
FAUX
chmod +x "${TS}/faux-bin/blkid"

cat >"${FSTAB}" <<'EOF'
UUID=1111-aaaa / ext4 defaults 0 1
UUID=2222-bbbb /boot ext4 defaults 0 2
EOF
PATH="${TS}/faux-bin:${PATH}" run_capture bsng restore --snapshot "${id}" --to "${TS}/auto2" --mkdir --part system
assert_eq "0" "${RC}" "auto résoluble non interactif : succès"
assert_contains "non-interactive" "${OUTPUT}" "l'absence de terminal est dite"
assert_contains "--layout=smart" "${OUTPUT}" "le remède est nommé"
if mountpoint -q "${TS}/auto2/boot" 2>/dev/null; then
	fail "un montage a eu lieu sans terminal"
fi

# --- sélection d'un seul chemin : aucune disposition à proposer ----------
# Une restauration de chemin ne reconstitue pas un système : rsync dépose le
# fichier demandé sous la cible, en chemin ordinaire. Il n'y a donc pas de
# partition à remonter, et rien qui puisse s'aplatir : la question « the
# restore will be FLAT » posée pour un seul fichier n'avait pas d'objet.
mkdir -p -- "${SYSSNAPS}/${id}/system/etc/ssh"
printf 'Port 22\n' >"${SYSSNAPS}/${id}/system/etc/ssh/sshd_config"
run_capture bsng restore --snapshot "${id}" --to "${TS}/un-seul" --mkdir --part system \
	--only etc/ssh/sshd_config
assert_eq "0" "${RC}" "restauration d'un seul fichier : succès"
assert_exists "${TS}/un-seul/etc/ssh/sshd_config"
case ${OUTPUT} in
*"flattened restore"*) fail "l'aplatissement n'a pas d'objet pour un fichier seul" ;;
*) ;;
esac
case ${OUTPUT} in
*"original layout"*) fail "le tableau des systèmes de fichiers n'a pas d'objet pour un fichier seul" ;;
*) ;;
esac
case ${OUTPUT} in
*"bootloader"*) fail "le chargeur n'a pas à être regretté pour un fichier seul" ;;
*) ;;
esac
# La disposition et le chargeur restent annoncés dès qu'on restaure un ARBRE :
# la garde ne doit pas avoir éteint les avertissements pour tout le monde.
run_capture bsng restore --snapshot "${id}" --to "${TS}/un-arbre" --mkdir --part system
assert_contains "flattened restore" "${OUTPUT}" "un arbre entier, lui, annonce toujours l'aplatissement"
assert_contains "bootloader" "${OUTPUT}" "un arbre entier, lui, nomme toujours le chargeur"

printf 'layout : ok\n'
