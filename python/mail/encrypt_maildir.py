from __future__ import annotations
#!/usr/bin/env python3
"""
encrypt_maildir.py — PGP/MIME-konformes Verschlüsseln von Maildir-Mails (RFC 3156)

Usage:
    python3 encrypt_maildir.py ~/Mail recipient@example.com
    python3 encrypt_maildir.py ~/Mail recipient@example.com --dry-run
    python3 encrypt_maildir.py ~/Mail recipient@example.com --subdir INBOX/cur
"""

import argparse
import email
import email.policy
import email.generator
import os
import subprocess
import sys
import tempfile
from email import encoders
from email.mime.application import MIMEApplication
from email.mime.multipart import MIMEMultipart
from pathlib import Path


def is_encrypted(msg: email.message.Message) -> bool:
    """Prüft ob Mail bereits PGP/MIME oder Inline-PGP verschlüsselt ist."""
    ct = msg.get_content_type()
    if ct == "multipart/encrypted":
        return True
    # Inline PGP im Body?
    if msg.is_multipart():
        for part in msg.walk():
            payload = part.get_payload(decode=False)
            if isinstance(payload, str) and "-----BEGIN PGP MESSAGE-----" in payload:
                return True
    else:
        payload = msg.get_payload(decode=False)
        if isinstance(payload, str) and "-----BEGIN PGP MESSAGE-----" in payload:
            return True
    return False


def serialize_payload(path: Path) -> bytes:
    """Liest rohe Mail-Bytes direkt — keine Re-Serialisierung, kein Encoding-Problem."""
    return path.read_bytes()


def gpg_encrypt(plaintext: bytes, recipient: str) -> bytes | None:
    """Verschlüsselt bytes mit GPG für recipient, gibt armored ciphertext zurück."""
    with tempfile.NamedTemporaryFile(delete=False) as tmp:
        tmp.write(plaintext)
        tmp_path = tmp.name

    try:
        result = subprocess.run(
            [
                "gpg",
                "--batch",
                "--yes",
                "--armor",
                "--encrypt",
                "--recipient", recipient,
                "--trust-model", "always",
                tmp_path,
            ],
            capture_output=True,
        )
        if result.returncode != 0:
            print(f"    GPG Fehler: {result.stderr.decode()}", file=sys.stderr)
            return None
        enc_path = tmp_path + ".asc"
        if not os.path.exists(enc_path):
            print(f"    GPG: keine Ausgabedatei erzeugt", file=sys.stderr)
            return None
        with open(enc_path, "rb") as f:
            return f.read()
    finally:
        os.unlink(tmp_path)
        asc = tmp_path + ".asc"
        if os.path.exists(asc):
            os.unlink(asc)


def build_pgpmime(original: email.message.Message, ciphertext: bytes) -> email.message.Message:
    """
    Baut eine RFC 3156-konforme multipart/encrypted Mail.
    Originalheader (From, To, Subject, Date, Message-ID, ...) werden übernommen.
    """
    outer = MIMEMultipart(
        "encrypted",
        protocol="application/pgp-encrypted",
    )

    # Originalheader übernehmen (außer MIME/Content-*)
    skip_prefixes = ("content-", "mime-version")
    for key, val in original.items():
        if key.lower().startswith(tuple(skip_prefixes)):
            continue
        outer[key] = val

    # Part 1: PGP-Version-Header (RFC 3156 §4)
    version_part = MIMEApplication(
        "Version: 1\r\n",
        _subtype="pgp-encrypted",
        _encoder=encoders.encode_7or8bit,
    )
    version_part["Content-Description"] = "PGP/MIME version identification"
    outer.attach(version_part)

    # Part 2: verschlüsselter Payload
    encrypted_part = MIMEApplication(
        ciphertext,
        _subtype="octet-stream",
        name="encrypted.asc",
        _encoder=encoders.encode_7or8bit,
    )
    encrypted_part["Content-Description"] = "OpenPGP encrypted message"
    encrypted_part["Content-Disposition"] = 'inline; filename="encrypted.asc"'
    outer.attach(encrypted_part)

    return outer


def encrypt_file(path: Path, recipient: str, dry_run: bool) -> str:
    """
    Verschlüsselt eine einzelne Maildir-Datei in-place.
    Gibt Status zurück: 'encrypted', 'skipped', 'error'
    """
    try:
        raw = path.read_bytes()
        msg = email.message_from_bytes(raw, policy=email.policy.compat32)
    except Exception as e:
        return f"error:parse:{e}"

    if is_encrypted(msg):
        return "skipped:already_encrypted"

    # Rohe Bytes direkt lesen — encoding-safe
    plaintext = serialize_payload(path)

    if dry_run:
        return "dry_run:would_encrypt"

    ciphertext = gpg_encrypt(plaintext, recipient)
    if ciphertext is None:
        return "error:gpg"

    # Neue PGP/MIME-Mail bauen
    new_msg = build_pgpmime(msg, ciphertext)

    # In-place überschreiben
    path.write_bytes(new_msg.as_bytes(policy=email.policy.compat32))
    return "encrypted"


def find_maildir_files(root: Path, subdir: str | None) -> list[Path]:
    """Findet alle Maildir-Dateien (cur/, new/) unter root."""
    files = []
    if subdir:
        search_root = root / subdir
        for f in search_root.rglob("*"):
            if f.is_file() and not f.suffix == ".gpg":
                files.append(f)
    else:
        for folder in root.rglob("cur"):
            for f in folder.iterdir():
                if f.is_file():
                    files.append(f)
        for folder in root.rglob("new"):
            for f in folder.iterdir():
                if f.is_file():
                    files.append(f)
    return files


def main():
    parser = argparse.ArgumentParser(description="PGP/MIME-Verschlüsselung für Maildir")
    parser.add_argument("maildir", help="Pfad zur Maildir (z.B. ~/Mail)")
    parser.add_argument("recipient", nargs="?", help="GPG-Empfänger (E-Mail oder Key-ID), optional wenn --key gesetzt")
    parser.add_argument("--key", help="Key-ID oder Fingerprint (überschreibt recipient)")
    parser.add_argument("--dry-run", action="store_true", help="Nur anzeigen, nicht verschlüsseln")
    parser.add_argument("--subdir", help="Nur bestimmtes Unterverzeichnis (z.B. INBOX/cur)")
    args = parser.parse_args()

    gpg_recipient = args.key or args.recipient
    if not gpg_recipient:
        parser.error("recipient oder --key muss angegeben werden")

    root = Path(args.maildir).expanduser()
    if not root.exists():
        print(f"Fehler: {root} existiert nicht", file=sys.stderr)
        sys.exit(1)

    print(f"Maildir:    {root}")
    print(f"GPG-Key:    {gpg_recipient}")
    print(f"Dry-run:    {args.dry_run}")
    print()

    files = find_maildir_files(root, args.subdir)
    print(f"{len(files)} Dateien gefunden\n")

    stats = {"encrypted": 0, "skipped": 0, "error": 0, "dry_run": 0}

    for i, f in enumerate(files, 1):
        rel = f.relative_to(root)
        status = encrypt_file(f, gpg_recipient, args.dry_run)
        category = status.split(":")[0]
        stats[category] = stats.get(category, 0) + 1

        symbol = {"encrypted": "✓", "skipped": "·", "error": "✗", "dry_run": "~"}.get(category, "?")
        print(f"  [{i:4d}/{len(files)}] {symbol} {rel}  ({status})")

    print(f"\nFertig: {stats}")


if __name__ == "__main__":
    main()
