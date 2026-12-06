#!/usr/bin/env bash
# Export all n8n workflows (and encrypted credentials) from an n8n Docker container.
# Enable: copy to your HOOKS_DIR and chmod +x.
set -euo pipefail
CONTAINER="${N8N_CONTAINER:-n8n}"
docker exec "$CONTAINER" sh -c 'rm -rf /tmp/vg-exp && mkdir -p /tmp/vg-exp/workflows /tmp/vg-exp/credentials \
  && n8n export:workflow --all --backup --output=/tmp/vg-exp/workflows >/dev/null 2>&1 \
  && { n8n export:credentials --all --backup --output=/tmp/vg-exp/credentials >/dev/null 2>&1 || true; }'
docker cp -q "$CONTAINER":/tmp/vg-exp "$SNAP/n8n-export"
docker exec "$CONTAINER" rm -rf /tmp/vg-exp
