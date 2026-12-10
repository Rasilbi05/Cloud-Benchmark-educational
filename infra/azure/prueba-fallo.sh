#!/usr/bin/env bash
# Prueba de fallo en Azure: apaga de golpe una VM web y después la vuelve a encender.
# Uso: ./prueba-fallo.sh parar            (con el grupo en 2 VMs y k6 ya lanzando carga)
#      ./prueba-fallo.sh arrancar <id>
# Paridad con infra/aws/prueba-fallo.sh (INC-10). La VM se para sin desasignar.
set -euo pipefail
source "$(dirname "$0")/config.sh"

comprobar_suscripcion "$AZ_SUB_ENTORNO" AZ_SUB_ENTORNO
VM=(--subscription "$AZ_SUB_ENTORNO" -g "$GRUPO_ENTORNO" -n "$VMSS" --only-show-errors)
ahora() { date -u +%Y-%m-%dT%H:%M:%SZ; }

case "${1:-}" in
  parar)
    ids=($(az vmss list-instances "${VM[@]}" --query "[].instanceId" -o tsv))
    [[ ${#ids[@]} -eq 2 ]] || error "El grupo debe tener 2 VMs y tiene ${#ids[@]}."
    read -r -p "Se va a APAGAR la VM ${ids[0]}. Escribe 'parar' para continuar: " resp
    [[ "$resp" == "parar" ]] || error "Cancelado."
    echo "Fallo provocado: $(ahora)"
    az vmss stop "${VM[@]}" --instance-ids "${ids[0]}" --skip-shutdown -o none
    echo "Para recuperarla: ./prueba-fallo.sh arrancar ${ids[0]}"
    ;;
  arrancar)
    [[ -n "${2:-}" ]] || error "Falta el id de la VM."
    echo "Arranque pedido: $(ahora)"
    az vmss start "${VM[@]}" --instance-ids "$2" -o none
    echo "VM encendida: $(ahora)"
    echo "El momento en que vuelve a recibir tráfico se ve en los datos de k6 (campo host de /work)."
    ;;
  *) error "Uso: ./prueba-fallo.sh parar | arrancar <id>" ;;
esac
