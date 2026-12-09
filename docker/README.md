# node-pdf-parser: Docker deployment

Fastify + TypeScript API (this repo, `t-app`) for PDF text and table extraction (`pdf-parse`) and OCR (`tesseract.js`, `sharp`, `opencv-js`). spider-backend calls it through `TESSERACT_URL`.

| Route | Purpose |
|---|---|
| `GET /` | `{ root: true }`, used by the healthcheck |
| `POST /tesseract/pdf` | multipart `file` (max 5 MB): text, tables, info |
| `POST /tesseract/images` | multipart image: OCR (eng) |
| `POST /tesseract/mykad` | multipart image: MyKad detection + OCR (eng+msa) |

```
ALB :443 ──► EC2 :80 Traefik ──Host(renew-parser-api-uat.compasia.my)──► node-pdf-parser:3000
spider-app (same host, `web` network) ──► http://node-pdf-parser:3000   (no ALB hop)
```

## Files

| File | Purpose |
|---|---|
| `Dockerfile` | Two stages, `node:22-bookworm-slim` (Node 22 is required by sharp and pdf-parse): `npm ci`, `tsc`, prune dev deps. Runs as `node` on port 3000. `eng`/`msa.traineddata` are copied into `/app` so tesseract.js never downloads them at runtime. |
| `docker-compose.yml` | Service `node-pdf-parser`, Traefik labels, `web` network with alias `node-pdf-parser`. No host port. |
| `.env.example` | Template for the compose variables (`docker/.env.uat` / `.env.production`). |
| `deploy.sh` | Runs on the EC2: build, start, wait until healthy, keep the last 5 images for rollback. |
| `jenkins/deploy.sh` | Jenkins "Execute shell": rsync to the EC2, then SSH and run `deploy.sh`. |

The app needs **no env file**. The only config is the compose variables:

```dotenv
PARSER_HOST=renew-parser-api-uat.compasia.my
PARSER_MEM_LIMIT=1g
```

## Jenkins job

Same setup as the other apps (spider-backend, renewplus-op, etc.):

1. **Source Code Management**: Git, this repo. *Additional Behaviours* → *Check out to a sub-directory*: `node-pdf-parser`.
2. **Build Environment** → *Provide Configuration files*: managed file with the content above, Target `node-pdf-parser/docker/.env.uat`.
3. **Execute shell**:
   ```bash
   bash ./node-pdf-parser/docker/jenkins/deploy.sh
   ```
   Uses `SERVER_IP` (folder property), `DEPLOY_TARGET` (default `uat`) and `SERVER_DIR` (default `/home/ubuntu/rp-cam-project`). The code lands in `/home/ubuntu/rp-cam-project/node-pdf-parser`. The compose project is `rp-pdf-parser`.

## AWS / DNS

- Route 53: `renew-parser-api-uat.compasia.my` → the ALB.
- ALB listener 443: add a rule *Host header = renew-parser-api-uat.compasia.my* → forward to the same Traefik target group as the other apps (port 80).

## Point spider-backend at it

In spider-backend's app `.env` (managed file), pick one:

```dotenv
TESSERACT_URL=http://node-pdf-parser:3000                  # internal, recommended (spider-app is on `web`)
# TESSERACT_URL=https://renew-parser-api-uat.compasia.my   # via the ALB
```

No trailing slash: the code appends `/tesseract/pdf` and `/tesseract/images`. Then redeploy spider-backend, or run `php artisan config:cache` in the container.

## Security note

The API has **no authentication**. With a public hostname, anyone can upload files to it. If only spider-backend uses it, consider one of these:
- use only the internal URL and drop the ALB rule, or
- restrict the ALB rule by source IP, or
- add an API-key check in the app.

## Manual operations (on the EC2)

```bash
cd /home/ubuntu/rp-cam-project/node-pdf-parser/docker
export COMPOSE_PROJECT_NAME=rp-pdf-parser

./deploy.sh uat                       # build + deploy the current checkout
./deploy.sh images                    # list rollback targets
./deploy.sh rollback uat <image-tag>  # switch back without rebuilding

docker compose --env-file .env.uat logs -f --tail=200
curl -s -H 'Host: renew-parser-api-uat.compasia.my' http://127.0.0.1/          # via Traefik
curl -s -F file=@sample.pdf -H 'Host: renew-parser-api-uat.compasia.my' http://127.0.0.1/tesseract/pdf
```

## Notes

- The old setup published `6005:6005` with `container_name: ocr-node-app`. Both are gone. Stop the old container once the new one is healthy and spider points at the new URL: `docker rm -f ocr-node-app`.
- Uploads are limited to 5 MB by `@fastify/multipart` in `src/app.ts`. Traefik adds no body limit.
- Each OCR request starts tesseract workers in memory. If you see OOM kills (`docker inspect … --format '{{.State.OOMKilled}}'`), raise `PARSER_MEM_LIMIT`.
