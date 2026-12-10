#!/bin/bash
# Prueba de fallo en AWS: apaga de golpe una VM web y después la vuelve a encender.
# Uso: ./prueba-fallo.sh parar            (con el grupo en 2 VMs y k6 ya lanzando carga)
#      ./prueba-fallo.sh arrancar <id>
# Paridad con infra/azure/prueba-fallo.sh: no se sustituye la VM caída, así que antes de
# parar se suspende la sustitución automática del grupo y al arrancar se reactiva (INC-10).
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.env"

error() { echo "ERROR: $*" >&2; exit 1; }
ahora() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ASG="${PROJECT_TAG}-asg"
PROCESOS=(HealthCheck ReplaceUnhealthy)

case "${1:-}" in
  parar)
    IDS=($(aws autoscaling describe-auto-scaling-groups --region "${AWS_REGION}" \
      --auto-scaling-group-names "${ASG}" \
      --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService' && HealthStatus=='Healthy'].InstanceId" --output text))
    [[ ${#IDS[@]} -eq 2 ]] || error "El grupo debe tener 2 VMs sanas y tiene ${#IDS[@]}."
    read -r -p "Se va a APAGAR la VM ${IDS[0]}. Escribe 'parar' para continuar: " RESP
    [[ "${RESP}" == "parar" ]] || error "Cancelado."
    aws autoscaling suspend-processes --region "${AWS_REGION}" \
      --auto-scaling-group-name "${ASG}" --scaling-processes "${PROCESOS[@]}"
    echo "Fallo provocado: $(ahora)"
    aws ec2 stop-instances --region "${AWS_REGION}" --instance-ids "${IDS[0]}" --skip-os-shutdown > /dev/null
    echo "Para recuperarla: ./prueba-fallo.sh arrancar ${IDS[0]}"
    ;;
  arrancar)
    [[ -n "${2:-}" ]] || error "Falta el id de la VM."
    aws ec2 wait instance-stopped --region "${AWS_REGION}" --instance-ids "$2"
    TG_ARN=$(aws elbv2 describe-target-groups --region "${AWS_REGION}" --names "${PROJECT_TAG}-tg" \
      --query "TargetGroups[0].TargetGroupArn" --output text)
    echo "Arranque pedido: $(ahora)"
    aws ec2 start-instances --region "${AWS_REGION}" --instance-ids "$2" > /dev/null
    aws ec2 wait instance-running --region "${AWS_REGION}" --instance-ids "$2"
    # Si no vuelve a estar sana, la sustitución se queda suspendida a propósito
    aws elbv2 wait target-in-service --region "${AWS_REGION}" --target-group-arn "${TG_ARN}" --targets "Id=$2"
    echo "Sana de nuevo: $(ahora) (aproximado: se consulta cada 15 s)"
    aws autoscaling resume-processes --region "${AWS_REGION}" \
      --auto-scaling-group-name "${ASG}" --scaling-processes "${PROCESOS[@]}"
    ;;
  *) error "Uso: ./prueba-fallo.sh parar | arrancar <id>" ;;
esac
