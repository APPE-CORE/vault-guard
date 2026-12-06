#!/usr/bin/env bash
# Consistent copy of a live SQLite database (VACUUM INTO), safe while the app is running.
set -euo pipefail
DB="${SQLITE_DB:-/opt/app/data/state.db}"
python3 -c "import sqlite3,sys; sqlite3.connect(sys.argv[1]).execute('VACUUM INTO ?', (sys.argv[2],))" "$DB" "$SNAP/$(basename "$DB")"
