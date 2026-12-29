#!/usr/bin/env bash
# Starts everything in containers: databases, migrations, API, worker and web app on http://127.0.0.1:8080.
# Build the images first with build.sh in aws-images/powerops-dcim.
set -euo pipefail
cd "$(dirname "$0")/.."
for i in api worker web; do
  docker image inspect "powerops-$i:local" >/dev/null 2>&1 || { echo "Missing image powerops-$i:local. Run build.sh in aws-images/powerops-dcim first." >&2; exit 1; }
done
./scripts/up.sh
docker compose --profile app up -d --wait --wait-timeout 120 api worker web
echo "PowerOps is ready on http://127.0.0.1:8080"
