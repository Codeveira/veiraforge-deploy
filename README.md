# veiraforge-deploy

Runs [VeiraForge](https://veiraforge.com), self-hosted CI/CD, with Docker
Compose: Postgres, the server (webhooks, dashboard, API) and a worker that
runs the pipelines.

```sh
cp .env.example .env && chmod 600 .env   # fill it in: each setting is explained there
make doctor            # checks .env and this host, changes nothing
make up-release        # starts the images published to ghcr.io (IMAGE_TAG)
make user-create EMAIL=you@example.com PASSWORD='a long password' ADMIN=1
```

Forgot the password of the only admin? `make user-reset EMAIL=you@example.com`
asks for a new one, sets it, unlocks the login and ends its sessions (it's
in the audit log). A lost phone: `veiraforge 2fa disable-user -id ID` in the
container (`make psql` or `veiraforge user list` shows the ID).

`make up` builds the images from a `../veiraforge` checkout instead. The
dashboard listens on `127.0.0.1:8400`; put a reverse proxy with HTTPS in
front of it, and set `VEIRAFORGE_TRUST_PROXY_HOPS=1` in `.env` so the audit
log and the login limit (20 failed logins per address in 10 minutes) see
people's addresses, not the proxy's.

| Command | What it does |
|---|---|
| `make doctor` | checks `.env`, Docker, the published images and (stack running) the database role |
| `make up-release` / `make deploy-release` | start / move to the published images of `IMAGE_TAG` (`deploy-release` backs up first; `SKIP_BACKUP=1` skips it) |
| `make up` / `make deploy` | the same, building from `../veiraforge` (`deploy` backs up first too, once the database runs) |
| `make ps`, `make logs` | how the services are doing (`SERVICE=worker make logs`) |
| `make backup` | dumps the database to `./backup`; `BACKUP_KEEP` in `.env` keeps only the newest N (empty: all) |
| `make restore FILE=backup/veiraforge-….sql` | puts a dump back: asks you to type `restore`, dumps the current database first, stops the server and workers, replaces the database, starts them again |
| `make psql` | a psql shell on the bundled Postgres |
| `make user-reset EMAIL=…` | sets a new password for a login (asks for it), unlocks it and ends its sessions |
| `make rotate-master-key` | stops veiraforge and the worker, re-encrypts every stored secret under a new `VEIRAFORGE_MASTER_KEY` and prints it: put it in `.env`, then start the stack again |
| `make encrypt-secrets` | after setting `VEIRAFORGE_MASTER_KEY` on an install that ran without one: encrypts the secrets saved before it (stops veiraforge and the worker; start the stack again after) |
| `make help` | every target |

Installed before the database got an app role that isn't a superuser?
`./drop-db-superuser.sh` switches an existing one over: `veiraforge` keeps
the database and everything in it but stops being the cluster superuser,
so a hole at the SQL level can't run programs in the postgres container.
Back up first and stop everything but `postgres` (the script says how);
running it twice is harmless.

Steps in their own container images (`image:`, `services:`) need the
overlay in `docker-compose.containers.yml`; read it first, it hands the
worker the Docker socket.

`kubernetes/worker.yaml` runs a worker in a Kubernetes cluster instead,
each step as a pod of its own (`-container-runtime kubernetes`). Tested on
Kubernetes 1.37 with the cluster's default ReadWriteOnce storage class.

`monitoring/alerts.yml` has Prometheus alert rules (server down, no worker
online, a run queued over 15 minutes, a worker offline, many failed logins,
a security alerts webhook that stopped taking alerts), for a Prometheus
scraping `/metrics` with `VEIRAFORGE_METRICS_TOKEN`; the scrape config is at
its top. Or run the bundled Prometheus and Grafana, with a ready-made
dashboard: set `VEIRAFORGE_METRICS_TOKEN` and `GRAFANA_ADMIN_PASSWORD` in
`.env`, then

```sh
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d
```

Grafana is at http://localhost:3001, Prometheus at http://localhost:9090
(both on 127.0.0.1 only).

The full guide, with webhooks for every platform, upgrades and backups:
<https://veiraforge.com/docs/install/>.
