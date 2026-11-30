# notes-on-k8s

A three-tier notes app (Next.js, Express and MongoDB) that I'm using to learn how to run a real application on Kubernetes.

The app is based on the open-source [Notes App](https://github.com/Aryan3522/Notes-App) by [@Aryan3522](https://github.com/Aryan3522) and [@ShivangiSingh730](https://github.com/ShivangiSingh730). I didn't write the frontend or the API from scratch. My work is mostly everything around them: Dockerfiles, Kubernetes manifests, a Helm chart, health checks, and the small code changes needed to make the app behave properly inside a cluster.

## What the app does

- Sign up and sign in (JWT based)
- Create, edit, delete and pin notes
- Group notes into folders
- Upload files to a folder (stored on Cloudinary, with metadata kept in MongoDB)
- Edit or delete your profile

## How it's put together

![Architecture diagram of notes-on-k8s: browser to ingress-nginx to the Next.js web and Express API, backed by a 3-member MongoDB replica set, with backup and restore jobs, Infisical-synced secrets and NFS storage](docs/architecture.png)

<details>
<summary>Text version</summary>

```
 browser
    │  http://notes.local
    ▼
 ingress-nginx
    │
    ▼
 web-service  (Next.js, :3000)       ── /api/* is proxied server-side ──┐
                                                                        ▼
                                                   api-service  (Express, :8086)
                                                                        │
                                                                        ▼
                                  MongoDB replica set "rs0" (StatefulSet, :27017)
                                  ┌──────────────┬──────────────┬──────────────┐
                                  │  mongodb-0   │  mongodb-1   │  mongodb-2   │
                                  │  PRIMARY     │  SECONDARY   │  SECONDARY   │
                                  │  PVC         │  PVC         │  PVC         │
                                  └──────────────┴──────────────┴──────────────┘
                                                                        │
                                          backup CronJob (mongodump) ──► backup PVC
```

</details>

A few decisions worth explaining:

- **The browser only talks to the frontend.** Next.js rewrites `/api/*` to the backend (`API_INTERNAL_URL`, default `http://api-service:8086`), so the API doesn't need to be exposed publicly and there's no CORS trouble.
- **The API has proper health endpoints.** `/healthz` only checks that the process is alive. `/readyz` returns 503 until MongoDB is connected. That way Kubernetes won't send traffic to a pod that can't reach the database, but it also won't restart the pod just because Mongo is slow.
- **The API waits for Mongo.** An init container pings MongoDB before the API starts, which removes the crash-loop you'd otherwise see on a fresh deploy.
- **MongoDB runs as a 3-member replica set.** One primary and two secondaries, so losing a pod means a failover instead of an outage. See [MongoDB replica set](#mongodb-replica-set).
- **Backups run on a schedule and restores are one command.** See [Backups and restore](#backups-and-restore).
- **mongo-express** is included so I can poke at the data while learning. Don't expose it on anything public.

## Repo layout

```
client/        Next.js frontend (+ Dockerfile)
server/        Express API (+ Dockerfile)
kubernetes/    Namespace, kind config, StorageClass
kubernetes/notes-chart/   Helm chart for the whole app
scripts/       rebuild.sh: one-command kind setup
docs/          Architecture diagram
```

## Running it locally (no Kubernetes)

You'll need Node.js and a MongoDB instance. A local Docker container works fine:

```bash
docker run -d --name mongo -p 27017:27017 mongo:8
```

**Backend:**

```bash
cd server
cp Config/.env.example Config/config.env   # then fill it in
npm install
npm run server
```

`config.env` needs these values:

```text
MONGODB_URI=mongodb://localhost:27017/notes
PORT=8086
SECRET=any-long-random-string
CLOUDINARY_CLOUD_NAME=...
CLOUDINARY_API_KEY=...
CLOUDINARY_API_SECRET=...
```

You only need the Cloudinary values if you want file uploads to work.

**Frontend:**

```bash
cd client
npm install
API_INTERNAL_URL=http://localhost:8086 npm run dev
```

Then open http://localhost:3000.

## Building the images

```bash
docker build -t <your-dockerhub-user>/notes-client:<tag> ./client
docker build -t <your-dockerhub-user>/notes-server:<tag> ./server
docker push <your-dockerhub-user>/notes-client:<tag>
docker push <your-dockerhub-user>/notes-server:<tag>
```

CI does this automatically (`.github/workflows/docker-publish.yml`): every push to `main` that
touches `client/` or `server/` builds the changed image(s) and pushes them tagged with the
7-character commit SHA and `latest`; a `v1.2.3` git tag pushes `1.2.3` and `1.2`. Pull requests
only build. It needs a repo variable `DOCKERHUB_USERNAME` and a secret `DOCKERHUB_TOKEN`
(a Docker Hub access token with Read & Write).

The chart currently points at `imbhaskar/notes-client` and `imbhaskar/notes-server`. Change `values.yaml` if you're pushing your own images.

## Deploying to Kubernetes

I've been testing this on a local kind cluster (`kubernetes/kind-config.yaml`: one control plane and two workers).

**Storage prerequisite:** the chart's volumes use the `nfs-csi` StorageClass, which needs the
[NFS CSI driver](https://github.com/kubernetes-csi/csi-driver-nfs) and an NFS share.
`scripts/rebuild.sh` installs the driver and the StorageClass for you. You only need an NFS server
on the host that exports the share to the kind Docker network:

```bash
sudo mkdir -p /srv/nfs/kubedata
echo '/srv/nfs/kubedata 172.16.0.0/12(rw,sync,no_subtree_check,no_root_squash)' | sudo tee -a /etc/exports
sudo exportfs -ra
```

`server:` in `kubernetes/storage/storage-class.yml` must be the kind network's gateway
(`docker network inspect kind`). On another cluster, apply the driver and that file yourself, or use
a different StorageClass by changing `mongodb.persistence.storageClass` and
`cronJob.persistence.storageClass` in `values.yaml`.

The StorageClass uses `reclaimPolicy: Retain`, so deleting a PVC (or `helm uninstall`) keeps the data
on the share. Delete the leftover PV yourself once you're sure you don't need it.

### Helm + Infisical

The chart creates no Secrets of its own. All app secrets come from Infisical, and the chart
references the synced Secrets (`api-secrets`, `mongo-secrets`, `mongo-init-secrets`) by name.

MongoDB storage comes from the StatefulSet's `volumeClaimTemplates` (`mongodb.persistence` in
`values.yaml`), so each replica set member gets its own PVC.

### Secrets from Infisical

The secrets live in Infisical (EU cloud, project `k8s`, environment `dev`, folder `/`) and the
[Infisical secrets operator](https://infisical.com/docs/integrations/platforms/kubernetes/overview)
syncs them into `api-secrets`, `mongo-secrets` and `mongo-init-secrets` every 60s.
It authenticates with a Universal Auth machine identity (Viewer on the project is enough).

Store plain values in Infisical, not the base64 strings from a Kubernetes manifest.

Keys the chart expects:

| Key | Used by | Notes |
| --- | ------- | ----- |
| `MONGODB_URI` | API | Replica set URI, see below |
| `SECRET` | API | JWT signing key |
| `PORT` | API | `8086` |
| `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET` | API | File uploads |
| `ME_CONFIG_MONGODB_ADMINUSERNAME`, `ME_CONFIG_MONGODB_ADMINPASSWORD` | MongoDB, jobs, mongo-express | MongoDB root user |
| `ME_CONFIG_MONGODB_URL` | mongo-express | Same form as `MONGODB_URI` |
| `ME_CONFIG_BASICAUTH_USERNAME`, `ME_CONFIG_BASICAUTH_PASSWORD` | mongo-express | Login for the UI |
| `MONGO_REPLICA_KEY` | MongoDB | Keyfile for member auth: `openssl rand -base64 756 \| tr -d '\n'` |

`MONGODB_URI` must list every member so the driver can find the primary and follow failovers
(release `notes-chart` in namespace `notes`):

```text
mongodb://USER:PASS@notes-chart-mongodb-0.mongo-headless.notes.svc.cluster.local:27017,notes-chart-mongodb-1.mongo-headless.notes.svc.cluster.local:27017,notes-chart-mongodb-2.mongo-headless.notes.svc.cluster.local:27017/notes?authSource=admin&replicaSet=rs0
```

On kind, `scripts/rebuild.sh` does everything: cluster, ingress-nginx, the operator, the
credentials Secret and the Helm release:

```bash
INFISICAL_CLIENT_ID=... INFISICAL_CLIENT_SECRET=... scripts/rebuild.sh --fresh   # new cluster
scripts/rebuild.sh                                                               # re-apply
```

By hand, on any cluster with the operator installed:

```bash
kubectl create secret generic infisical-credentials -n notes \
  --from-literal=clientId=... --from-literal=clientSecret=...
helm upgrade --install notes-chart kubernetes/notes-chart -n notes
```

Pods read secrets at startup, so after changing a value in Infisical restart them:
`kubectl rollout restart -n notes deploy,statefulset`.

### MongoDB replica set

MongoDB runs as replica set `rs0` with 3 members (`mongodb.replicas`). Member 0 has priority 2, so it
is the primary whenever it's healthy, and the other two are secondaries.

How it fits together:

- **`mongo-headless`** (headless Service) gives each member a stable DNS name,
  `notes-chart-mongodb-N.mongo-headless.notes.svc.cluster.local`. `mongo-service` (ClusterIP) is
  still there for the API's wait-for-mongo init container and mongo-express.
- **Keyfile auth.** Members authenticate to each other with `MONGO_REPLICA_KEY`. An init container
  copies it into an `emptyDir` with mode `0400`, because mongod refuses a keyfile that others can read.
- **`mongodb-rs-init` Job** (Helm post-install/post-upgrade hook) waits for every member, runs
  `rs.initiate()` the first time, adds any missing members after a scale-up, and finishes once a
  primary is elected. It's safe to run again.
- **PodDisruptionBudget** allows only one member down at a time during node drains.
- **Resources:** each member requests 250m CPU / 1Gi and is limited to 1 CPU / 1Gi, with the
  WiredTiger cache capped at 0.25 GB (`mongodb.wiredTigerCacheSizeGB`). Raise both together.

Check the replica set:

```bash
kubectl -n notes logs job/notes-chart-mongodb-rs-init     # right after an install/upgrade
kubectl -n notes exec notes-chart-mongodb-0 -c mongodb -- sh -c \
  'mongosh --quiet -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" \
   --authenticationDatabase admin --eval "rs.status().members.forEach(m => print(m.name, m.stateStr))"'
```

To test failover, delete the primary with `kubectl -n notes delete pod notes-chart-mongodb-0`. A
secondary takes over, and pod 0 becomes primary again once it's back.

### Backups and restore

**Backups.** The `notes-chart-backup` CronJob runs `mongodump` every 5 minutes (`cronJob.schedule`)
and writes `backup-<timestamp>.gz` to the `notes-chart-backup-pvc` volume. It reads from a secondary
so the primary isn't loaded, includes `--oplog` for a consistent snapshot, and deletes archives older
than `cronJob.retentionMinutes` (default 1440, one day).

Take a backup right now:

```bash
kubectl -n notes create job backup-$(date +%s) --from=cronjob/notes-chart-backup
```

**Restore.** `notes-chart-restore` is a suspended CronJob that never runs on its own. You trigger it
by hand. Before it restores anything it dumps the current data to `pre-restore-<timestamp>.gz`, so a
bad restore can be undone.

```bash
# Restore the newest backup (only the "notes" database)
kubectl -n notes create job restore-$(date +%s) --from=cronjob/notes-chart-restore

# Restore a specific archive, or everything including users
kubectl -n notes create job restore-$(date +%s) --from=cronjob/notes-chart-restore \
    --dry-run=client -o yaml \
  | kubectl set env --local -f - RESTORE_ARCHIVE=backup-20261130-073001.gz RESTORE_MODE=full -o yaml \
  | kubectl -n notes apply -f -
```

| `RESTORE_MODE` | What it restores |
| -------------- | ---------------- |
| `db` (default) | Only `restore.database` (`notes`). Admin users are left alone. |
| `full` | Every database in the archive, including users, with `--oplogReplay`. |

There are two modes because `mongorestore` can't combine `--oplogReplay` with `--nsInclude`. The
retention cleanup never deletes `pre-restore-*` files, so remove old ones by hand.

### Reaching the app

The app is served through ingress-nginx at **http://notes.local**. Point that name at your machine
once:

```bash
echo '127.0.0.1 notes.local' | sudo tee -a /etc/hosts
```

On kind, `kubernetes/kind-config.yaml` maps ports 80 and 443 to the host. Next.js proxies `/api/*` to
the API, so you only need the one host.

The web (30080) and API (30086) Services are also still exposed as NodePorts, which is handy for
debugging the API directly.

To check that everything came up:

```bash
kubectl get pods,svc,ingress,pvc -n notes
```

## Things I still want to do

- [x] Put an Ingress in front instead of NodePorts
- [x] Add a CI pipeline that builds, tags and pushes images on every commit
- [x] Run MongoDB as a proper replica set
- [ ] Add HPA for the API and web deployments
- [ ] Set up some basic monitoring (Prometheus + Grafana)

## Credits

The original Notes App was built by [@Aryan3522](https://github.com/Aryan3522), with contributions from [@ShivangiSingh730](https://github.com/ShivangiSingh730). If you like the app itself, go give their repo a star.

## License

MIT. See [LICENSE](LICENSE).
