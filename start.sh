#!/usr/bin/env bash
set -u

APP_PORT="${PORT:-8080}"

mkdir -p /var/log/app /var/log

echo "=========================================="
echo " Starting Service Container"
echo " Port: ${APP_PORT}"
echo "=========================================="

# =============================================
# 1. Update OpenResty Port
# =============================================
if [ -f /usr/local/openresty/nginx/conf/nginx.conf ]; then
    if [ "$APP_PORT" != "8080" ]; then
        sed -i -E \
            "s/listen[[:space:]]+8080([;[:space:]])/listen ${APP_PORT}\1/g" \
            /usr/local/openresty/nginx/conf/nginx.conf || true
    fi
fi

# =============================================
# 2. Stop Existing Processes
# =============================================
echo "[Init] Cleaning old processes..."
for service in xray cloudflared openresty node; do
    pkill -x "$service" 2>/dev/null || true
done
sleep 1

# =============================================
# 3. DoH DNS Forwarder (127.0.0.1:5053)
# =============================================
DOH_ENABLED="NO"

if [ -f /app/doh/app.js ] && command -v node >/dev/null 2>&1; then
    DOH_ENABLED="ENABLED"
    echo "[DoH] Starting DNS forwarder on 127.0.0.1:5053..."

    (
        cd /app/doh || exit 1
        while true; do
            node /app/doh/app.js >> /var/log/app/doh.log 2>&1 || true
            echo "[DoH] Restarting in 3 seconds..." >> /var/log/app/doh.log
            sleep 3
        done
    ) &

    sleep 1
    echo "[DoH] Process launched"
else
    echo "[DoH] /app/doh/app.js or node missing, skipping"
fi

# =============================================
# 4. Xray
# =============================================
echo "[Xray] Checking configuration..."

if [ -f /etc/xray/config.json ]; then
    /usr/local/bin/xray -config /etc/xray/config.json >> /var/log/xray.log 2>&1 &
    XRAY_PID=$!
    sleep 2

    if kill -0 "$XRAY_PID" 2>/dev/null; then
        echo "[Xray] Started successfully"

        (
            while true; do
                wait "$XRAY_PID" 2>/dev/null || true
                echo "[Xray] Restarting..." >> /var/log/xray.log
                sleep 3

                /usr/local/bin/xray -config /etc/xray/config.json >> /var/log/xray.log 2>&1 &
                XRAY_PID=$!
            done
        ) &
    else
        echo "[Xray] Failed to start"
        cat /var/log/xray.log
    fi
else
    echo "[Xray] Config not found, skipping"
fi

# =============================================
# 5. Cloudflare Tunnel
# =============================================
if [ -n "${TUNNEL_TOKEN:-}" ]; then
    echo "[Cloudflared] Starting..."

    (
        while true; do
            /usr/local/bin/cloudflared tunnel \
                --no-autoupdate \
                --protocol "${CF_PROTOCOL:-http2}" \
                run \
                --token "$TUNNEL_TOKEN" \
                >> /var/log/cloudflared.log 2>&1 || true

            echo "[Cloudflared] Restarting in 5 seconds..." >> /var/log/cloudflared.log
            sleep 5
        done
    ) &

    echo "[Cloudflared] Process launched"
else
    echo "[Cloudflared] TUNNEL_TOKEN missing, skipping"
fi

# =============================================
# 6. OpenResty Configuration Check
# =============================================
echo "[OpenResty] Testing configuration..."

if ! /usr/local/openresty/bin/openresty -t; then
    echo "[OpenResty] Configuration ERROR"
    exit 1
fi

echo "=========================================="
echo " Service startup completed"
echo " DoH (5053):   ${DOH_ENABLED}"
echo " Cloudflared:  ${TUNNEL_TOKEN:+ENABLED}"
echo " OpenResty:    PORT ${APP_PORT}"
echo "=========================================="

# =============================================
# 7. OpenResty Main Foreground Process
# =============================================
echo "[OpenResty] Starting..."
exec /usr/local/openresty/bin/openresty
