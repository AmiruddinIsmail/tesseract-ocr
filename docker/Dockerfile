# node-pdf-parser (t-app): Fastify + TypeScript service for PDF text/table
# extraction (pdf-parse) and OCR (tesseract.js + sharp + opencv-js).
#
# Built on the target EC2 (arm64) by docker/deploy.sh. Node 22 is required:
# sharp needs >= 20.9 and pdf-parse >= 22.3.

# --- Build stage -------------------------------------------------------------
FROM node:22-bookworm-slim AS build

WORKDIR /app

COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm \
    npm ci --no-audit --no-fund

COPY tsconfig.json ./
COPY src ./src
RUN npm run build:ts \
    && npm prune --omit=dev --no-audit --no-fund


# --- Runtime stage -----------------------------------------------------------
FROM node:22-bookworm-slim

ARG APP_VERSION=dev
ENV NODE_ENV=production \
    APP_VERSION=${APP_VERSION} \
    TZ=Asia/Kuala_Lumpur \
    FASTIFY_ADDRESS=0.0.0.0 \
    FASTIFY_PORT=3000

WORKDIR /app

# Files stay root-owned (read-only for the app user).
COPY --from=build /app/package.json ./
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
# tesseract.js looks for <lang>.traineddata in its cachePath, which defaults to
# the working directory (/app). With the files here it never downloads them
# from the jsdelivr CDN at runtime and never needs to write to disk.
COPY eng.traineddata msa.traineddata ./

USER node
EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD node -e "fetch('http://127.0.0.1:3000/').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["node_modules/.bin/fastify", "start", "-l", "info", "dist/app.js"]
