#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

# Cas 114 — le relevé RAID : la définition de la grappe, pas ses superblocs.
#
# `storage.txt` (lsblk) montre qu'un point de montage repose sur une grappe ;
# il ne dit ni l'UUID de la grappe, ni son niveau, ni l'ordre des membres.
# `mdadm --detail --scan` imprime exactement la ligne qu'mdadm.conf attend, et
# `--detail` donne la géométrie : c'est ce qui permet de remonter la grappe sur
# les mêmes disques, ou d'en recréer une identique sur des neufs.
#
# La machine de test n'a pas de RAID : mdadm est une doublure, ce qui rend le
# cas hermétique.

stub=${TS}/faux-mdadm
mkdir -p -- "${stub}"
cat >"${stub}/mdadm" <<'F'
#!/usr/bin/env bash
# --detail --scan : la ligne que mdadm.conf attend.
# --detail /dev/mdX : la géométrie.
case "$*" in
*--scan*)
	printf 'ARRAY /dev/md0 metadata=1.2 name=orion:0 UUID=aaaa:bbbb:cccc:dddd\n'
	;;
*--detail*)
	printf '/dev/md0:\n           Version : 1.2\n     Raid Level : raid1\n'
	printf '   Raid Devices : 2\n     Chunk Size : 64K\n'
	;;
esac
F
chmod +x -- "${stub}/mdadm"

PATH="${stub}:${PATH}"
export PATH
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup avec RAID : ${OUTPUT}"

id=$(latest_id)
meta="${SYSSNAPS}/${id}/meta"
assert_exists "${meta}/raid/arrays.txt" "la définition de la grappe est écrite"
assert_exists "${meta}/raid/detail-md0.txt" "la géométrie de la grappe est écrite"
assert_contains "UUID=aaaa:bbbb:cccc:dddd" "$(cat "${meta}/raid/arrays.txt")" \
	"l'UUID de la grappe est relevé — c'est lui qui la retrouve"
# Le niveau n'est PAS dans la ligne --scan (mdadm ne l'imprime pas) : il est
# dans --detail, avec le nombre de membres et la taille de chunk.
assert_contains "raid1" "$(cat "${meta}/raid/detail-md0.txt")" "le niveau est relevé"
assert_contains "Chunk Size" "$(cat "${meta}/raid/detail-md0.txt")" \
	"la géométrie est relevée (taille de chunk)"

assert_contains "RAID" "${OUTPUT}" "la ligne RAID apparaît"
assert_contains "1 array" "${OUTPUT}" "le compte est dit au singulier"

# Sans grappe, aucun dossier : un relevé vide se lirait « pas de RAID ».
printf '#!/usr/bin/env bash\nexit 0\n' >"${stub}/mdadm"
run_capture bsng backup --only system
assert_eq "0" "${RC}" "backup sans grappe : ${OUTPUT}"
id2=$(latest_id)
if [[ -d ${SYSSNAPS}/${id2}/meta/raid ]]; then
	fail "un mdadm muet ne doit pas produire de relevé RAID"
fi

# La restauration nomme le relevé : un fichier que personne ne connaît ne vaut
# pas mieux que pas de fichier. La pile est forcée, la machine de test n'ayant
# pas de RAID.
printf 'sda       disk\n  sda1    part  linux_raid_member\n  sdb1    part  linux_raid_member\n  md0     raid1 ext4  50G /\n' \
	>"${SYSSNAPS}/${id}/meta/storage.txt"
run_capture bsng restore --snapshot "${id}" --to "${TS}/cible" --mkdir --part system --layout=auto
assert_contains "RAID (md0)" "${OUTPUT}" "la grappe d'origine est nommée"
assert_contains "meta/raid/arrays.txt" "${OUTPUT}" "le relevé RAID est nommé à la restauration"
