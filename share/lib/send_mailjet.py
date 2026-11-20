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
import sys

DEFAULT_CONFIG = os.path.expanduser("~/.config/msmtp/config")


def read_account(path, wanted=None):
    """Parse an msmtp config file, returning the dict of the requested account."""
    wanted = wanted or "default"
    accounts = {}
    current = None
    defaults = {}
    with open(path, "r", encoding="utf-8") as fh:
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
    host = cfg["host"]
    port = int(cfg.get("port", 587))
    sender = args.from_addr or cfg["from"]
    user = cfg.get("user")
    password = cfg.get("password")

    msg = email.message.EmailMessage()
    msg["From"] = sender
    msg["To"] = ", ".join(args.to)
    msg["Subject"] = args.subject
    msg.set_content(body, subtype="plain", charset="utf-8")

    if args.dry_run:
        print(f"[dry-run] {host}:{port} {sender} -> {args.to} | {args.subject}")
        print(f"[dry-run] body {len(body)} chars")
        return

    with smtplib.SMTP(host, port, timeout=45) as srv:
        srv.ehlo()
        if str(cfg.get("tls_starttls", "on")).lower() in ("on", "yes", "true", "1"):
            srv.starttls()
            srv.ehlo()
        if user and password:
            srv.login(user, password)
        srv.send_message(msg)
    print(f"OK sent to {', '.join(args.to)} via {host}:{port} as {sender}")


if __name__ == "__main__":
    main()
