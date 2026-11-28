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

```
 browser
    │
    ▼
 web-service  (Next.js, :3000)       ── /api/* is proxied server-side ──┐
                                                                        ▼
                                                   api-service  (Express, :8086)
                                                                        │
                                                                        ▼
                                                   mongo-service (MongoDB StatefulSet, :27017)
                                                                        │
                                                             PersistentVolume for data
```

A few decisions worth explaining:

- **The browser only talks to the frontend.** Next.js rewrites `/api/*` to the backend (`API_INTERNAL_URL`, default `http://api-service:8086`), so the API doesn't need to be exposed publicly and there's no CORS trouble.
- **The API has proper health endpoints.** `/healthz` only checks that the process is alive. `/readyz` returns 503 until MongoDB is connected. That way Kubernetes won't send traffic to a pod that can't reach the database, but it also won't restart the pod just because Mongo is slow.
- **The API waits for Mongo.** An init container pings MongoDB before the API starts, which removes the crash-loop you'd otherwise see on a fresh deploy.
- **mongo-express** is included so I can poke at the data while learning. Don't expose it on anything public.

## Repo layout

```
client/        Next.js frontend (+ Dockerfile)
server/        Express API (+ Dockerfile)
kubernetes/    Plain manifests: namespace, secrets, configmap, PV/PVC, StatefulSet, deployments, services
kubernetes/notes-chart/   The same setup as a Helm chart
```

The plain manifests and the Helm chart deploy the same thing. I wrote the manifests first to understand each piece, then turned them into a chart.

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

I've been testing this on a local cluster (minikube or kind), but it should work on any cluster that has a default StorageClass.

### Option 1: Helm (recommended)

Copy the example values and fill in real secrets. `values.secret.yaml` is gitignored.

```bash
cp kubernetes/notes-chart/values.secret.example.yaml kubernetes/notes-chart/values.secret.yaml

helm install notes kubernetes/notes-chart -n notes --create-namespace \
  -f kubernetes/notes-chart/values.secret.yaml
```

If you'd rather manage secrets yourself (kubectl, Sealed Secrets, External Secrets, etc.), create them in the namespace first and use `values.prod.yaml`, which just references them by name:

```bash
helm upgrade --install notes kubernetes/notes-chart -n notes \
  -f kubernetes/notes-chart/values.prod.yaml
```

The comments at the top of `values.prod.yaml` list the keys each secret needs.

### Secrets from Infisical (current setup)

The secrets live in Infisical (EU cloud, project `k8s`, environment `dev`, folder `/`) and the
[Infisical secrets operator](https://infisical.com/docs/integrations/platforms/kubernetes/overview)
syncs them into `api-secrets`, `mongo-secrets` and `mongo-init-secrets` every 60s.
It authenticates with a Universal Auth machine identity (Viewer on the project is enough).

Store plain values in Infisical, not the base64 strings from a Kubernetes manifest.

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
helm upgrade --install notes-chart kubernetes/notes-chart -n notes \
  -f kubernetes/notes-chart/values.prod.yaml \
  -f kubernetes/notes-chart/values.infisical.yaml
```

Pods read secrets at startup, so after changing a value in Infisical restart them:
`kubectl rollout restart -n notes deploy,statefulset`.

### Option 2: plain manifests

```bash
kubectl apply -f kubernetes/namespace.yml
kubectl apply -f kubernetes/
```

Edit `kubernetes/secrets.yml` with your own values before doing this.

### Reaching the app

Both the frontend and the API are exposed as NodePorts:

| Service | Port   |
| ------- | ------ |
| Web     | 30080  |
| API     | 30086  |

On minikube the easiest way in is:

```bash
minikube service web-service -n notes
```

To check that everything came up:

```bash
kubectl get pods,svc,pvc -n notes
```

## Things I still want to do

- Put an Ingress in front instead of NodePorts
- Add a CI pipeline that builds, tags and pushes images on every commit
- Move secrets to Sealed Secrets or External Secrets
- Run MongoDB as a proper replica set
- Add HPA for the API and web deployments
- Set up some basic monitoring (Prometheus + Grafana)

## Credits

The original Notes App was built by [@Aryan3522](https://github.com/Aryan3522), with contributions from [@ShivangiSingh730](https://github.com/ShivangiSingh730). If you like the app itself, go give their repo a star.

## License

MIT. See [LICENSE](LICENSE).
