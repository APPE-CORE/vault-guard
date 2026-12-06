#!/usr/bin/env bash
# Dump a PostgreSQL database running in Docker into the snapshot.
# Enable: copy to your HOOKS_DIR and chmod +x. Adjust the container name.
set -euo pipefail
CONTAINER="${PG_CONTAINER:-postgres}"
docker exec "$CONTAINER" sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$SNAP/postgres.dump"
