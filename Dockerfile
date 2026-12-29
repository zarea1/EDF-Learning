# syntax=docker/dockerfile:1
FROM node:20-bookworm-slim
ARG SOURCE_URL=https://muse.ai/files/1488226891035824/3267036510158636/z42z5i4cjaf3ov4iyl3on5cx/EDF-Learning-FreeLingo.zip
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 NODE_OPTIONS=--max-old-space-size=768 PORT=7860 HOSTNAME=0.0.0.0 API_HOST=0.0.0.0 API_PORT=8000 UVICORN_WORKERS=1 PATH=/opt/venv/bin:$PATH
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip && rm -rf /var/lib/apt/lists/*
RUN curl -fL "$SOURCE_URL" -o /tmp/source.zip && unzip -q /tmp/source.zip -d /tmp/source && SRC="$(dirname "$(find /tmp/source -maxdepth 4 -name start.sh | head -n 1)")" && echo "Source root: $SRC" && ls -la "$SRC" && cp -a "$SRC"/. /app/ && rm -rf /tmp/source /tmp/source.zip && ls -la /app /app/apps/web
WORKDIR /app/apps/web
RUN if [ -f package-lock.json ]; then npm ci --no-audit --no-fund; else npm install --no-audit --no-fund; fi && npm run build && mkdir -p /app/apps/web-standalone/.next && cp -a /app/apps/web/.next/standalone/. /app/apps/web-standalone/ && cp -a /app/apps/web/public /app/apps/web-standalone/public && cp -a /app/apps/web/.next/static /app/apps/web-standalone/.next/static && rm -rf /app/apps/web/node_modules /app/apps/web/.next/cache /root/.npm
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends postgresql redis-server supervisor tini python3 python3-venv && rm -rf /var/lib/apt/lists/* && python3 -m venv /opt/venv && /opt/venv/bin/pip install --upgrade pip && /opt/venv/bin/pip install -r apps/api/requirements.txt && chmod +x /app/start.sh && mkdir -p /data/postgres /data/redis /var/log/supervisor /var/run/postgresql && chown -R postgres:postgres /data/postgres /var/run/postgresql && chown -R redis:redis /data/redis
EXPOSE 7860
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/bin/bash", "/app/start.sh"]
