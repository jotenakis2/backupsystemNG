#!/usr/bin/env bash
# Tests de toutes les fonctions de backupsystemNG dans une VM Debian 13 arm64.
# Le corps invité est écrit dans son PROPRE fichier (bs-guest.sh) : rien de ce
# que la machine hôte exécute ne contient poweroff/reboot.
set -uo pipefail

WORK=${WORK:-${XDG_CACHE_HOME:-${HOME}/.cache}/backupsystemNG-vm}
REPO=${REPO:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)}
BASE=${BASE:-${WORK}/images/debian-13-arm64.qcow2}
FIRMWARE=${FIRMWARE:-${WORK}/images/usr/share/qemu-efi-aarch64/QEMU_EFI.fd}
RUN=${RUN:-run1}
DIR="${WORK}/${RUN}"
ACCEL=${ACCEL:-tcg}
MEM=${MEM:-4096}
CPUS=${CPUS:-4}
DISK_SIZE=${DISK_SIZE:-10G}
PORT=${PORT:-8765}
MAX_BOOT_MIN=${MAX_BOOT_MIN:-40}
# Arguments qemu supplémentaires (mots séparés). Sert notamment aux images dont
# cloud-init ignore le seed NoCloud : « ds=nocloud » passé par SMBIOS force la
# source de données, ce que l'image openSUSE exige.
QEMU_EXTRA=${QEMU_EXTRA:-}
QEMU_ARGS=()
read -r -a QEMU_ARGS <<<"${QEMU_EXTRA:-}"
# Paquets du seed : les cas qui ont besoin d'un serveur ssh ou d'un montage
# réel passent leur propre liste au lieu de modifier celle-ci.
PACKAGES=${PACKAGES:-rsync, zstd, tar, curl, ca-certificates, python3, make}

die() { printf 'erreur: %s\n' "$*" >&2; exit 1; }

[[ -f ${BASE} ]] || die "image absente : ${BASE}"
[[ -f ${FIRMWARE} ]] || die "firmware absent : ${FIRMWARE}"
GUEST=${GUEST:-$(dirname -- "${BASH_SOURCE[0]}")/bs-guest.sh}
# absolu avant le cd : le script change de répertoire pour travailler dans $DIR
GUEST=$(readlink -f -- "${GUEST}" 2>/dev/null || printf '%s' "${GUEST}")
[[ -f ${GUEST} ]] || die "corps invité absent : ${GUEST}"

mkdir -p "${DIR}"
cd "${DIR}" || die "impossible d'entrer dans ${DIR}"

# --- charge utile : le commit, pas l'arbre de travail
if [[ ${REPO_TREE:-head} == work ]]; then
    tar -czf serve/bs.tar.gz -C "$(dirname "${REPO}")" "$(basename "${REPO}")" 2>/dev/null || {
        mkdir -p serve && tar -czf serve/bs.tar.gz -C "$(dirname "${REPO}")" "$(basename "${REPO}")"; }
else
    mkdir -p serve
    git -C "${REPO}" archive --format=tar.gz --prefix=backupsystemNG/ -o "${DIR}/serve/bs.tar.gz" HEAD \
        || die "git archive a échoué"
fi
printf 'charge utile : %s\n' "$(du -h serve/bs.tar.gz | cut -f1)"

# --- disque : overlay neuf à chaque campagne
qemu-img create -f qcow2 -b "${BASE}" -F qcow2 "${DIR}/disk.qcow2" "${DISK_SIZE}" >/dev/null \
    || die "overlay impossible"

# --- amorçage cloud-init : dépendances, charge utile, deux scripts, unité oneshot
GUEST_B64=$(base64 -w0 "${GUEST}")

{
    printf '#cloud-config\n'
    printf 'package_update: true\n'
    printf 'packages: [%s]\n' "${PACKAGES}"
    printf 'write_files:\n'
    printf '  - path: /root/bs-bootstrap.sh\n'
    printf '    permissions: "0755"\n'
    printf '    content: |\n'
    printf '      #!/bin/bash\n'
    printf '      set -x\n'
    printf '      curl -fsS -o /root/bs.tar.gz http://10.0.2.2:%s/bs.tar.gz\n' "${PORT}"
    printf '      tar -xzf /root/bs.tar.gz -C /root\n'
    printf '      cd /root/backupsystemNG\n'
    printf '      make install >/root/install.log 2>&1\n'
    printf '      rc=$?\n'
    # shellcheck disable=SC2016 # fichier qui GÉNÈRE du code pour l'invité :
    # $rc doit arriver tel quel dans son shell, pas être développé ici.
    printf '      echo MARKER:INSTALL_RC=$rc > /dev/console\n'
    # shellcheck disable=SC2016 # idem : $rc est celui de l'invité, et ^ doit
    # rester une ancre de sed côté invité.
    printf '      if [ $rc -ne 0 ]; then tail -25 /root/install.log | sed "s/^/MARKER:INSTLOG /" > /dev/console; fi\n'
    printf '      cp /root/bs-guest.sh /usr/local/sbin/bs-guest.sh && chmod 0755 /usr/local/sbin/bs-guest.sh\n'
    printf '  - path: /root/bs-guest.sh\n'
    printf '    permissions: "0755"\n'
    printf '    encoding: b64\n'
    printf '    content: %s\n' "${GUEST_B64}"
    printf '  - path: /etc/systemd/system/bs-test.service\n'
    printf '    content: |\n'
    printf '      [Unit]\n'
    printf '      Description=tests backupsystemNG\n'
    printf '      After=network-online.target\n'
    printf '      Wants=network-online.target\n'
    printf '      [Service]\n'
    printf '      Type=oneshot\n'
    printf '      ExecStart=/usr/local/sbin/bs-guest.sh\n'
    printf '      StandardOutput=journal+console\n'
    printf '      StandardError=journal+console\n'
    printf '      [Install]\n'
    printf '      WantedBy=multi-user.target\n'
    printf 'runcmd:\n'
    printf '  - bash /root/bs-bootstrap.sh\n'
    printf '  - [systemctl, daemon-reload]\n'
    printf '  - [systemctl, enable, bs-test.service]\n'
    printf '  - [systemctl, start, bs-test.service]\n'
} > user-data

cat > meta-data <<EOF
instance-id: bs-test-${RUN}
local-hostname: bs-test
EOF

cloud-localds seed.iso user-data meta-data >/dev/null || die "cloud-localds a échoué"

# Le seed est aussi servi en HTTP : certaines images (openSUSE) n'implémentent
# que la source « nocloud-net », qui va chercher user-data/meta-data par le
# réseau au lieu de les lire sur un volume étiqueté. QEMU_EXTRA porte alors
# « ds=nocloud-net;s=http://10.0.2.2:$PORT/ ».
cp -f user-data meta-data serve/ 2>/dev/null || true

# --- serveur HTTP pour la charge utile
python3 -m http.server "${PORT}" --bind 0.0.0.0 --directory "${DIR}/serve" >/dev/null 2>&1 &
HTTP_PID=$!
trap 'kill "$HTTP_PID" 2>/dev/null' EXIT

boot=1
while (( boot <= 2 )); do
    printf -- '--- démarrage %s (%s)\n' "${boot}" "${ACCEL}"
    qemu-system-aarch64 \
        -M virt -cpu max -smp "${CPUS}" -m "${MEM}" \
        -accel "${ACCEL}" \
        -bios "${FIRMWARE}" \
        -drive if=virtio,format=qcow2,file="${DIR}/disk.qcow2" \
        -drive if=virtio,format=raw,file="${DIR}/seed.iso",readonly=on \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
        -display none -monitor none \
        ${QEMU_ARGS[@]+"${QEMU_ARGS[@]}"} \
        -serial "file:${DIR}/serial-${boot}.log" \
        &
    QPID=$!
    limite=$(( $(date +%s) + MAX_BOOT_MIN * 60 ))
    while kill -0 "${QPID}" 2>/dev/null; do
        if (( $(date +%s) > limite )); then
            printf 'délai dépassé au démarrage %s : arrêt\n' "${boot}"
            kill "${QPID}" 2>/dev/null
            break
        fi
        sleep 10
    done
    wait "${QPID}" 2>/dev/null
    if ! grep -qa "MARKER:PHASE1_END" "serial-${boot}.log" 2>/dev/null; then
        break
    fi
    boot=$(( boot + 1 ))
done

printf '\n--- marqueurs\n'
grep -aho 'MARKER:[A-Z0-9_]*=\?[^ ]*' "${DIR}"/serial-*.log 2>/dev/null | sed 's/^/  /'
printf '\njournaux : %s/serial-*.log\n' "${DIR}"

# Verdict : sans marqueur final, la campagne invitée n'a rien prouvé. Le script
# sortait 0 dans ce cas — une image dont cloud-init ne se déclenche pas passait
# pour un succès, avec « --- marqueurs » vide et personne pour le remarquer.
if ! grep -qa 'MARKER:DONE2' "${DIR}"/serial-*.log 2>/dev/null; then
    printf '%s\n' 'ÉCHEC : aucun MARKER:DONE2 — la campagne invitée ne s'"'"'est pas exécutée' >&2
    exit 1
fi
