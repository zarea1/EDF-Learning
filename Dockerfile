# EDF Learning (FreeLingo) - single container: Next.js + FastAPI + PostgreSQL + Redis
FROM alpine:3.20 AS source
ARG SOURCE_URL=https://muse.ai/files/1488226891035824/3267036510158636/z42z5i4cjaf3ov4iyl3on5cx/EDF-Learning-FreeLingo.zip
ARG PATCH_URL=https://muse.ai/files/1488226891035824/29533521912941342/i2mxvc5zan8jhamk1y64tfdo/edf-patch.zip
RUN apk add --no-cache curl unzip \
    && curl -L -o /tmp/src.zip "$SOURCE_URL" \
    && unzip -q /tmp/src.zip -d /src \
    && mv /src/freelingo-src /src/app
    RUN curl -fL -o /tmp/patch.zip "$PATCH_URL" && unzip -o /tmp/patch.zip -d /src/app && unzip -l /tmp/patch.zip


FROM node:22-bookworm-slim AS frontend
WORKDIR /build
COPY --from=source /src/app/frontend/package.json /src/app/frontend/package-lock.json ./
COPY --from=source /src/app/frontend/scripts/ ./scripts/
RUN npm ci --no-audit --no-fund
COPY --from=source /src/app/frontend/ ./
# Append horizontal-overflow guard to frontend/src/app/globals.css (source is fetched from SOURCE_URL)
RUN test -f src/app/globals.css && printf '\nhtml{overflow-x:clip}\nbody{overflow-x:clip;max-width:100%%;margin-inline:auto}\nimg,video,table{max-width:100%%}\n' >> src/app/globals.css && tail -n 4 src/app/globals.css
COPY --from=source /src/app/messages/ ./messages/
RUN node scripts/copy-vad-models.js \
    && BACKEND_URL=http://127.0.0.1:8000 NODE_OPTIONS=--max-old-space-size=768 NEXT_TELEMETRY_DISABLED=1 npm run build


FROM python:3.14-slim
ENV PYTHONUNBUFFERED=1 NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 \
    HOME=/tmp PORT=7860 HOSTNAME=0.0.0.0 \
    BACKEND_URL=http://127.0.0.1:8000 \
    DATABASE_URL=postgresql+asyncpg://edf:edf@127.0.0.1:5432/edf \
    REDIS_URL=redis://127.0.0.1:6379/0 \
    COOKIE_SECURE=true EMAIL_ENABLED=false STRIPE_ENABLED=false \
    ALLOW_REGISTRATION=true FIRST_USER_IS_ADMIN=true \
    AUDIO_STORAGE_PATH=/tmp/audio UVICORN_WORKERS=1
COPY --from=frontend /build/package.json /tmp/frontend-package.json
RUN apt-get update && apt-get install -y --no-install-recommends \
    postgresql redis-server gcc libpq-dev curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=node:22-bookworm-slim /usr/local/bin/node /usr/local/bin/node
WORKDIR /app/backend
COPY --from=source /src/app/backend/requirements.txt /src/app/backend/constraints.txt ./
RUN python -m pip install --no-cache-dir -r requirements.txt
COPY --from=source /src/app/backend/ ./
COPY --from=frontend /build/public /app/frontend/public
COPY --from=frontend /build/.next/standalone /app/frontend/
COPY --from=frontend /build/.next/static /app/frontend/.next/static
RUN cat > /app/start.sh <<'EOS'
#!/bin/sh
set -e
export SECRET_KEY="${SECRET_KEY:-$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')}"
export APP_BASE_URL="${APP_BASE_URL:-https://${SPACE_HOST:-localhost}}"
export CORS_ORIGINS="${CORS_ORIGINS:-[\"https://${SPACE_HOST:-localhost}\"]}"
PGDATA=/tmp/pgdata; PGBIN=$(ls -d /usr/lib/postgresql/*/bin | head -1)
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  "$PGBIN/initdb" -D "$PGDATA" -U postgres --auth=trust >/dev/null
  "$PGBIN/pg_ctl" -D "$PGDATA" -o "-p 5432 -k /tmp" -l /tmp/pg.log start
  "$PGBIN/psql" -h /tmp -U postgres -c "CREATE USER edf PASSWORD 'edf';" -c "CREATE DATABASE edf OWNER edf;"
else
  "$PGBIN/pg_ctl" -D "$PGDATA" -o "-p 5432 -k /tmp" -l /tmp/pg.log start
fi
redis-server --port 6379 --daemonize yes --save '' --appendonly no --dir /tmp
mkdir -p /tmp/audio /app/backend/avatars /app/backend/tts_previews
cd /tmp && PYTHONPATH=/app/backend alembic -c /app/backend/alembic.ini upgrade head
cd /app/backend && uvicorn app.main:app --host 127.0.0.1 --port 8000 --workers "${UVICORN_WORKERS:-1}" &
exec node /app/frontend/server.js
EOS
RUN chmod +x /app/start.sh && mkdir -p /tmp/audio && chown -R 1000:1000 /app /tmp/audio
USER 1000
EXPOSE 7860
USER root
RUN useradd -m -u 1000 appuser
USER 1000
CMD ["/app/start.sh"]






USER root
RUN d=$(dirname "$(find /app/backend -name env.py -path '*alembic*' | head -n 1)"); echo "alembic dir: $d"; test -d "$d" && ln -sfn "$d" /app/alembic && ls -la /app/alembic
USER 1000



