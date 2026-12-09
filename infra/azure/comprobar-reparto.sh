#!/usr/bin/env bash
# Comprueba que el Application Gateway reparte entre las VMs del grupo.
# Solo lectura: no crea ni modifica recursos.
#
# Uso: ./comprobar-reparto.sh [num_peticiones]   (por defecto 40)
set -euo pipefail
source "$(dirname "$0")/config.sh"
N="${1:-40}"

comprobar_suscripcion "$AZ_SUB_ENTORNO" AZ_SUB_ENTORNO
# Envoltorio de az con la suscripción fijada (--subscription debe ir tras el comando).
az_s() { az "$@" --subscription "$AZ_SUB_ENTORNO" --only-show-errors; }

ip=$(az_s network public-ip show -g "$GRUPO_ENTORNO" -n "$APPGW_IP" --query ipAddress -o tsv)
[[ -n "$ip" ]] || error "El Application Gateway no tiene IP pública. ¿Está creado el entorno?"

info "Salud de los backends según el Application Gateway"
az_s network application-gateway show-backend-health -g "$GRUPO_ENTORNO" -n "$APPGW" \
  --query "backendAddressPools[].backendHttpSettingsCollection[].servers[].{ip:address,salud:health}" -o table

info "GET http://$ip/health"
curl -s -m 5 -w '  (HTTP %{http_code})\n' "http://$ip/health"

info "$N peticiones a /work?n=1: peticiones atendidas por cada host"
for _ in $(seq "$N"); do
  { curl -s -m 5 "http://$ip/work?n=1"; echo; } | sed -n 's/.*"host": *"\([^"]*\)".*/\1/p'
done | sort | uniq -c
