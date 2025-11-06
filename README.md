# backup_restore solver

Tested on: Ubuntu 24.04 LTS

This folder contains a small toolkit to solve "backup_restore" challenge:
- `dump.py` — pulls the challenge JSON, decodes the base64 "dump" (gzip), writes `dump.sql`, can also query a local PostgreSQL DB and POST the solution.
- `run_flow.sh` — end-to-end Bash runner for Linux (installs prerequisites, runs dump, restores DB via psql, submits, cleans up a Docker Postgres container).
- `requirements.txt` — Python dependencies.

Permissions and how to run
- Preferred: run as root so the Linux script can install missing packages via apt automatically.
- Alternatively: if you don't want the script to install anything, run it as a user who can start Docker containers (the user is in the `docker` group) and ensure all prerequisites are already installed.

## What the flow does
1) Ensures required tools are present (Linux script can apt-install missing ones).
2) Starts a fresh Postgres container (Linux script uses raw `docker run`).
3) Runs `dump.py --mode dump --token <TOKEN>` to produce `dump.sql`.
4) Restores `dump.sql` into Postgres with `psql`.
5) Runs `dump.py --mode submit --token <TOKEN>` to POST the payload.
6) Cleans up the Postgres container.

## Requirements (tools and libraries)
If you are not on clean Ubuntu 24.04, make sure these are installed:

System tools:
- Docker Engine (provides the `docker` CLI)
- PostgreSQL client (`psql`) — package name: `postgresql-client`
- Python 3 and `pip3` — packages: `python3`, `python3-pip`

Python packages (installed via pip):
- `psycopg[binary] >= 3.1` (declared in `requirements.txt`)

Optional/used by older paths:
- `curl`, `ca-certificates` (only needed if you manually bootstrap pip)

## Linux (Ubuntu) usage
Run as root for auto-install, or as a docker-enabled user:

```
chmod +x run_flow.sh
./run_flow.sh -t "<ACCESS_TOKEN>" \
  [-n check-postgres] \
  [-i postgres:10] \
  [-H localhost] [-P 55432] [-U postgres] [-d postgres] [-W mypassword]
```

Notes:
- When run as root, the script will apt-install missing packages on Ubuntu (docker.io, postgresql-client, python3, python3-pip).
- It always recreates the Postgres container (fresh database each run) and removes it at the end.
- Default DB is exposed on host port 55432. Change with `-P` if the port is taken.

## Direct Python usage
From the repo root:

```
# Install Python deps
pip install -r requirements.txt

# Fetch and decode dump; writes dump.sql if gzip
python assessments/PressFire/dump.py --mode dump --token <ACCESS_TOKEN>

# Submit solution (queries local Postgres per hard-coded creds in dump.py)
python assessments/PressFire/dump.py --mode submit --token <ACCESS_TOKEN>
```

## Files
- `dump.py` — core logic (download+decode gzip to `dump.sql`, DB query + POST).
- `run_flow.sh` — Linux runner (raw Docker + psql flow).
- `requirements.txt` — Python deps.
