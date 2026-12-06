# vault-guard

Encrypted, self-verifying server backups pushed to a private git repository, in a single Bash script.

## What and why

Small servers (a VPS running Docker stacks, n8n, a reverse proxy, a few scripts) often have
backups that sit on the same disk as the data, or none at all. vault-guard gives you an
off-site, encrypted, rotated backup with no extra infrastructure: a private GitHub (or any git)
repository is the storage, `gpg` is the encryption, and `cron` or a systemd timer is the scheduler.

Every night it:

1. runs optional **hooks** (database dumps, application exports) into a snapshot folder,
2. archives a **configurable list of paths** with exclusions,
3. compresses with **zstd** and encrypts with **gpg AES256** (symmetric key file),
4. **verifies** the archive by decrypting it and listing every entry, and checks required entries,
5. **rotates** copies (7 daily + 4 weekly by default),
6. pushes a **single force-pushed commit**, so the repository never grows beyond the current archives,
7. optionally sends **Telegram alerts** on failure and a weekly "all good" message.

## Features

- Path selection + tar exclude patterns in one config file
- Pre-backup hooks (`hooks.d/*.sh`) with ready-made examples: PostgreSQL in Docker, n8n export, live SQLite copy
- AES256 symmetric encryption, zstd multi-threaded compression
- Self-check after every run (decrypt + full listing + required entries), size ceiling for GitHub's 100 MB limit
- Rotation 7 daily / 4 weekly (configurable), orphan-commit force-push to keep the repo small
- `--dry-run`, `--no-push` (local only), `--verify ARCHIVE`, `--restore ARCHIVE DIR`
- Lock file (no overlapping runs), `LAST_OK` / `LAST_FAILED` markers for monitoring
- Optional Telegram notifications; cron and systemd timer examples

## Requirements

- Linux, Bash 4+
- `tar`, `zstd`, `gpg` (GnuPG 2.1+), `git`, `curl`, `flock` (util-linux)
- A private git repository and a deploy key with write access
- Docker only if you use the Docker hook examples

## Quick start

```bash
sudo git clone https://github.com/APPE-CORE/vault-guard.git /opt/vault-guard
cd /opt/vault-guard
cp vault-guard.conf.example vault-guard.conf      # edit paths, remote, key file

# 1. Encryption key (keep an offline copy!)
mkdir -p ~/.config/vault-guard && chmod 700 ~/.config/vault-guard
head -c 48 /dev/urandom | base64 > ~/.config/vault-guard/secret
chmod 600 ~/.config/vault-guard/secret

# 2. Deploy key for the private backup repo (add the .pub as a write-enabled deploy key)
ssh-keygen -t ed25519 -N "" -f ~/.ssh/vault-guard-deploy

# 3. Optional hooks
mkdir -p hooks.d && cp examples/hooks.d/10-postgres-dump.sh hooks.d/

# 4. Try it
./vault-guard.sh --config vault-guard.conf --dry-run
./vault-guard.sh --config vault-guard.conf --no-push     # local archive only
./vault-guard.sh --config vault-guard.conf               # full run

# 5. Schedule it
crontab -e        # see examples/crontab.example
# or: sudo cp examples/systemd/vault-guard.* /etc/systemd/system/ && sudo systemctl enable --now vault-guard.timer
```

## Configuration

All settings live in `vault-guard.conf` (Bash syntax). See `vault-guard.conf.example`.

| Setting | Default | Purpose |
|---|---|---|
| `NAME` | short hostname | Label in archive names and alerts |
| `BACKUP_PATHS` | - | Array of absolute paths to archive |
| `EXCLUDES` | - | Array of `tar --exclude` patterns |
| `REQUIRED_ENTRIES` | - | Entries that must appear in the archive listing |
| `HOOKS_DIR` | `./hooks.d` | Executable `*.sh` run before archiving; they write into `$SNAP` |
| `KEY_FILE` | `~/.config/vault-guard/secret` | Symmetric encryption key file (mode 600) |
| `GIT_REMOTE` / `GIT_BRANCH` | - / `main` | Private repository receiving the archives |
| `GIT_SSH_KEY` | empty | Deploy key used for the push |
| `DAILY_KEEP` / `WEEKLY_KEEP` / `WEEKLY_DAY` | 7 / 4 / 7 | Rotation |
| `ZSTD_LEVEL` / `MAX_SIZE_MB` | 19 / 95 | Compression and size ceiling |
| `STATE_DIR` | `~/.local/state/vault-guard` | Working copy, lock, status markers |
| `NOTIFY_ENV` / `NOTIFY_WEEKLY_OK` | `~/.config/vault-guard/notify.env` / 1 | Telegram alerts |
| `EXTRA_REPO_FILES` | - | Plain files copied into the repo (e.g. `RESTORE.md`) |

Telegram: copy `notify.env.example` to the `NOTIFY_ENV` path and set `TELEGRAM_BOT_TOKEN`
and `TELEGRAM_CHAT_ID`. Without that file, notifications are silently skipped.

Hooks receive `SNAP` (snapshot folder), `STAMP` and `NAME` in their environment.
A hook that exits non-zero fails the whole run (and alerts).

## Restore

See [RESTORE.md](RESTORE.md). In short:

```bash
./vault-guard.sh --config vault-guard.conf --restore daily/3.my-server-2026-01-07_0330.tar.zst.gpg ./restore
```

## Project structure

```
vault-guard.sh               main script
vault-guard.conf.example     configuration template
notify.env.example           Telegram settings template
RESTORE.md                   restore guide (can be copied into the backup repo)
examples/
  hooks.d/                   PostgreSQL, n8n and SQLite hook examples
  crontab.example            nightly cron line
  systemd/                   service + timer units
```

## Security notes

- Only encrypted archives leave the server; the key file never does. Store an offline copy of it.
- Use a dedicated deploy key scoped to the backup repository only.
- The backup repository must be **private**, even though its content is encrypted.

## License

MIT - Copyright (c) 2026 APPE-CORE. See [LICENSE](LICENSE).
