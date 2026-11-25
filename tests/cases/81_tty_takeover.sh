#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : la reprise du premier plan d'un terminal dont le groupe au premier plan
# est MORT.
#
# Constaté en vrai : `backup --go-snapshot` sous `sudo` affichait ses dernières
# lignes puis plus rien. `ps` montrait `ssh` en état « T » (arrêté). Règle du
# noyau : lire le terminal de contrôle depuis un groupe qui n'est pas au premier
# plan envoie SIGTTIN ; si ce premier plan est un groupe disparu, personne ne
# renvoie SIGCONT et l'arrêt est définitif — console figée, aucune erreur.
#
# Le cas construit EXACTEMENT cette configuration (pty dont le premier plan est
# un pid moissonné, commande vivante dans un autre groupe) et vérifie les deux
# faces : la forme simple s'ARRÊTE, `_dest_tty_exec` lit.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

command -v python3 >/dev/null 2>&1 || {
	printf 'python3 absent : reprise du premier plan non vérifiée\n'
	exit 0
}

lib_dir="${BSNG_ROOT:-$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}/lib"
res=$(python3 - "${lib_dir}" <<'PY'
import fcntl
import os
import signal
import struct
import sys
import termios
import time

lib_dir = sys.argv[1]


def state(pid):
    try:
        data = open("/proc/%d/stat" % pid).read()
    except OSError:
        return None
    f = data[data.rfind(")") + 2:].split()
    return dict(state=f[0], pgrp=int(f[2]), tpgid=int(f[5]))


def run_wedged(argv, feed):
    """pty dont le premier plan est mort ; argv tourne dans un autre groupe."""
    master, slave = os.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    pidfile = "/tmp/bsng-wedged-%d.pid" % os.getpid()
    r, w = os.pipe()

    sess = os.fork()
    if sess == 0:
        os.close(master)
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        for t in (0, 1, 2):
            os.dup2(slave, t)
        if slave > 2:
            os.close(slave)
        # 1. fabriquer un premier plan MORT
        g = os.fork()
        if g == 0:
            os.setpgid(0, 0)
            time.sleep(60)
            os._exit(0)
        os.setpgid(g, g)
        os.tcsetpgrp(0, g)
        time.sleep(0.2)
        os.killpg(g, signal.SIGKILL)
        os.waitpid(g, 0)
        # 2. la commande, dans son propre groupe ; le père reste vivant dans la
        #    même session pour que le groupe ne soit pas orphelin (orphelin :
        #    EIO au lieu de SIGTTIN).
        c = os.fork()
        if c == 0:
            os.setpgid(0, 0)
            os.write(w, str(os.getpid()).encode())
            os.execvp(argv[0], argv)
            os._exit(127)
        os.setpgid(c, c)
        time.sleep(30)
        os._exit(0)

    os.close(slave)
    os.close(w)
    cpid = int(os.read(r, 32).decode() or 0)
    out = b""

    def drain(t):
        nonlocal out
        end = time.time() + t
        while time.time() < end:
            import select

            ready, _, _ = select.select([master], [], [], 0.05)
            if ready:
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    return
                if not chunk:
                    return
                out += chunk

    drain(0.8)
    before = state(cpid)
    os.write(master, feed)
    for _ in range(6):
        time.sleep(0.25)
        drain(0.02)
    after = state(cpid)
    drain(0.3)
    for p in os.listdir("/proc"):
        if p.isdigit():
            s = state(int(p))
            if s and s["state"] == "T":
                try:
                    os.kill(int(p), signal.SIGCONT)
                except OSError:
                    pass
    try:
        os.kill(sess, signal.SIGKILL)
    except OSError:
        pass
    try:
        os.kill(cpid, signal.SIGKILL)
    except OSError:
        pass
    try:
        os.unlink(pidfile)
    except OSError:
        pass
    return before, after, out.decode("utf-8", "replace")


# Le script de test passe par un FICHIER : imbriquer les guillemets ferait
# développer $x par le shell extérieur, et le cas testerait sa propre faute.
script_path = "/tmp/bsng-tty-script-%d.sh" % os.getpid()
with open(script_path, "w") as fh:
    fh.write("echo READY\nread -r x\necho GOT:$x\n")

# 1. témoin : la forme simple s'arrête
b, a, out = run_wedged(["bash", script_path], b"hello\n")
print("TEMOIN avant=%s apres=%s READY=%s" % (
    b and b["state"], a and a["state"], "READY" in out))

# 2. la forme du code
sources = "; ".join(
    'source "%s/%s"' % (lib_dir, name)
    for name in ("util.sh", "ui.sh", "core.sh", "config.sh", "dest.sh")
)
wrapped = sources + "; _dest_tty_exec bash " + script_path
b2, a2, out2 = run_wedged(["bash", "-c", wrapped], b"hello\n")
print("WRAPPE avant=%s apres=%s READY=%s GOT=%s" % (
    b2 and b2["state"], a2 and a2["state"],
    "READY" in out2, "GOT:hello" in out2))
PY
) || fail "le banc d'essai n'a pas tourné : ${res}"

printf '%s\n' "${res}"
# Le témoin DOIT s'arrêter : sans ça le banc ne prouve rien.
case ${res} in
*"TEMOIN"*"apres=T"*) ;;
*) fail "le témoin n'est pas en état T : la configuration n'est pas reproduite" ;;
esac
# Sous _dest_tty_exec la commande ne doit PAS être arrêtée ; elle peut avoir
# déjà fini (Z, zombie non moissonné par ce banc) — c'est le résultat attendu.
case ${res} in
*"WRAPPE"*"apres=T"*) fail "la commande est restée arrêtée sous _dest_tty_exec" ;;
*) ;;
esac
assert_contains "GOT=True" "${res}" "le shell a lu ce qui a été tapé sous _dest_tty_exec"

printf 'reprise du premier plan : ok\n'
