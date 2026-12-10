#!/usr/bin/env bash
# Crea la VM generadora de carga (k6) en la suscripción de Jose Carlos,
# misma región que el entorno. Se conecta por SSH solo desde GEN_SSH_ORIGEN.
#
# Uso: ./crear-generador.sh [--si]
# Para borrarla: ./destruir-generador.sh
set -euo pipefail
source "$(dirname "$0")/config.sh"

comprobar_suscripcion "$AZ_SUB_GENERADOR" AZ_SUB_GENERADOR
SUB="$AZ_SUB_GENERADOR"
# Envoltorio de az con la suscripción fijada (--subscription debe ir tras el comando).
az_s() { az "$@" --subscription "$SUB" --only-show-errors; }
G=(-g "$GRUPO_GENERADOR")

existe az group show --subscription "$SUB" -n "$GRUPO_GENERADOR" \
  || error "No existe el grupo $GRUPO_GENERADOR en esa suscripción. Pide a su propietario que lo cree."

if ! hay_presupuesto "$SUB" && [[ "${ACPD_SIN_PRESUPUESTO:-0}" != "1" ]]; then
  error "La suscripción del generador no tiene presupuesto. Créalo antes (o exporta ACPD_SIN_PRESUPUESTO=1 si ya existe y no se detecta)."
fi

# Cuota: el generador necesita 2 vCPU (si la VM ya existe, las suyas ya están contadas).
if ! existe az_s vm show "${G[@]}" -n "$GEN_VM"; then
  usado=$(az_s vm list-usage -l "$UBICACION" --query "[?name.value=='cores'].currentValue | [0]" -o tsv)
  limite=$(az_s vm list-usage -l "$UBICACION" --query "[?name.value=='cores'].limit | [0]" -o tsv)
  info "Cuota de vCPU en $UBICACION: $usado usadas de $limite (el generador necesita 2)"
  (( limite - usado >= 2 )) || error "No queda cuota para el generador."
fi

if [[ -z "$GEN_SSH_ORIGEN" ]]; then
  mi_ip=$(curl -s -m 5 https://api.ipify.org || true)
  [[ -n "$mi_ip" ]] || error "No se pudo averiguar tu IP pública. Define GEN_SSH_ORIGEN."
  GEN_SSH_ORIGEN="$mi_ip/32"
fi

if [[ "${1:-}" != "--si" ]]; then
  echo "Se va a CREAR en $GRUPO_GENERADOR: VNet, NSG (SSH solo desde $GEN_SSH_ORIGEN), IP pública y 1 VM $VM_TAMANO en la zona $ZONA_GENERADOR."
  read -r -p "¿Continuar? Escribe 'crear': " resp
  [[ "$resp" == "crear" ]] || error "Cancelado."
fi

info "Red del generador"
existe az_s network vnet show "${G[@]}" -n "$GEN_VNET" || \
  az_s network vnet create "${G[@]}" -n "$GEN_VNET" -l "$UBICACION" \
    --address-prefixes "$GEN_VNET_PREFIJO" --subnet-name "$GEN_SUBRED" \
    --subnet-prefixes "$GEN_SUBRED_PREFIJO" --tags "${ETIQUETAS[@]}" -o none

existe az_s network nsg show "${G[@]}" -n "$GEN_NSG" || \
  az_s network nsg create "${G[@]}" -n "$GEN_NSG" -l "$UBICACION" --tags "${ETIQUETAS[@]}" -o none
# La regla se actualiza siempre por si ha cambiado la IP de quien se conecta.
az_s network nsg rule create "${G[@]}" --nsg-name "$GEN_NSG" -n permitir-ssh \
  --priority 100 --direction Inbound --access Allow --protocol Tcp \
  --source-address-prefixes "$GEN_SSH_ORIGEN" --destination-port-ranges 22 -o none

existe az_s network public-ip show "${G[@]}" -n "$GEN_IP" || \
  az_s network public-ip create "${G[@]}" -n "$GEN_IP" -l "$UBICACION" \
    --sku Standard --allocation-method Static --zone "$ZONA_GENERADOR" --tags "${ETIQUETAS[@]}" -o none

info "VM generadora"
existe az_s vm show "${G[@]}" -n "$GEN_VM" || \
  az_s vm create "${G[@]}" -n "$GEN_VM" -l "$UBICACION" \
    --image "$VM_IMAGEN" --size "$VM_TAMANO" --zone "$ZONA_GENERADOR" \
    --vnet-name "$GEN_VNET" --subnet "$GEN_SUBRED" --nsg "$GEN_NSG" --public-ip-address "$GEN_IP" \
    --admin-username "$VM_USUARIO" --generate-ssh-keys \
    --custom-data "$DIR_AZURE/cloud-init-generador.yaml" --tags "${ETIQUETAS[@]}" -o none

ip=$(az_s network public-ip show "${G[@]}" -n "$GEN_IP" --query ipAddress -o tsv)

# La VM aparece como creada antes de que termine el cloud-init: se espera a que acabe y se
# comprueba k6 desde dentro, para no descubrir un fallo de instalación en plena prueba.
info "Esperando a que termine la instalación de k6 (1-3 min)"
salida=$(az_s vm run-command invoke "${G[@]}" -n "$GEN_VM" --command-id RunShellScript \
  --scripts 'cloud-init status --wait --long; k6 version' --query "value[0].message" -o tsv)
if ! grep -q '^k6 v' <<< "$salida"; then
  echo "$salida" >&2
  error "k6 no se ha instalado. Míralo por SSH (ssh $VM_USUARIO@$ip) en /var/log/cloud-init-output.log, o bórralo con ./destruir-generador.sh."
fi

info "Listo"
grep '^k6 v' <<< "$salida"
echo "SSH:  ssh $VM_USUARIO@$ip"
echo "Destruir: ./destruir-generador.sh"
