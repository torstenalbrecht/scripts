#!/usr/bin/env python3
"""
encrypt-imap.py
Verschlüsselt alle Mails direkt im IMAP-Postfach mit einem GPG Public Key.
- Bereits verschlüsselte Mails: entschlüsseln + neu verschlüsseln
- Klartext-Mails: direkt verschlüsseln
- Fehler: Mail in ERROR_FOLDER verschieben
"""

import imaplib
import email
import getpass
import sys
import re
import time
import subprocess
from pathlib import Path

# ── Config ────────────────────────────────────────────────────────────────────
IMAP_HOST    = "imap.example.com"
IMAP_PORT    = 993
IMAP_USER    = "mail@torstenalbrecht.com"
GPG_HOME     = str(Path.home() / ".gnupg")
KEY_FILE     = str(Path.home() / ".gnupg/mailkey.asc")
ERROR_FOLDER = "INBOX.EncryptFailed"
SLEEP        = 0.05
# ─────────────────────────────────────────────────────────────────────────────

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
         "--trust-model", "always",
         "--no-throw-keyids"],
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


def process_mail(raw: bytes) -> tuple:
    pgp_block = find_pgp_block(raw)

    if pgp_block:
        plaintext, err = gpg_decrypt(pgp_block)
        if err:
            return None, f"decrypt_failed: {err.strip()}"

        encrypted, err = gpg_encrypt(plaintext.encode("utf-8"))
        if err:
            return None, f"reencrypt_failed: {err.strip()}"

        new_raw = replace_pgp_block(raw, encrypted)
        if new_raw is None:
            return None, "replace_failed"
        return new_raw, None

    else:
        plaintext = extract_plain_text(raw)
        if not plaintext or not plaintext.strip():
            return None, "skip"

        encrypted, err = gpg_encrypt(plaintext.encode("utf-8"))
        if err:
            return None, f"encrypt_failed: {err.strip()}"

        new_raw = replace_plain_body(raw, encrypted)
        if new_raw is None:
            return None, "replace_failed"
        return new_raw, None


def ensure_folder(imap, folder):
    _, folders = imap.list()
    existing = [f.decode().split('"/"')[-1].strip().strip('"') for f in folders]
    if folder.strip('"') not in existing:
        imap.create(folder)
        print(f"[+] Ordner erstellt: {folder}")


def move_to_error(imap, msg_id, raw, reason):
    result = imap.append(ERROR_FOLDER, None, None, raw)
    if result[0] == "OK":
        imap.store(msg_id, "+FLAGS", "\\Deleted")
        print(f"  → {ERROR_FOLDER} ({reason})")
    else:
        print(f"  [!] Fehler beim Verschieben: {result}")


def process_folder(imap, folder, dry_run):
    res = imap.select(f'"{folder}"')
    if res[0] != "OK":
        print(f"  [!] Kann Ordner nicht öffnen: {folder}")
        return

    _, data = imap.search(None, "ALL")
    msg_ids = data[0].split()
    if not msg_ids:
        return

    print(f"\n[{folder}] {len(msg_ids)} Mails")
    success = skipped = failed = 0

    for msg_id in msg_ids:
        try:
            status, raw_data = imap.fetch(msg_id, "(RFC822 FLAGS)")
        except Exception as e:
            print(f"  [!] fetch error {msg_id.decode()}: {e}")
            failed += 1
            continue

        if not raw_data or raw_data[0] is None or not isinstance(raw_data[0], tuple):
            failed += 1
            continue

        try:
            raw       = raw_data[0][1]
            flags_str = raw_data[0][0].decode()
            flags     = imaplib.ParseFlags(flags_str.encode())
        except (IndexError, AttributeError) as e:
            print(f"  [!] parse error {msg_id.decode()}: {e}")
            failed += 1
            continue

        try:
            new_raw, error = process_mail(raw)
        except Exception as e:
            new_raw, error = None, f"exception: {e}"

        if error == "skip":
            skipped += 1
            continue

        if error:
            failed += 1
            print(f"  ✗ {msg_id.decode()} — {error}")
            if not dry_run:
                move_to_error(imap, msg_id, raw, error)
            else:
                print(f"  [DRY RUN] würde verschieben: {msg_id.decode()}")
            continue

        if dry_run:
            print(f"  [DRY RUN] würde verschlüsseln: {msg_id.decode()}")
            success += 1
            continue

        flag_str = " ".join(
            f.decode() if isinstance(f, bytes) else f for f in flags
        )
        imap.append(f'"{folder}"', flag_str, None, new_raw)
        imap.store(msg_id, "+FLAGS", "\\Deleted")
        success += 1
        time.sleep(SLEEP)

    imap.expunge()
    print(f"  ✓ {success} verschlüsselt  ⊘ {skipped} übersprungen  ✗ {failed} Fehler")


def list_folders(imap):
    _, folders = imap.list()
    names = []
    for f in folders:
        name = f.decode().split('"/"')[-1].strip().strip('"')
        if name != ERROR_FOLDER.strip('"'):
            names.append(name)
    return names


def check_keyfile():
    if not Path(KEY_FILE).exists():
        print(f"[!] Key-Datei nicht gefunden: {KEY_FILE}")
        print(f"    Exportieren mit:")
        print(f"    gpg --export --armor FINGERPRINT > {KEY_FILE}")
        sys.exit(1)
    print(f"[i] Key-Datei: {KEY_FILE}")


def main():
    check_keyfile()
    imap_pass = getpass.getpass(f"IMAP Passwort für {IMAP_USER}: ")
    dry_run   = "--dry-run" in sys.argv

    if dry_run:
        print("=== DRY RUN — keine Änderungen ===\n")

    imap = imaplib.IMAP4_SSL(IMAP_HOST, IMAP_PORT)
    imap.login(IMAP_USER, imap_pass)

    if not dry_run:
        ensure_folder(imap, ERROR_FOLDER)

    folders = list_folders(imap)
    print(f"Ordner: {folders}")

    for folder in folders:
        try:
            process_folder(imap, folder, dry_run)
        except Exception as e:
            print(f"[!] Fehler in '{folder}': {e}")

    imap.logout()
    print(f"\nFertig. Fehlerhafte Mails: {ERROR_FOLDER}")


if __name__ == "__main__":
    main()
