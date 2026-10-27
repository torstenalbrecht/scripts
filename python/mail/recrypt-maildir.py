#!/usr/bin/env python3
# recrypt-maildir.py
import base64
import email
import email.policy
import gnupg
import os
import re
import shutil
import time
from pathlib import Path

MAILDIR    = str(Path.home() / "Mail")
FAILED_DIR = str(Path.home() / "Mail-recrypt-failed")
NEW_KEY    = "1234567890"
GPG_HOME   = str(Path.home() / ".gnupg")
SLEEP      = 0.1

gpg = gnupg.GPG(gnupghome=GPG_HOME)
os.makedirs(FAILED_DIR, exist_ok=True)

PGP_RE = re.compile(
    rb"-----BEGIN PGP MESSAGE-----.*?-----END PGP MESSAGE-----",
    re.DOTALL
)


def find_pgp_block(raw_bytes):
    """PGP-Block in rohen Mail-Bytes finden."""
    m = PGP_RE.search(raw_bytes)
    return m.group(0).decode("ascii") if m else None


def replace_pgp_block(raw_bytes, new_encrypted):
    """PGP-Block in rohen Bytes ersetzen — kein MIME-Parsing nötig."""
    new_block = new_encrypted.strip().encode("ascii")
    result, count = PGP_RE.subn(new_block, raw_bytes)
    return result if count > 0 else None


def extract_plain_text(raw_bytes):
    """Klartext-Body extrahieren via email-Modul."""
    msg = email.message_from_bytes(raw_bytes)
    if msg.is_multipart():
        for part in msg.walk():
            ct = part.get_content_type()
            if ct == "text/plain":
                payload = part.get_payload(decode=True)
                if payload:
                    charset = part.get_content_charset() or "utf-8"
                    return payload.decode(charset, errors="replace")
            elif ct == "text/html":
                payload = part.get_payload(decode=True)
                if payload:
                    charset = part.get_content_charset() or "utf-8"
                    return payload.decode(charset, errors="replace")
    else:
        payload = msg.get_payload(decode=True)
        if payload:
            charset = msg.get_content_charset() or "utf-8"
            return payload.decode(charset, errors="replace")
    return None


def replace_plain_body(raw_bytes, new_encrypted):
    """
    Klartext-Body durch verschlüsselten ersetzen.
    Strategie: Header-Block behalten, Body komplett ersetzen.
    """
    # Header und Body trennen (erste Leerzeile)
    if b"\r\n\r\n" in raw_bytes:
        sep = b"\r\n\r\n"
    elif b"\n\n" in raw_bytes:
        sep = b"\n\n"
    else:
        return None

    idx = raw_bytes.index(sep)
    header_bytes = raw_bytes[:idx]
    new_body = new_encrypted.strip().encode("ascii")  # PGP armor ist immer ASCII

    # Header als bytes bearbeiten — kein decode/encode Roundtrip
    # Content-Transfer-Encoding entfernen
    header_bytes = re.sub(
        rb"(?im)^Content-Transfer-Encoding:[^\r\n]*(\r?\n[ \t][^\r\n]*)*\r?\n",
        b"",
        header_bytes
    )
    # Content-Type ersetzen oder hinzufügen
    if re.search(rb"(?im)^Content-Type:", header_bytes):
        header_bytes = re.sub(
            rb"(?im)^Content-Type:[^\r\n]*(\r?\n[ \t][^\r\n]*)*",
            b"Content-Type: text/plain; charset=utf-8",
            header_bytes
        )
    else:
        header_bytes += b"\nContent-Type: text/plain; charset=utf-8"

    return header_bytes + sep + new_body


def process_file(filepath):
    raw = Path(filepath).read_bytes()

    pgp_block = find_pgp_block(raw)

    if pgp_block:
        # Entschlüsseln
        decrypted = gpg.decrypt(pgp_block)
        if not decrypted.ok:
            return f"decrypt_failed: {decrypted.status}"

        # Re-encrypt
        reencrypted = gpg.encrypt(str(decrypted), NEW_KEY, always_trust=True, armor=True)
        if not reencrypted.ok:
            return f"reencrypt_failed: {reencrypted.status}"

        new_raw = replace_pgp_block(raw, str(reencrypted))
        if new_raw is None:
            return "replace_failed"

    else:
        # Klartext
        plaintext = extract_plain_text(raw)
        if not plaintext or not plaintext.strip():
            return "no_body"

        reencrypted = gpg.encrypt(plaintext.encode("utf-8"), NEW_KEY, always_trust=True, armor=True)
        if not reencrypted.ok:
            return f"encrypt_failed: {reencrypted.status}"

        new_raw = replace_plain_body(raw, str(reencrypted))
        if new_raw is None:
            return "replace_failed"

    Path(filepath).write_bytes(new_raw)
    return "ok"


def main():
    success = skipped = failed = 0

    for root, _, files in os.walk(MAILDIR):
        if "Mail.bak" in root or "Mail-recrypt-failed" in root:
            continue

        for fname in files:
            fpath = os.path.join(root, fname)

            if not os.path.isfile(fpath) or os.path.getsize(fpath) == 0:
                continue

            try:
                result = process_file(fpath)
            except Exception as e:
                result = f"exception: {e}"

            if result == "ok":
                success += 1
                print(f"OK: {fpath}")
                time.sleep(SLEEP)
            elif result == "no_body":
                skipped += 1
            else:
                failed += 1
                print(f"FAIL ({result}): {fpath}")
                rel = os.path.relpath(fpath, MAILDIR)
                dest = os.path.join(FAILED_DIR, rel)
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                shutil.copy2(fpath, dest)

    print(f"\nDone — OK: {success}  Skipped (kein Body): {skipped}  Failed: {failed}")
    print(f"Failed-Ordner: {FAILED_DIR}")


if __name__ == "__main__":
    main()
