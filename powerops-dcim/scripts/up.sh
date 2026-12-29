#!/usr/bin/env bash
# Starts SQL Server and RabbitMQ, waits until both are healthy, then creates the database and app login.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/make-env.sh
docker compose up -d --wait --wait-timeout 180
docker compose exec -T sqlserver bash -c \
  '/opt/mssql-tools18/bin/sqlcmd -C -b -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -v APP_PASSWORD="$POWEROPS_APP_PASSWORD" -i /sql/init.sql'
echo "SQL Server and RabbitMQ are ready"
