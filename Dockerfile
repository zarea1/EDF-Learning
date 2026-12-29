# EDF Learning (FreeLingo) - single container: Next.js + FastAPI + PostgreSQL + Redis
FROM alpine:3.20 AS source
ARG SOURCE_URL=https://muse.ai/files/1488226891035824/3267036510158636/z42z5i4cjaf3ov4iyl3on5cx/EDF-Learning-FreeLingo.zip
RUN apk add --no-cache curl unzip \
    && curl -L -o /tmp/src.zip "$SOURCE_URL" \
    && unzip -q /tmp/src.zip -d /src \
    && mv /src/freelingo-src /src/app

FROM node:22-bookworm-slim AS frontend
WORKDIR /build
COPY --from=source /src/app/frontend/package.json /src/app/frontend/package-lock.json ./
COPY --from=source /src/app/frontend/scripts/ ./scripts/
RUN npm ci --no-audit --no-fund
COPY --from=source /src/app/frontend/ ./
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
CMD ["/app/start.sh"]

RUN useradd -m -u 1000 appuser || true
USER 1000
USER root
RUN useradd -m -u 1000 appuser || true
USER 1000
USER root
RUN sed -i 's|cd /tmp && PYTHONPATH=/app/backend alembic -c /app/backend/alembic.ini upgrade head|cd /app/backend \&\& PYTHONPATH=/app/backend alembic upgrade head|' /app/start.sh && grep -n alembic /app/start.sh
USER 1000
USER root
RUN grep -n script_location /app/backend/alembic.ini; find /app/backend -maxdepth 3 -type d | sort
RUN mkdir -p /app/bin && cat > /app/bin/alembic <<'EOF'
#!/bin/sh
SCRIPT_DIR=$(find /app/backend -maxdepth 3 -type d -name versions | head -n 1)
SCRIPT_DIR=$(dirname "$SCRIPT_DIR")
echo "Alembic script dir: $SCRIPT_DIR"
sed "s|^script_location.*|script_location = $SCRIPT_DIR|" /app/backend/alembic.ini > /tmp/alembic.ini
exec /usr/local/bin/alembic -c /tmp/alembic.ini "$@"
EOF
RUN chmod +x /app/bin/alembic && chown -R 1000:1000 /app/bin
ENV PATH=/app/bin:$PATH
USER 1000

USER root
RUN SCRIPT_DIR=$(dirname $(find /app/backend -maxdepth 3 -type d -name versions | head -n 1)) && if grep -q '^script_location' /app/backend/alembic.ini; then sed -i "s|^script_location.*|script_location = $SCRIPT_DIR|" /app/backend/alembic.ini; else sed -i "/^\[alembic\]/a script_location = $SCRIPT_DIR" /app/backend/alembic.ini; fi && grep -n script_location /app/backend/alembic.ini && chown 1000:1000 /app/backend/alembic.ini
USER 1000




USER root
RUN sed -i 's|command.upgrade(alembic_cfg.*|alembic_cfg.set_main_option("script_location", "/app/backend/alembic"); command.upgrade(alembic_cfg, "head")|' /app/backend/app/main.py && grep -n script_location /app/backend/app/main.py

USER 1000

