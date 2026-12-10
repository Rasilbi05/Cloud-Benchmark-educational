#!/bin/bash
# Stub de la app. Mismo contenido que infra/azure/cloud-init-stub.yaml: no instales
# aqui nada que no este alli, porque alarga el arranque y falsea el tiempo de escalado.
# IMPORTANTE: solo caracteres ASCII (INC-08).
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y nginx

cat << 'CONF' > /etc/nginx/sites-available/default
server {
  listen 80 default_server;
  listen [::]:80 default_server;
  server_name _;
  location = /health { default_type text/plain; return 200 "ok"; }
  location /work    { default_type application/json; return 200 '{"host":"$hostname","n":0,"ms":0}'; }
  location /        { return 404; }
}
CONF

nginx -t
systemctl enable nginx
systemctl restart nginx
