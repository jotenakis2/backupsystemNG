#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 113 — le relevé LVM : les UUID, pas seulement les noms.
#
# `meta/storage.txt` (lsblk) dit qu'un point de montage repose sur un volume
# LVM ; il ne dit pas comment le groupe est fait. Sans l'UUID du PV,
# `vgcfgrestore` répond « PV not found » et le volume reste fermé : on relève
# donc vgs/pvs/lvs, plus le fichier de métadonnées du VG que LVM tient dans
# /etc/lvm/backup.
#
# LVM n'est pas installé partout (et le conteneur de test ne l'a pas) : les
# trois commandes sont des doublures, ce qui rend le cas hermétique — il ne
# dépend pas du stockage de la machine qui l'exécute.

stub=${TS}/faux-lvm
mkdir -p -- "${stub}"
printf '#!/usr/bin/env bash\ncase "$*" in\n  *vg_uuid*) printf "  vgroot  UUID_VG_ROOT  107374182400  0  4194304  1  3\\n" ;;\n  *) printf "  vgroot\\n" ;;\nesac\n' >"${stub}/vgs"
printf '#!/usr/bin/env bash\nprintf "  /dev/sda2  UUID_PV_ROOT  vgroot  107374182400  0  1048576\\n"\n' >"${stub}/pvs"
printf '#!/usr/bin/env bash\nprintf "  root  vgroot  UUID_LV_ROOT  107374182400  -wi-ao----  linear  linear\\n"\n' >"${stub}/lvs"
chmod +x -- "${stub}/vgs" "${stub}/pvs" "${stub}/lvs"

PATH="${stub}:${PATH}"
export PATH
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup avec LVM : ${OUTPUT}"

id=$(latest_id)
meta="${SYSSNAPS}/${id}/meta"
assert_exists "${meta}/lvm/vgs.txt" "le relevé du groupe est écrit"
assert_exists "${meta}/lvm/pvs.txt" "le relevé des PV est écrit — c'est lui qui porte les UUID"
assert_exists "${meta}/lvm/lvs.txt" "le relevé des LV est écrit"

assert_contains "UUID_VG_ROOT" "$(cat "${meta}/lvm/vgs.txt")" "l'UUID du VG est relevé"
assert_contains "UUID_PV_ROOT" "$(cat "${meta}/lvm/pvs.txt")" "l'UUID du PV est relevé"
assert_contains "UUID_LV_ROOT" "$(cat "${meta}/lvm/lvs.txt")" "l'UUID du LV est relevé"

# La grille dit ce qui a été relevé, sans noyer le run.
assert_contains "LVM" "${OUTPUT}" "la ligne LVM apparaît"
assert_contains "1 volume group" "${OUTPUT}" "le compte est dit au singulier"

# Sans groupe à décrire, aucun dossier n'est créé : un relevé vide se lirait
# comme « il n'y a pas de LVM » alors qu'il veut dire « la commande a répondu
# zéro ligne », deux choses différentes au moment de restaurer.
printf '#!/usr/bin/env bash\nexit 0\n' >"${stub}/vgs"
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup sans groupe LVM : ${OUTPUT}"
id2=$(latest_id)
if [[ -d ${SYSSNAPS}/${id2}/meta/lvm ]]; then
	fail "un vgs muet ne doit pas produire de relevé LVM"
fi

# La restauration doit nommer le relevé : un fichier que personne ne connaît ne
# vaut pas mieux que pas de fichier. Le cas force la pile dans storage.txt, la
# machine de test n'ayant pas de LVM.
printf 'sda       disk\n  sda2    part  LVM2_member\n    vg-root lvm ext4  50G /\n' \
	>"${SYSSNAPS}/${id}/meta/storage.txt"
run_capture bsng restore --snapshot "${id}" --to "${TS}/cible" --mkdir --part system --layout=auto
assert_contains "LVM (vg-root)" "${OUTPUT}" "la pile d'origine est nommée"
assert_contains "vgcfgrestore" "${OUTPUT}" "le relevé LVM est nommé à la restauration"
