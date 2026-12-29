# PowerOps DCIM infrastructure

Local dependencies for [the application](https://github.com/jeffrey3107/powerops-dcim). Nothing here touches the cloud.

- `./scripts/up.sh` starts SQL Server 2022 Developer on 127.0.0.1:14330 and RabbitMQ on 127.0.0.1:5672, then creates the database and the API's restricted login. Safe to run again.
- `./scripts/up-app.sh` does the same, then starts the whole app on http://127.0.0.1:8080. Build the [images](https://github.com/jeffrey3107/aws-images/tree/main/powerops-dcim) first.
- `docker compose --profile app stop` stops everything and keeps the data.

RabbitMQ has its own web page on http://127.0.0.1:15672. The user is `powerops` and the password is in `.env`.

`up.sh` writes random passwords to `.env`, which git ignores. If you delete `.env` but keep the data volume, the new admin password will not match the one stored in the volume.

Starting SQL Server accepts Microsoft's licence terms (`ACCEPT_EULA=Y`). Developer edition is not licensed for production. The image is x86-64 only and runs under emulation on Apple Silicon.
