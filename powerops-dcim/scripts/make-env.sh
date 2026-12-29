#!/usr/bin/env bash
# Writes .env with random local passwords. Adds settings that are missing and never changes existing ones.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
touch .env
pw() { echo "Aa1_$(openssl rand -hex 16)"; }
add() { grep -q "^$1=" .env || { printf '%s=%s\n' "$1" "$2" >> .env; echo "added $1 to .env"; }; }
add MSSQL_PORT 14330
add MSSQL_SA_PASSWORD "$(pw)"
add POWEROPS_APP_PASSWORD "$(pw)"
add RABBITMQ_PORT 5672
add RABBITMQ_PASSWORD "$(pw)"
