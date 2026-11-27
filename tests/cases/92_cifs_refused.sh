#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

# Un partage CIFS/SMB ne peut porter qu'un arbre DATA, et seulement si les modes
# survivent — mesuré, pas supposé.
#
# Mesuré sur un partage Samba réel (force create mode = 0666) : un fichier créé
# en 0600 côté client est stocké en 0766. Les hardlinks, eux, passent (même
# inode, h=2 côté serveur) : --link-dest fonctionne, les snapshots ne gonflent
# pas. Les propriétaires, jamais : SMB2 ne transporte pas d'uid POSIX, donc tout
# appartiendra à la session SMB.
#
# Et avec modefromsid, le client relit 0670 pendant que le serveur stocke 0766
# (Samba reconvertit le security descriptor à la création, faute de
# vfs objects = acl_xattr). Une sonde côté client goberait ce mensonge : c'est
# pourquoi il n'y en a pas, et pourquoi les DEUX arbres sont refusés.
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

# --- 1. configurer une destination CIFS est permis, avec un avertissement ---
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

# --- 3. la sonde de modes a disparu : un client qui relit ce qu'il a demandé
# ne prouve rien (mesuré : 0670 côté client, 0766 côté serveur). On vérifie que
# le code ne se fie plus à une lecture côté client.
if grep -q 'dest_mode_roundtrip' "${BSNG_ROOT}/lib/dest.sh"; then
	fail "la sonde de modes côté client est revenue : elle se laisse tromper par le montage"
else
	ok "aucune sonde côté client : le refus ne dépend pas d'une valeur que le client invente"
fi

# --- 5. doctor avertit, sans échouer : le verdict dépend de l'arbre --------
run_capture bsng doctor
assert_contains "destination · filesystem" "${OUTPUT}" "doctor consacre une ligne au système de fichiers"
assert_contains "rewrites the modes" "${OUTPUT}" "…et cite la mesure"
assert_eq 4 "${RC}" "…en échec, pas en avertissement"

PATH=${real_path}
export PATH

# --- 6. le prédicat, une seule vérité -------------------------------------
eval "$(sed -n '/^dest_fs_refuses_repository()/,/^}/p' "${BSNG_ROOT}/lib/dest.sh")"
for fs in cifs smb3 smbfs; do
	dest_fs_refuses_repository "${fs}" && ok "refusé pour l'arbre system : ${fs}" ||
		fail "${fs} devrait être refusé pour l'arbre system"
done
for fs in ext4 xfs btrfs nfs nfs4 vfat exfat ""; do
	dest_fs_refuses_repository "${fs}" && fail "${fs} ne doit pas être refusé" ||
		ok "sans restriction : ${fs:-<vide>}"
done

ok "CIFS : refusé pour les deux arbres, sur une mesure et non sur une supposition"
