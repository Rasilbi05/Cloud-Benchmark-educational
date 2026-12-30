#!/usr/bin/env bash
# Crea el entorno de Azure: red, Application Gateway (L7), grupo de VMs (VMSS)
# y autoescalado, todo en el grupo de recursos del entorno (suscripción de Hugo).
#
# Uso:
#   ./crear-entorno.sh            # todos los pasos, en orden
#   ./crear-entorno.sh red        # solo un paso: red | appgw | vmss | autoescalado | resumen
#   ./crear-entorno.sh --si ...   # sin pedir confirmación
#
# Se puede repetir: cada paso comprueba si su recurso ya existe y lo salta.
# Para borrarlo todo: ./destruir-entorno.sh
set -euo pipefail
source "$(dirname "$0")/config.sh"

CONFIRMADO=0
PASOS=()
for a in "$@"; do
  case "$a" in
    --si) CONFIRMADO=1 ;;
    red|appgw|vmss|autoescalado|resumen) PASOS+=("$a") ;;
    *) error "Argumento desconocido: $a" ;;
  esac
done
[[ ${#PASOS[@]} -gt 0 ]] || PASOS=(red appgw vmss autoescalado resumen)

comprobar_suscripcion "$AZ_SUB_ENTORNO" AZ_SUB_ENTORNO
SUB="$AZ_SUB_ENTORNO"
# Envoltorio de az con la suscripción fijada (--subscription debe ir tras el comando).
az_s() { az "$@" --subscription "$SUB" --only-show-errors; }
G=(-g "$GRUPO_ENTORNO")

# --- Comprobaciones previas -----------------------------------------------------
comprobaciones() {
  existe az group show --subscription "$SUB" -n "$GRUPO_ENTORNO" \
    || error "No existe el grupo $GRUPO_ENTORNO. Créalo antes (az group create)."

  # CLAUDE.md: no desplegar sin presupuesto y alerta de gasto.
  if ! hay_presupuesto "$SUB" && [[ "${ACPD_SIN_PRESUPUESTO:-0}" != "1" ]]; then
    error "La suscripción no tiene ningún presupuesto (Cost Management > Budgets). Créalo antes de desplegar. Si ya existe y no se detecta, exporta ACPD_SIN_PRESUPUESTO=1."
  fi

  # Cuota: el grupo puede llegar a ESCALADO_MAX VMs de 2 vCPU.
  local usado limite necesario
  usado=$(az_s vm list-usage -l "$UBICACION" --query "[?name.value=='cores'].currentValue | [0]" -o tsv)
  limite=$(az_s vm list-usage -l "$UBICACION" --query "[?name.value=='cores'].limit | [0]" -o tsv)
  necesario=$((ESCALADO_MAX * 2))
  info "Cuota de vCPU en $UBICACION: $usado usadas de $limite (el grupo puede necesitar $necesario)"
  # Si el VMSS ya existe, sus vCPU ya cuentan como usadas.
  local propias=0
  existe az_s vmss show "${G[@]}" -n "$VMSS" && \
    propias=$(( $(az_s vmss list-instances "${G[@]}" -n "$VMSS" --query "length(@)" -o tsv) * 2 ))
  (( limite - usado + propias >= necesario )) || aviso "Puede que no quede cuota para llegar a $ESCALADO_MAX VMs."
}

confirmar() {
  [[ $CONFIRMADO -eq 1 ]] && return 0
  echo
  echo "Se van a CREAR recursos de pago en $GRUPO_ENTORNO ($UBICACION). Pasos: ${PASOS[*]}"
  echo "Coste aproximado mientras existan: Application Gateway v2 + NAT Gateway + 2-3 VMs B2als_v2."
  read -r -p "¿Continuar? Escribe 'crear': " resp
  [[ "$resp" == "crear" ]] || error "Cancelado."
}

# --- Paso 1: red -----------------------------------------------------------------
paso_red() {
  info "Paso red: VNet, subredes, NSG y NAT Gateway"

  existe az_s network vnet show "${G[@]}" -n "$VNET" || \
    az_s network vnet create "${G[@]}" -n "$VNET" -l "$UBICACION" \
      --address-prefixes "$VNET_PREFIJO" --tags "${ETIQUETAS[@]}" -o none

  # Subred dedicada del Application Gateway (no admite otros recursos).
  existe az_s network vnet subnet show "${G[@]}" --vnet-name "$VNET" -n "$SUBRED_APPGW" || \
    az_s network vnet subnet create "${G[@]}" --vnet-name "$VNET" -n "$SUBRED_APPGW" \
      --address-prefixes "$SUBRED_APPGW_PREFIJO" -o none

  # NSG de las VMs: el puerto 80 solo se abre desde la subred del Application Gateway.
  # Todo lo demás desde Internet queda bloqueado por la regla por defecto DenyAllInBound.
  existe az_s network nsg show "${G[@]}" -n "$NSG_WEB" || \
    az_s network nsg create "${G[@]}" -n "$NSG_WEB" -l "$UBICACION" --tags "${ETIQUETAS[@]}" -o none
  existe az_s network nsg rule show "${G[@]}" --nsg-name "$NSG_WEB" -n permitir-http-desde-appgw || \
    az_s network nsg rule create "${G[@]}" --nsg-name "$NSG_WEB" -n permitir-http-desde-appgw \
      --priority 100 --direction Inbound --access Allow --protocol Tcp \
      --source-address-prefixes "$SUBRED_APPGW_PREFIJO" --source-port-ranges '*' \
      --destination-address-prefixes '*' --destination-port-ranges "$VM_PUERTO_APP" -o none

  # NAT Gateway: salida a Internet explícita de las VMs (apt install nginx en cloud-init).
  # Las VNets nuevas ya no tienen «default outbound access».
  existe az_s network public-ip show "${G[@]}" -n "$NAT_IP" || \
    az_s network public-ip create "${G[@]}" -n "$NAT_IP" -l "$UBICACION" \
      --sku Standard --allocation-method Static --zone "$ZONA_ENTORNO" --tags "${ETIQUETAS[@]}" -o none
  existe az_s network nat gateway show "${G[@]}" -n "$NAT_GW" || \
    az_s network nat gateway create "${G[@]}" -n "$NAT_GW" -l "$UBICACION" \
      --public-ip-addresses "$NAT_IP" --zone "$ZONA_ENTORNO" --idle-timeout 4 --tags "${ETIQUETAS[@]}" -o none

  existe az_s network vnet subnet show "${G[@]}" --vnet-name "$VNET" -n "$SUBRED_WEB" || \
    az_s network vnet subnet create "${G[@]}" --vnet-name "$VNET" -n "$SUBRED_WEB" \
      --address-prefixes "$SUBRED_WEB_PREFIJO" --network-security-group "$NSG_WEB" \
      --nat-gateway "$NAT_GW" --default-outbound-access false -o none
}

# --- Paso 2: Application Gateway --------------------------------------------------
paso_appgw() {
  info "Paso appgw: Application Gateway $APPGW_SKU con health check $SONDA_RUTA:$VM_PUERTO_APP (tarda 5-10 min)"

  existe az_s network public-ip show "${G[@]}" -n "$APPGW_IP" || \
    az_s network public-ip create "${G[@]}" -n "$APPGW_IP" -l "$UBICACION" \
      --sku Standard --allocation-method Static --tags "${ETIQUETAS[@]}" -o none

  # Se crea con el pool vacío: el VMSS se registra en él en el paso siguiente.
  existe az_s network application-gateway show "${G[@]}" -n "$APPGW" || \
    az_s network application-gateway create "${G[@]}" -n "$APPGW" -l "$UBICACION" \
      --sku "$APPGW_SKU" --min-capacity "$APPGW_CAPACIDAD_MIN" --max-capacity "$APPGW_CAPACIDAD_MAX" \
      --vnet-name "$VNET" --subnet "$SUBRED_APPGW" --public-ip-address "$APPGW_IP" \
      --frontend-port 80 --http-settings-port "$VM_PUERTO_APP" --http-settings-protocol Http \
      --priority 100 --tags "${ETIQUETAS[@]}" -o none

  existe az_s network application-gateway probe show "${G[@]}" --gateway-name "$APPGW" -n "$APPGW_SONDA" || \
    az_s network application-gateway probe create "${G[@]}" --gateway-name "$APPGW" -n "$APPGW_SONDA" \
      --protocol Http --host 127.0.0.1 --path "$SONDA_RUTA" \
      --interval "$SONDA_INTERVALO" --timeout "$SONDA_TIMEOUT" --threshold "$SONDA_UMBRAL_FALLOS" \
      --match-status-codes 200 --match-body ok -o none

  # Asociar la sonda y fijar el timeout de petición en el backend (idempotente).
  az_s network application-gateway http-settings update "${G[@]}" --gateway-name "$APPGW" \
    -n "$APPGW_HTTP_SETTINGS" --probe "$APPGW_SONDA" --timeout "$APPGW_TIMEOUT" -o none
}

# --- Paso 3: grupo de VMs (VMSS) --------------------------------------------------
paso_vmss() {
  info "Paso vmss: $ESCALADO_INICIAL x $VM_TAMANO en la zona $ZONA_ENTORNO, en el pool del Application Gateway"
  [[ -f "$CLOUD_INIT" ]] || error "No existe el cloud-init $CLOUD_INIT"
  existe az_s network application-gateway show "${G[@]}" -n "$APPGW" \
    || error "Falta el Application Gateway. Ejecuta antes el paso appgw."

  existe az_s vmss show "${G[@]}" -n "$VMSS" || \
    az_s vmss create "${G[@]}" -n "$VMSS" -l "$UBICACION" \
      --orchestration-mode Uniform --image "$VM_IMAGEN" --vm-sku "$VM_TAMANO" \
      --instance-count "$ESCALADO_INICIAL" --zones "$ZONA_ENTORNO" \
      --vnet-name "$VNET" --subnet "$SUBRED_WEB" \
      --app-gateway "$APPGW" --backend-pool-name "$APPGW_POOL" \
      --custom-data "$CLOUD_INIT" --computer-name-prefix "$VM_PREFIJO_NOMBRE" \
      --admin-username "$VM_USUARIO" --generate-ssh-keys \
      --upgrade-policy-mode Automatic --disable-overprovision \
      --tags "${ETIQUETAS[@]}" -o none
  # --disable-overprovision: Azure no crea VMs de más al escalar. Con sobreaprovisionamiento
  # se superaría la cuota de 6 vCPU de la suscripción.
}

# --- Paso 4: autoescalado ---------------------------------------------------------
paso_autoescalado() {
  info "Paso autoescalado: $ESCALADO_MIN-$ESCALADO_MAX VMs (CPU > $ESCALADO_CPU_SUBIR% sube, < $ESCALADO_CPU_BAJAR% baja)"
  existe az_s vmss show "${G[@]}" -n "$VMSS" || error "Falta el VMSS. Ejecuta antes el paso vmss."

  if ! existe az_s monitor autoscale show "${G[@]}" -n "$AUTOESCALADO"; then
    az_s monitor autoscale create "${G[@]}" -n "$AUTOESCALADO" \
      --resource "$VMSS" --resource-type Microsoft.Compute/virtualMachineScaleSets \
      --min-count "$ESCALADO_MIN" --max-count "$ESCALADO_MAX" --count "$ESCALADO_INICIAL" \
      --tags "${ETIQUETAS[@]}" -o none
    az_s monitor autoscale rule create "${G[@]}" --autoscale-name "$AUTOESCALADO" \
      --condition "Percentage CPU > $ESCALADO_CPU_SUBIR avg $ESCALADO_VENTANA_SUBIR" \
      --scale out 1 --cooldown "$ESCALADO_COOLDOWN" -o none
    az_s monitor autoscale rule create "${G[@]}" --autoscale-name "$AUTOESCALADO" \
      --condition "Percentage CPU < $ESCALADO_CPU_BAJAR avg $ESCALADO_VENTANA_BAJAR" \
      --scale in 1 --cooldown "$ESCALADO_COOLDOWN" -o none
  else
    info "El autoescalado ya existe (para cambiar umbrales, destruye y vuelve a crear este paso)."
  fi
}

# --- Resumen ------------------------------------------------------------------------
paso_resumen() {
  info "Resumen"
  local ip
  ip=$(az_s network public-ip show "${G[@]}" -n "$APPGW_IP" --query ipAddress -o tsv 2>/dev/null || true)
  az_s vmss list-instances "${G[@]}" -n "$VMSS" \
    --query "[].{instancia:instanceId,host:osProfile.computerName,zona:zones[0],estado:provisioningState}" -o table 2>/dev/null || true
  echo
  echo "IP pública del Application Gateway: ${ip:-(aún no existe)}"
  [[ -n "$ip" ]] && echo "Prueba:  curl http://$ip/health   y   curl http://$ip/work?n=1"
  echo "Reparto: ./comprobar-reparto.sh        Destruir: ./destruir-entorno.sh"
}

# --- Ejecución ------------------------------------------------------------------------
comprobaciones
[[ " ${PASOS[*]} " == " resumen " ]] || confirmar
for p in "${PASOS[@]}"; do "paso_$p"; done
