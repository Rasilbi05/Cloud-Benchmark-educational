#!/usr/bin/env bash
# Guarda en JSON las métricas de Azure Monitor de una sesión de pruebas. Solo lectura.
# Ejecutar ANTES de destruir el entorno: después, sus recursos ya no se pueden consultar.
#
# Uso: ./exportar-metricas.sh <inicio> <fin> <carpeta>   (horas UTC: 2026-12-30T13:28:00Z)
set -euo pipefail
source "$(dirname "$0")/config.sh"

[[ $# -eq 3 ]] || error "Uso: ./exportar-metricas.sh <inicio> <fin> <carpeta>"
INICIO="$1"; FIN="$2"; DESTINO="$3"
for h in "$INICIO" "$FIN"; do
  [[ "$h" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || error "Hora no válida: $h (ejemplo: 2026-12-30T13:28:00Z)"
done
[[ ! -e "$DESTINO" ]] || error "Ya existe $DESTINO: no se sobrescriben datos."

comprobar_suscripcion "$AZ_SUB_ENTORNO" AZ_SUB_ENTORNO
S=(--subscription "$AZ_SUB_ENTORNO" -g "$GRUPO_ENTORNO" --only-show-errors)
id_vmss=$(az vmss show "${S[@]}" -n "$VMSS" --query id -o tsv)
id_auto=$(az monitor autoscale show "${S[@]}" -n "$AUTOESCALADO" --query id -o tsv)
id_appgw=$(az network application-gateway show "${S[@]}" -n "$APPGW" --query id -o tsv)
mkdir -p "$DESTINO"

# metrica <recurso> <métrica> <agregación> <fichero> [filtro]: un punto por minuto
metrica() {
  local filtro=(); [[ -z "${5:-}" ]] || filtro=(--filter "$5")
  info "$4"
  az monitor metrics list --only-show-errors --resource "$1" --metric "$2" --aggregation "$3" \
    --interval PT1M --start-time "$INICIO" --end-time "$FIN" ${filtro[@]+"${filtro[@]}"} -o json > "$DESTINO/$4.json"
}
metrica "$id_vmss"  "Percentage CPU"        Average cpu_por_vm         "VMName eq '*'"
metrica "$id_vmss"  "CPU Credits Remaining" Average creditos_por_vm    "VMName eq '*'"
metrica "$id_auto"  "ObservedCapacity"      Average num_vms
metrica "$id_auto"  "ScaleActionsInitiated" Total   acciones_escalado  "ScaleDirection eq '*'"
metrica "$id_appgw" "HealthyHostCount"      Average vms_sanas
metrica "$id_appgw" "TotalRequests"         Total   peticiones_gateway

info "registro_actividad"
az monitor activity-log list "${S[@]}" --start-time "$INICIO" --end-time "$FIN" --max-events 500 \
  --query "[].{hora:eventTimestamp,op:operationName.value,estado:status.value,recurso:resourceId}" \
  -o json > "$DESTINO/registro_actividad.json"

# CLAUDE.md: ningún identificador de suscripción en el repo.
perl -pi -e 's/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/<id>/gi' "$DESTINO"/*.json
info "Guardado en $DESTINO"
