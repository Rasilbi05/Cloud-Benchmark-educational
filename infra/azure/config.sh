#!/usr/bin/env bash
# Parámetros comunes de la infraestructura de Azure.
# Lo cargan todos los scripts de infra/azure/ con `source`.
# No escribas aquí IDs de suscripción ni secretos (ver CLAUDE.md).

# --- Suscripciones (por variable de entorno, ver .env.example) -----------------
# Si existe infra/azure/.env, se carga (está ignorado por git).
DIR_AZURE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$DIR_AZURE/.env" ]]; then set -a; source "$DIR_AZURE/.env"; set +a; fi
# Nombre o ID de la suscripción donde va el entorno (balanceador + grupo de VMs).
AZ_SUB_ENTORNO="${AZ_SUB_ENTORNO:-}"
# Nombre o ID de la suscripción donde va el generador de carga.
AZ_SUB_GENERADOR="${AZ_SUB_GENERADOR:-}"

# --- Generales ----------------------------------------------------------------
PREFIJO="acpd-bench"
UBICACION="belgiumcentral"
ETIQUETAS=(proyecto=acpd-bench nube=azure)

# --- Entorno (suscripción de Hugo) -------------------------------------------
GRUPO_ENTORNO="${PREFIJO}-azure"
ZONA_ENTORNO="1"                      # Única zona con B2als_v2 en esta suscripción

VNET="${PREFIJO}-vnet"
VNET_PREFIJO="10.20.0.0/16"
SUBRED_APPGW="snet-appgw"             # Subred dedicada que exige el Application Gateway v2
SUBRED_APPGW_PREFIJO="10.20.0.0/24"
SUBRED_WEB="snet-web"                 # Subred de las VMs del grupo
SUBRED_WEB_PREFIJO="10.20.1.0/24"
NSG_WEB="${PREFIJO}-nsg-web"

NAT_GW="${PREFIJO}-natgw"             # Salida a Internet de las VMs (apt, actualizaciones)
NAT_IP="${PREFIJO}-pip-nat"

# --- Grupo de VMs (VMSS) ------------------------------------------------------
VMSS="${PREFIJO}-vmss"
VM_TAMANO="Standard_B2als_v2"         # 2 vCPU, 4 GiB, burstable (≈ t3.medium en AWS)
VM_IMAGEN="Ubuntu2404"                # Ubuntu Server 24.04 LTS (Gen2)
VM_USUARIO="azureuser"
VM_PREFIJO_NOMBRE="acpdweb"           # Hostname: acpdweb000000, acpdweb000001...
VM_PUERTO_APP=80                      # Contrato de la app: Nginx en 80/TCP
# App real, el mismo fichero que en AWS. Para probar solo la infraestructura:
#   CLOUD_INIT=cloud-init-stub.yaml ./crear-entorno.sh vmss
CLOUD_INIT="${CLOUD_INIT:-$DIR_AZURE/../../app/cloud-init.yaml}"

ESCALADO_MIN=2
ESCALADO_MAX=3
ESCALADO_INICIAL=2
# Umbrales PROVISIONALES: se fijan en las pruebas piloto (CLAUDE.md, «Pendiente de decidir»).
# Paridad: deben coincidir con la política de EC2 Auto Scaling de AWS.
ESCALADO_CPU_SUBIR=70                 # % CPU media para añadir una VM
ESCALADO_CPU_BAJAR=30                 # % CPU media para quitar una VM
ESCALADO_VENTANA_SUBIR="5m"           # Ventana de la media al subir
ESCALADO_VENTANA_BAJAR="10m"          # Ventana de la media al bajar
ESCALADO_COOLDOWN=5                   # Minutos entre acciones de escalado

# --- Application Gateway ------------------------------------------------------
APPGW="${PREFIJO}-appgw"
APPGW_IP="${PREFIJO}-pip-appgw"
APPGW_SKU="Standard_v2"
APPGW_CAPACIDAD_MIN=1                 # Autoescalado del propio gateway (el ALB escala solo)
APPGW_CAPACIDAD_MAX=3
APPGW_POOL="appGatewayBackendPool"         # Nombre por defecto que crea az
APPGW_SONDA="sonda-health"
APPGW_HTTP_SETTINGS="appGatewayBackendHttpSettings"  # Nombre por defecto que crea az
AUTOESCALADO="${PREFIJO}-autoescalado"
APPGW_TIMEOUT=60                      # segundos por petición. Paridad: idle timeout del ALB
# Health check. Paridad: mismos valores en el target group del ALB de AWS.
SONDA_RUTA="/health"
SONDA_INTERVALO=10                    # segundos
SONDA_TIMEOUT=5                       # segundos
SONDA_UMBRAL_FALLOS=2                 # sondas fallidas para marcar la VM como caída

# --- Generador de carga (suscripción de Jose Carlos) -------------------------
GRUPO_GENERADOR="${PREFIJO}-loadgen"
ZONA_GENERADOR="2"                    # Única zona con B2als_v2 en esa suscripción
GEN_VM="${PREFIJO}-loadgen-vm"
GEN_VNET="${PREFIJO}-loadgen-vnet"
GEN_VNET_PREFIJO="10.30.0.0/16"
GEN_SUBRED="snet-loadgen"
GEN_SUBRED_PREFIJO="10.30.0.0/24"
GEN_NSG="${PREFIJO}-loadgen-nsg"
GEN_IP="${PREFIJO}-loadgen-pip"
# IP (CIDR) desde la que se permite SSH al generador. Si se deja vacía,
# el script usa la IP pública actual de quien lo ejecuta.
GEN_SSH_ORIGEN="${GEN_SSH_ORIGEN:-}"

# --- Utilidades comunes -------------------------------------------------------
info()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
aviso() { printf '\033[1;33m[aviso] %s\033[0m\n' "$*" >&2; }
error() { printf '\033[1;31m[error] %s\033[0m\n' "$*" >&2; exit 1; }

# Comprueba que la variable de suscripción está definida y la muestra.
comprobar_suscripcion() {
  local sub="$1" var="$2"
  [[ -n "$sub" ]] || error "Define $var (ver infra/azure/.env.example)."
  local nombre
  nombre=$(az account show --subscription "$sub" --query name -o tsv 2>/dev/null) \
    || error "No se encuentra la suscripción indicada en $var. ¿Hiciste 'az login'?"
  info "Suscripción: $nombre"
}

# Devuelve 0 si el recurso existe (uso: existe az network vnet show -g G -n N).
existe() { "$@" --only-show-errors -o none >/dev/null 2>&1; }

# Devuelve 0 si hay algún presupuesto de Cost Management que cubra la suscripción $1.
# En Azure for Students el presupuesto suele estar en la cuenta de facturación, no en la
# suscripción, así que se buscan los dos ámbitos.
hay_presupuesto() {
  local sub="$1" n ba
  n=$(az consumption budget list --subscription "$sub" --only-show-errors --query "length(@)" -o tsv 2>/dev/null || echo 0)
  [[ "$n" != "0" ]] && return 0
  for ba in $(az rest --method get --only-show-errors \
      --url "https://management.azure.com/providers/Microsoft.Billing/billingAccounts?api-version=2024-04-01" \
      --query "value[].name" -o tsv 2>/dev/null); do
    n=$(az rest --method get --only-show-errors \
      --url "https://management.azure.com/providers/Microsoft.Billing/billingAccounts/$ba/providers/Microsoft.Consumption/budgets?api-version=2023-05-01" \
      --query "length(value)" -o tsv 2>/dev/null || echo 0)
    [[ "$n" != "0" ]] && return 0
  done
  return 1
}
