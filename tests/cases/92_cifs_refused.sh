#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Un dépôt a besoin d'une destination qui rend l'arbre qu'elle a reçu.
#
# SMB : refus sans condition. Mesuré sur un partage Samba réel : un fichier créé
# en 0640 revient 0666 côté serveur (force create mode), 0766 avec modefromsid,
# 0666 encore avec vfs objects = acl_xattr — alors que le client relit toujours
# 0640. Aucune sonde lancée ici ne distingue donc un bon partage d'un mauvais :
# une clé privée restaurée serait lisible par tous, et le contrôle ne verrait
# rien. Les liens durs, eux, passent (même inode, h=2) : l'objection n'est pas
# l'espace, c'est ce que la restauration rend.
#
# FAT, exFAT, NTFS : pas de refus de principe, une MESURE. En local (et en ssh,
# où c'est le serveur qui écrit), ce que `stat` répond EST ce qui est stocké :
# ntfs-3g monté avec `permissions` porte propriétaires et modes, ntfs3 et exFAT
# les fabriquent depuis uid=/umask= et échouent à la sonde.
sandbox_init

# Un findmnt qui ment sur le type du système de fichiers de la destination ;
# tout le reste de l'outil continue de l'interroger normalement.
faux_bin="${TS}/faux-bin"
mkdir -p "${faux_bin}"
cat >"${faux_bin}/findmnt" <<STUB
#!/usr/bin/env bash
for ((i = 1; i <= \$#; i++)); do
	if [[ \${!i} == -o && \${i} -lt \$# ]]; then
		j=\$((i + 1))
		if [[ \${!j} == FSTYPE ]]; then
			case " \$* " in
			*" -T ${DEST} "* | *" -T ${DEST}/"*) echo cifs; exit 0 ;;
			esac
		fi
	fi
done
exec /usr/bin/findmnt "\$@"
STUB
chmod +x "${faux_bin}/findmnt"
real_path=${PATH}
PATH="${faux_bin}:${PATH}"
export PATH

# --- 1. SMB : init interdit la configuration -------------------------------
run_capture bsng init --yes
assert_eq 3 "${RC}" "init INTERDIT un partage CIFS (EX_CONFIG)"
assert_contains "cannot host a repository" "${OUTPUT}" "le refus dit ce qui est impossible"
assert_contains "0766" "${OUTPUT}" "il cite la mesure"
assert_contains "archive --output" "${OUTPUT}" "il nomme la seule voie qui reste"

# --- 2. les deux arbres, refusés avant le premier octet --------------------
for part in system data; do
	run_capture bsng backup --only "${part}"
	assert_eq 4 "${RC}" "l'arbre ${part} est refusé sur CIFS (EX_PREFLIGHT)"
	assert_contains "destination refused" "${OUTPUT}" "le refus est explicite (${part})"
	assert_contains "0670" "${OUTPUT}" "il cite la mesure, pas une théorie (${part})"
	assert_contains "--transport ssh" "${OUTPUT}" "il nomme la voie de sortie (${part})"
done

# --- 3. aucune sonde côté client pour SMB : elle goberait le mensonge ------
if grep -q 'dest_mode_roundtrip' "${BSNG_ROOT}/lib/dest.sh"; then
	fail "la sonde de modes côté client est revenue : le montage la tromperait"
else
	ok "SMB : pas de sonde côté client, le refus ne dépend pas d'une valeur inventée"
fi

# --- 4. doctor échoue, il n'avertit pas -----------------------------------
run_capture bsng doctor
assert_contains "destination · filesystem" "${OUTPUT}" "doctor consacre une ligne au système de fichiers"
assert_contains "rewrites the modes" "${OUTPUT}" "…et cite la mesure"
assert_eq 4 "${RC}" "…en échec, pas en avertissement"

# --- 5. famille FAT/NTFS : mesurée, pas condamnée d'avance ----------------
# a) un montage qui ignore chmod/chown (ntfs3, exFAT) → refus
sed -i 's/echo cifs/echo exfat/' "${faux_bin}/findmnt"
printf '#!/usr/bin/env bash\nexit 0\n' >"${faux_bin}/chmod"
printf '#!/usr/bin/env bash\nexit 0\n' >"${faux_bin}/chown"
chmod +x "${faux_bin}/chmod" "${faux_bin}/chown"
run_capture bsng backup --only data
assert_eq 4 "${RC}" "des propriétaires/modes non conservés font refuser l'arbre data"
assert_contains "does not keep owners and modes" "${OUTPUT}" "le refus cite la mesure"
assert_contains "permissions" "${OUTPUT}" "…et le remède (ntfs-3g)"
rm -f "${faux_bin}/chmod" "${faux_bin}/chown"

# b) le même montage qui applique vraiment chmod/chown (ntfs-3g -o permissions)
#    → accepté, avec l'avertissement sur ce qui manque encore
run_capture bsng backup --only data
assert_eq 0 "${RC}" "propriétaires et modes conservés : arbre data accepté : ${OUTPUT}"
assert_contains "owners and modes survive" "${OUTPUT}" "l'avertissement dit ce qui manque encore"

shopt -s nullglob
restes=("${DEST}"/.bsng-meta-probe.*)
shopt -u nullglob
assert_eq 0 "${#restes[@]}" "aucun fichier de sonde laissé (FAT/NTFS)"

PATH=${real_path}
export PATH

# --- 6. les prédicats, extraits du fichier réel ---------------------------
eval "$(sed -n '/^dest_fs_refuses_repository()/,/^}/p' "${BSNG_ROOT}/lib/dest.sh")"
eval "$(sed -n '/^dest_fs_needs_probe()/,/^}/p' "${BSNG_ROOT}/lib/dest.sh")"
for fs in cifs smb3 smbfs; do
	if dest_fs_refuses_repository "${fs}"; then
		ok "refusé sans condition : ${fs}"
	else
		fail "${fs} devrait être refusé"
	fi
done
for fs in ext4 xfs btrfs zfs nfs nfs4 vfat exfat msdos ntfs ntfs3 fuseblk ""; do
	if dest_fs_refuses_repository "${fs}"; then
		fail "${fs} ne doit pas être refusé sur le champ"
	else
		ok "pas de refus de principe : ${fs:-<vide>}"
	fi
done
for fs in vfat exfat msdos ntfs ntfs3 fuseblk; do
	if dest_fs_needs_probe "${fs}"; then
		ok "mesuré avant d'accepter : ${fs}"
	else
		fail "${fs} devrait être mesuré"
	fi
done
for fs in ext4 xfs btrfs nfs ""; do
	if dest_fs_needs_probe "${fs}"; then
		fail "${fs} n'a rien à mesurer"
	else
		ok "sans mesure : ${fs:-<vide>}"
	fi
done

ok "dépôt : SMB refusé sans condition, famille FAT/NTFS acceptée si la mesure passe"
