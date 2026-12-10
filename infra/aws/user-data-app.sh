#!/bin/bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y nginx curl stress-ng

# Configuración stub de Nginx según el contrato de la app
cat << 'EOF' > /etc/nginx/sites-available/acpd-app
server {
    listen 80;
    server_name _;

    location = /health {
        default_type text/plain;
        return 200 "ok";
    }

    location /work {
        default_type application/json;
        return 200 '{"host":"$hostname","n":0,"ms":0}';
    }
}
EOF

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/acpd-app /etc/nginx/sites-enabled/acpd-app
nginx -t
systemctl enable --now nginx
systemctl restart nginx