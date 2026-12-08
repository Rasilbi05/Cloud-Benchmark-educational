#!/usr/bin/env bash
# Borra TODOS los recursos del grupo del entorno (balanceador, VMSS, red, IPs,
# autoescalado...) pero conserva el grupo de recursos vacío y sus permisos (RBAC),
# que se dieron a los compañeros sobre el grupo (ver INC-06 en docs/incidencias.md).
#
# Cómo: un despliegue en modo «Complete» con una plantilla vacía. Azure Resource
# Manager borra todo lo que no está en la plantilla, en el orden correcto de dependencias.
#   https://learn.microsoft.com/azure/azure-resource-manager/templates/deployment-modes
#
# Uso: ./destruir-entorno.sh [--si]   (--si omite la confirmación interactiva)
set -euo pipefail
source "$(dirname "$0")/config.sh"

comprobar_suscripcion "$AZ_SUB_ENTORNO" AZ_SUB_ENTORNO
SUB="$AZ_SUB_ENTORNO"

existe az group show --subscription "$SUB" -n "$GRUPO_ENTORNO" \
  || error "El grupo $GRUPO_ENTORNO no existe en esta suscripción."

info "Recursos que se van a BORRAR en $GRUPO_ENTORNO:"
az resource list --subscription "$SUB" -g "$GRUPO_ENTORNO" --query "[].{tipo:type,nombre:name}" -o table
n=$(az resource list --subscription "$SUB" -g "$GRUPO_ENTORNO" --query "length(@)" -o tsv)
if [[ "$n" == "0" ]]; then info "El grupo ya está vacío. Nada que hacer."; exit 0; fi

if [[ "${1:-}" != "--si" ]]; then
  read -r -p "¿Borrar estos $n recursos? Escribe 'borrar' para continuar: " resp
  [[ "$resp" == "borrar" ]] || error "Cancelado."
fi

info "Borrando (tarda unos 15 min, sobre todo por el Application Gateway)..."
az deployment group create --subscription "$SUB" -g "$GRUPO_ENTORNO" \
  --name "destruir-$(date +%Y%m%d-%H%M%S)" --mode Complete \
  --template-file "$DIR_AZURE/plantilla-vacia.json" -o none

info "Comprobación: recursos que quedan en $GRUPO_ENTORNO"
az resource list --subscription "$SUB" -g "$GRUPO_ENTORNO" -o table
n=$(az resource list --subscription "$SUB" -g "$GRUPO_ENTORNO" --query "length(@)" -o tsv)
[[ "$n" == "0" ]] && info "Grupo vacío: no queda nada que cueste dinero." \
  || aviso "Quedan $n recursos. Revísalos en el portal o vuelve a ejecutar el script."
