# syntax=docker/dockerfile:1
FROM node:20-bookworm-slim AS frontend-builder
ARG SOURCE_URL=https://muse.ai/files/1488226891035824/3267036510158636/z42z5i4cjaf3ov4iyl3on5cx/EDF-Learning-FreeLingo.zip
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip && rm -rf /var/lib/apt/lists/*
RUN curl -fL "$SOURCE_URL" -o /tmp/source.zip && unzip -q /tmp/source.zip -d /tmp/source && cp -a /tmp/source/. /app/
WORKDIR /app/apps/web
RUN if [ -f package-lock.json ]; then npm ci --no-audit --no-fund; else npm install --no-audit --no-fund; fi && npm run build

FROM python:3.12-slim-bookworm
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 NODE_ENV=production PORT=7860 HOSTNAME=0.0.0.0 API_HOST=0.0.0.0 API_PORT=8000 UVICORN_WORKERS=1
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl gnupg postgresql redis-server supervisor tini && curl -fsSL https://deb.nodesource.com/setup_20.x | bash - && apt-get install -y --no-install-recommends nodejs && rm -rf /var/lib/apt/lists/*
COPY --from=frontend-builder /app /app
COPY --from=frontend-builder /app/apps/web/.next/standalone ./apps/web-standalone
COPY --from=frontend-builder /app/apps/web/public ./apps/web-standalone/public
COPY --from=frontend-builder /app/apps/web/.next/static ./apps/web-standalone/.next/static
RUN python -m pip install --upgrade pip && pip install -r apps/api/requirements.txt && chmod +x /app/start.sh && mkdir -p /data/postgres /data/redis /var/log/supervisor /var/run/postgresql && chown -R postgres:postgres /data/postgres /var/run/postgresql && chown -R redis:redis /data/redis
EXPOSE 7860
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/bin/bash", "/app/start.sh"]
