#!/usr/bin/env python3
# clear-imap.py — löscht ALLE Mails auf dem Server
import imaplib
import getpass

IMAP_HOST = "imap.example.com"
IMAP_PORT = 993
IMAP_USER = "mail@example.com"

password = getpass.getpass(f"IMAP Passwort für {IMAP_USER}: ")
imap = imaplib.IMAP4_SSL(IMAP_HOST, IMAP_PORT)
imap.login(IMAP_USER, password)

_, folders = imap.list()
for f in folders:
    folder = f.decode().split('"/"')[-1].strip().strip('"')
    try:
        imap.select(f'"{folder}"')
        _, data = imap.search(None, "ALL")
        msg_ids = data[0].split()
        if not msg_ids:
            continue
        print(f"[{folder}] {len(msg_ids)} Mails löschen...")
        imap.store("1:*", "+FLAGS", "\\Deleted")
        imap.expunge()
        print(f"  ✓ gelöscht")
    except Exception as e:
        print(f"  [!] Fehler in {folder}: {e}")

imap.logout()
print("\nServer geleert.")
