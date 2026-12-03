# syntax=docker/dockerfile:1
FROM openresty/openresty:1.25.3.1-0-bookworm-fat

# =============================================
# 1. Install Dependencies (OpenResty + Xray + Cloudflared + DoH)
# =============================================
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl wget unzip openssl ca-certificates \
    python3 python3-requests \
    nodejs npm \
    iproute2 procps \
    && rm -rf /var/lib/apt/lists/*

# Install Xray
RUN curl -fsSL https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip -o /tmp/xray.zip \
    && unzip -o /tmp/xray.zip -d /usr/local/bin/ \
    && chmod +x /usr/local/bin/xray \
    && rm -f /tmp/xray.zip

# Install Cloudflared
RUN curl -fsSL https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 \
    -o /usr/local/bin/cloudflared \
    && chmod +x /usr/local/bin/cloudflared

# =============================================
# 2. Create Directories & Certs
# =============================================
RUN mkdir -p /etc/xray /cache /usr/local/openresty/nginx/html /app /app/doh /var/log/app

RUN openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout /app/key.pem -out /app/cert.pem \
    -subj "/CN=localhost" \
    -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
    -days 36500

# =============================================
# 3. Copy Configs, Scripts & DoH App
# =============================================
COPY ./config.json /etc/xray/config.json
COPY ./nginx.conf /usr/local/openresty/nginx/conf/nginx.conf
COPY ./my-website/ /usr/local/openresty/nginx/html/
COPY ./start.sh /start.sh

WORKDIR /app/doh
COPY package*.json ./
RUN npm install --omit=dev
COPY app.js dns-server.js ./

WORKDIR /app
RUN printf '#!/usr/bin/env bash\n\
set -u\n\
if [ -f /app/doh/app.js ]; then\n\
  echo "[Entrypoint] Starting DoH DNS forwarder on 127.0.0.1:5053..."\n\
  (cd /app/doh && node /app/doh/app.js >> /var/log/app/doh.log 2>&1) &\n\
fi\n\
exec "$@"\n' > /entrypoint.sh \
    && chmod +x /entrypoint.sh /start.sh \
    && chmod 755 /cache

# =============================================
# 4. Ports, Environment & Healthcheck
# =============================================
EXPOSE 80 443 8080 10001 10002 10003

ENV TUNNEL_TOKEN=""
ENV CF_PROTOCOL="http2"
ENV PORT="8080"

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD curl -sf http://localhost:8080/health || exit 1

ENTRYPOINT ["/entrypoint.sh"]
CMD ["/start.sh"]
