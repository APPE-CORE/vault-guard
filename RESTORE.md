# Restoring a vault-guard backup

Archives live in your private backup repository:

- `daily/1..7` - the last 7 days (with 7 slots, 1 = Monday ... 7 = Sunday)
- `weekly/w0..w3` - the last 4 weekly copies
- `LATEST.txt` - date and size of the latest run

## 1. Get the key file
You need the encryption key file used by the server (`KEY_FILE`). Keep an offline copy
(password manager + paper). Without it, archives cannot be decrypted.

## 2. Decrypt and extract
```bash
git clone git@github.com:YOUR_USER/YOUR_PRIVATE_BACKUP_REPO.git backups
./vault-guard.sh --config vault-guard.conf --restore backups/daily/3.*.tar.zst.gpg ./restore
# or by hand:
gpg --decrypt FILE.tar.zst.gpg | zstd -d | tar -xf -
```

## 3. What is inside `snap/`
- `files.tar` - the selected paths, stored with absolute paths (`tar -tf snap/files.tar`)
- hook artefacts, e.g. `postgres.dump` (`pg_restore -U <user> -d <db> --clean postgres.dump`)
  or `n8n-export/` (`n8n import:workflow --separate --input=n8n-export/workflows`)
- `crontab.txt`, `system.txt`

Extract selected paths back in place: `sudo tar -xpf snap/files.tar -P` (review first!).
