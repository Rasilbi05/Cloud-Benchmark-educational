#!/usr/bin/env bash
# Borra todos los recursos del grupo del generador de carga (suscripción de Jose Carlos),
# conservando el grupo vacío y sus permisos. Mismo método que destruir-entorno.sh.
#
# Uso: ./destruir-generador.sh [--si]
set -euo pipefail
source "$(dirname "$0")/config.sh"

comprobar_suscripcion "$AZ_SUB_GENERADOR" AZ_SUB_GENERADOR
SUB="$AZ_SUB_GENERADOR"

existe az group show --subscription "$SUB" -n "$GRUPO_GENERADOR" \
  || error "El grupo $GRUPO_GENERADOR no existe en esta suscripción."

info "Recursos que se van a BORRAR en $GRUPO_GENERADOR:"
az resource list --subscription "$SUB" -g "$GRUPO_GENERADOR" --query "[].{tipo:type,nombre:name}" -o table
n=$(az resource list --subscription "$SUB" -g "$GRUPO_GENERADOR" --query "length(@)" -o tsv)
if [[ "$n" == "0" ]]; then info "El grupo ya está vacío. Nada que hacer."; exit 0; fi

if [[ "${1:-}" != "--si" ]]; then
  read -r -p "¿Borrar estos $n recursos? Escribe 'borrar' para continuar: " resp
  [[ "$resp" == "borrar" ]] || error "Cancelado."
fi

az deployment group create --subscription "$SUB" -g "$GRUPO_GENERADOR" \
  --name "destruir-$(date +%Y%m%d-%H%M%S)" --mode Complete \
  --template-file "$DIR_AZURE/plantilla-vacia.json" -o none

n=$(az resource list --subscription "$SUB" -g "$GRUPO_GENERADOR" --query "length(@)" -o tsv)
[[ "$n" == "0" ]] && info "Grupo vacío." || aviso "Quedan $n recursos en $GRUPO_GENERADOR."
