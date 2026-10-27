#!/usr/bin/env python3
# recrypt-maildir.py
import email
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

MAILDIR    = str(Path.home() / "Mail")
FAILED_DIR = str(Path.home() / "Mail-recrypt-failed")
GPG_HOME   = str(Path.home() / ".gnupg")
KEY_FILE   = str(Path.home() / ".gnupg/mailkey.asc")  # Public Key Datei
SLEEP      = 0.1

os.makedirs(FAILED_DIR, exist_ok=True)

PGP_RE = re.compile(
    rb"-----BEGIN PGP MESSAGE-----.*?-----END PGP MESSAGE-----",
    re.DOTALL
)


def gpg_decrypt(ciphertext: str) -> tuple:
    result = subprocess.run(
        ["gpg", "--batch", "--yes", "--decrypt",
         "--homedir", GPG_HOME,
         "--try-all-secrets"],
        input=ciphertext.encode("utf-8"),
        capture_output=True
    )
    if result.returncode != 0:
        return "", result.stderr.decode(errors="replace")
    return result.stdout.decode("utf-8", errors="replace"), None


def gpg_encrypt(plaintext: bytes) -> tuple:
    result = subprocess.run(
        ["gpg", "--batch", "--yes", "--armor", "--encrypt",
         "--homedir", GPG_HOME,
         "--recipient-file", KEY_FILE,
         "--trust-model", "always"],
        input=plaintext,
        capture_output=True
    )
    if result.returncode != 0:
        return "", result.stderr.decode(errors="replace")
    return result.stdout.decode("ascii"), None


def find_pgp_block(raw: bytes):
    m = PGP_RE.search(raw)
    return m.group(0).decode("ascii") if m else None


def replace_pgp_block(raw: bytes, new_encrypted: str):
    new_block = new_encrypted.strip().encode("ascii")
    result, count = PGP_RE.subn(new_block, raw)
    return result if count > 0 else None


def extract_plain_text(raw: bytes):
    msg = email.message_from_bytes(raw)
    if msg.is_multipart():
        for part in msg.walk():
            ct = part.get_content_type()
            if ct in ("text/plain", "text/html"):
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


def replace_plain_body(raw: bytes, new_encrypted: str):
    if b"\r\n\r\n" in raw:
        sep = b"\r\n\r\n"
    elif b"\n\n" in raw:
        sep = b"\n\n"
    else:
        return None

    idx = raw.index(sep)
    header_bytes = raw[:idx]
    new_body = new_encrypted.strip().encode("ascii")

    header_bytes = re.sub(
        rb"(?im)^Content-Transfer-Encoding:[^\r\n]*(\r?\n[ \t][^\r\n]*)*\r?\n",
        b"", header_bytes
    )
    if re.search(rb"(?im)^Content-Type:", header_bytes):
        header_bytes = re.sub(
            rb"(?im)^Content-Type:[^\r\n]*(\r?\n[ \t][^\r\n]*)*",
            b"Content-Type: text/plain; charset=utf-8",
            header_bytes
        )
    else:
        header_bytes += b"\nContent-Type: text/plain; charset=utf-8"

    return header_bytes + sep + new_body


def process_file(filepath: str) -> str:
    raw = Path(filepath).read_bytes()
    pgp_block = find_pgp_block(raw)

    if pgp_block:
        plaintext, err = gpg_decrypt(pgp_block)
        if err:
            return f"decrypt_failed: {err.strip()}"

        encrypted, err = gpg_encrypt(plaintext.encode("utf-8"))
        if err:
            return f"reencrypt_failed: {err.strip()}"

        new_raw = replace_pgp_block(raw, encrypted)
        if new_raw is None:
            return "replace_failed"

    else:
        plaintext = extract_plain_text(raw)
        if not plaintext or not plaintext.strip():
            return "no_body"

        encrypted, err = gpg_encrypt(plaintext.encode("utf-8"))
        if err:
            return f"encrypt_failed: {err.strip()}"

        new_raw = replace_plain_body(raw, encrypted)
        if new_raw is None:
            return "replace_failed"

    Path(filepath).write_bytes(new_raw)
    return "ok"


def check_keyfile():
    if not Path(KEY_FILE).exists():
        print(f"[!] Key-Datei nicht gefunden: {KEY_FILE}")
        print(f"    Exportieren mit:")
        print(f"    gpg --export --armor 0BCEC62CD723D34E80D8D693325508E486659ED1 > {KEY_FILE}")
        import sys; sys.exit(1)
    print(f"[i] Key-Datei: {KEY_FILE}")


def main():
    check_keyfile()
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
