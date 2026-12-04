#!/usr/bin/env python3
"""Send a plain-text email using the SMTP account declared in ~/.config/msmtp/config.

No msmtp binary required (the config file is reused as-is).

Usage:
  python3 send_mailjet.py --to a@b.c --subject "Sujet" --body-file /tmp/body.txt
  echo "corps" | python3 send_mailjet.py --to a@b.c --subject "Sujet"
"""
import argparse
import email.message
import os
import re
import smtplib
import ssl
import stat
import subprocess
import sys

DEFAULT_CONFIG = os.path.expanduser("~/.config/msmtp/config")


def read_account(path, wanted=None):
    """Parse an msmtp config file, returning the dict of the requested account."""
    wanted = wanted or "default"
    accounts = {}
    current = None
    defaults = {}
    try:
        fh = open(path, "r", encoding="utf-8")
    except OSError as exc:
        raise SystemExit(
            f"cannot read the SMTP account file {path}: {exc.strerror}. "
            "It must be an msmtp configuration (msmtprc): "
            "'account default' with host, from, user and password."
        ) from None
    with fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("account "):
                rest = line.split(None, 1)[1]
                if ":" in rest:
                    # `account default : mailjet` — alias declaration
                    name, target = rest.split(":", 1)
                    accounts[name.strip()] = {"default": target.strip()}
                    current = None
                    continue
                current = rest.strip()
                accounts.setdefault(current, {})
                continue
            if line.startswith("defaults"):
                current = None
                continue
            parts = re.split(r"\s+", line, maxsplit=1)
            if len(parts) != 2:
                continue
            key, val = parts[0], parts[1].strip()
            if current is None:
                defaults[key] = val
            else:
                accounts[current][key] = val

    # resolve `default : realaccount` chains
    seen = set()
    while wanted in accounts and accounts[wanted].get("default") and wanted not in seen:
        seen.add(wanted)
        wanted = accounts[wanted].get("default").split(":")[0].strip()

    if wanted not in accounts:
        raise SystemExit(f"account '{wanted}' not found in {path}")
    merged = dict(defaults)
    merged.update(accounts[wanted])
    merged["_name"] = wanted
    for key, val in merged.items():
        if isinstance(val, str) and val.startswith("~"):
            merged[key] = os.path.expanduser(val)
    return merged


def _mode_warning(path):
    """Avertit si le fichier de configuration est lisible par d'autres."""
    try:
        mode = os.stat(path).st_mode
    except OSError:
        return
    if mode & (stat.S_IRWXG | stat.S_IRWXO):
        print(
            f"attention : {path} est accessible aux autres "
            f"(mode {stat.S_IMODE(mode):04o}) ; « chmod 600 » attendu",
            file=sys.stderr,
        )


def read_secret(cfg, path):
    """Mot de passe : « passwordeval » d'abord, « password » en dernier recours.

    msmtp recommande passwordeval (gpg, pass, secret-tool…) pour ne pas laisser
    le secret en clair dans un fichier. On suit le même ordre, et on signale un
    fichier trop permissif quand on retombe sur la valeur en clair.
    """
    if cfg.get("passwordeval"):
        out = subprocess.run(
            cfg["passwordeval"], shell=True, capture_output=True, text=True,
            check=False,
        )
        if out.returncode != 0:
            raise SystemExit(f"passwordeval a échoué : {out.stderr.strip()}")
        return out.stdout.strip()
    if cfg.get("password"):
        _mode_warning(path)
        return cfg["password"]
    return None


def build_context(cfg):
    """Contexte TLS vérifiant le certificat (et la CA déclarée, s'il y en a une)."""
    ca = cfg.get("tls_trust_file")
    if ca and os.path.isfile(os.path.expanduser(ca)):
        return ssl.create_default_context(cafile=os.path.expanduser(ca))
    if ca:
        print(f"attention : CA introuvable ({ca}), CA système utilisée", file=sys.stderr)
    if str(cfg.get("tls_certcheck", "on")).lower() in ("off", "no", "false", "0"):
        # demande explicite de msmtp : on obéit, mais on le dit
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        print("attention : vérification du certificat désactivée (tls_certcheck off)",
              file=sys.stderr)
        return ctx
    return ssl.create_default_context()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--to", required=True, action="append", help="recipient (repeatable)")
    ap.add_argument("--subject", required=True)
    ap.add_argument("--body-file")
    ap.add_argument("--from-addr")
    ap.add_argument("--config", default=DEFAULT_CONFIG)
    ap.add_argument("--account", default="default")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    body = (
        open(args.body_file, encoding="utf-8").read()
        if args.body_file
        else sys.stdin.read()
    )
    if not body.strip():
        raise SystemExit("empty body")

    cfg = read_account(args.config, args.account)
    # Un compte incomplet doit nommer la clé qui manque : « KeyError: 'from' »
    # dans une alerte de sauvegarde ne dit rien à personne.
    for key in ("host", "from"):
        if key not in cfg:
            raise SystemExit(
                f"account '{args.account}' in {args.config} has no "
                f"'{key}' (msmtprc keys: host, port, from, user, password)"
            )
    host = cfg["host"]
    port = int(cfg.get("port", 587))
    sender = args.from_addr or cfg["from"]
    user = cfg.get("user")
    password = read_secret(cfg, args.config)

    msg = email.message.EmailMessage()
    msg["From"] = sender
    msg["To"] = ", ".join(args.to)
    msg["Subject"] = args.subject
    msg.set_content(body, subtype="plain", charset="utf-8")

    if args.dry_run:
        print(f"[dry-run] {host}:{port} {sender} -> {args.to} | {args.subject}")
        print(f"[dry-run] body {len(body)} chars")
        return

    # Défaut « off » comme msmtp : supposer TLS alors que le compte ne le
    # déclare pas ferait envoyer les identifiants en clair sur le port 25.
    use_tls = str(cfg.get("tls", "off")).lower() in ("on", "yes", "true", "1")
    starttls = str(cfg.get("tls_starttls", "on")).lower() in ("on", "yes", "true", "1")

    # Jamais d'identifiants en clair : msmtp refuse déjà ce cas, ce script doit
    # faire de même plutôt que d'envoyer le mot de passe au premier écouteur.
    if user and password and not use_tls:
        raise SystemExit(
            "authentification refusée sans TLS : activer « tls on » dans le compte"
        )

    context = build_context(cfg)

    # « tls on » + « tls_starttls off » = TLS implicite (port 465, SMTPS).
    if use_tls and not starttls:
        srv = smtplib.SMTP_SSL(host, port, timeout=45, context=context)
    else:
        srv = smtplib.SMTP(host, port, timeout=45)
    with srv:
        srv.ehlo()
        if use_tls and starttls:
            # starttls() sans contexte vérifie le certificat avec
            # ssl._create_stdlib_context(), c'est-à-dire CERT_NONE : un
            # intermédiaire pouvait se faire passer pour le serveur.
            srv.starttls(context=context)
            srv.ehlo()
        if user and password:
            srv.login(user, password)
        srv.send_message(msg)
    print(f"OK sent to {', '.join(args.to)} via {host}:{port} as {sender}")


if __name__ == "__main__":
    main()
