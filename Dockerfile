# EDF Learning (FreeLingo) - single container: Next.js + FastAPI + PostgreSQL + Redis
FROM alpine:3.20 AS source
ARG SOURCE_URL=https://muse.ai/files/1488226891035824/3267036510158636/z42z5i4cjaf3ov4iyl3on5cx/EDF-Learning-FreeLingo.zip
ARG PATCH_URL=https://muse.ai/files/1488226891035824/1558892122728182/zxtkiawi6vpljqy47breiy8d/edf-patch.zip
RUN apk add --no-cache curl unzip git \
    && curl -L -o /tmp/src.zip "$SOURCE_URL" \
    && unzip -q /tmp/src.zip -d /src \
    && mv /src/freelingo-src /src/app
    RUN curl -fL -o /tmp/patch.zip "$PATCH_URL" && unzip -o /tmp/patch.zip -d /src/app && unzip -l /tmp/patch.zip
# Fixes kept in this repository, applied on top of the downloaded source.
COPY overlay/edf-fix.patch /tmp/edf-fix.patch
RUN cd /src/app && git apply --verbose /tmp/edf-fix.patch
COPY overlay/edf-hardening.patch /tmp/edf-hardening.patch
RUN cd /src/app && git apply --verbose /tmp/edf-hardening.patch
COPY overlay/edf-theme.css /tmp/edf-theme.css
RUN cat /tmp/edf-theme.css >> /src/app/frontend/src/app/globals.css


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


# trixie ships PostgreSQL 17; a major upgrade needs a dump/restore of /data/pgdata.
FROM python:3.14-slim-trixie
ENV PYTHONUNBUFFERED=1 NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 \
    HOME=/tmp PORT=7860 HOSTNAME=0.0.0.0 \
    BACKEND_URL=http://127.0.0.1:8000 \
    DATABASE_URL=postgresql+asyncpg://edf:edf@127.0.0.1:5432/edf \
    REDIS_URL=redis://127.0.0.1:6379/0 \
    COOKIE_SECURE=true EMAIL_ENABLED=false STRIPE_ENABLED=false \
    ALLOW_REGISTRATION=true FIRST_USER_IS_ADMIN=true \
    AUDIO_STORAGE_PATH=/data/audio UVICORN_WORKERS=1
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
# The Railway volume is mounted root-owned: take ownership, then drop to appuser.
if [ "$(id -u)" = 0 ]; then
  mkdir -p /data && chown -R appuser:appuser /data
  exec setpriv --reuid=appuser --regid=appuser --init-groups "$0"
fi
# Users, progress and the session key live in /data. Without a volume it is ephemeral.
umask 077
mkdir -p /data/audio /data/avatars
[ -s /data/secret_key ] || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > /data/secret_key
export SECRET_KEY="${SECRET_KEY:-$(cat /data/secret_key)}"
export APP_BASE_URL="${APP_BASE_URL:-https://${SPACE_HOST:-localhost}}"
export CORS_ORIGINS="${CORS_ORIGINS:-[\"https://${SPACE_HOST:-localhost}\"]}"
PGDATA=/data/pgdata; PGBIN=$(ls -d /usr/lib/postgresql/*/bin | head -1)
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  "$PGBIN/initdb" -D "$PGDATA" -U postgres --auth=trust >/dev/null
  "$PGBIN/pg_ctl" -D "$PGDATA" -o "-p 5432 -k /tmp" -l /tmp/pg.log start
  "$PGBIN/psql" -h /tmp -U postgres -c "CREATE USER edf PASSWORD 'edf';" -c "CREATE DATABASE edf OWNER edf;"
else
  # Left behind when the previous container was stopped.
  rm -f "$PGDATA/postmaster.pid" /tmp/.s.PGSQL.5432.lock
  "$PGBIN/pg_ctl" -D "$PGDATA" -o "-p 5432 -k /tmp" -l /tmp/pg.log start
fi
redis-server --port 6379 --daemonize yes --save '' --appendonly no --dir /tmp
mkdir -p /app/backend/tts_previews
cd /tmp && PYTHONPATH=/app/backend alembic -c /app/backend/alembic.ini upgrade head
cd /app/backend && uvicorn app.main:app --host 127.0.0.1 --port 8000 --workers "${UVICORN_WORKERS:-1}" &
exec node /app/frontend/server.js
EOS
RUN chmod +x /app/start.sh && mkdir -p /data && rm -rf /app/backend/avatars \
    && ln -s /data/avatars /app/backend/avatars && chown -R 1000:1000 /app /data
RUN useradd -m -u 1000 appuser
RUN d=$(dirname "$(find /app/backend -name env.py -path '*alembic*' | head -n 1)"); echo "alembic dir: $d"; test -d "$d" && ln -sfn "$d" /app/alembic && ls -la /app/alembic
EXPOSE 7860
# start.sh starts as root only to own the volume, then runs everything as appuser.
CMD ["/app/start.sh"]
