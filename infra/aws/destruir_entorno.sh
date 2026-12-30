#!/bin/bash
# Borra todos los recursos con etiqueta Project=acpd-bench. Se puede repetir.
# Uso: ./destruir_entorno.sh [--si]     (--si omite la confirmación)
set -euo pipefail

# Reintenta un borrado hasta 18 veces (3 min): tras borrar el ALB, AWS tarda en soltar
# sus interfaces de red y el Target Group, y mientras tanto responde DependencyViolation o
# ResourceInUse.
reintentar() {
  local i salida=""
  for i in $(seq 1 18); do
    if salida=$("$@" 2>&1); then return 0; fi
    case "${salida}" in
      *NotFound*|*NotAttached*) return 0 ;;
      *DependencyViolation*|*ResourceInUse*) sleep 10 ;;
      *) break ;;
    esac
  done
  echo "ERROR: no se pudo ejecutar: $*" >&2
  echo "${salida}" >&2
  return 1
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  source "${SCRIPT_DIR}/config.env"
else
  AWS_REGION="eu-north-1"
  PROJECT_TAG="acpd-bench"
fi

if [[ "${1:-}" != "--si" ]]; then
  read -r -p "Se va a BORRAR todo lo de ${PROJECT_TAG} en ${AWS_REGION}. Escribe 'borrar' para continuar: " RESP
  [[ "${RESP}" == "borrar" ]] || { echo "Cancelado." >&2; exit 1; }
fi

echo "=== Destruyendo recursos ${PROJECT_TAG} en ${AWS_REGION} ==="

# 1. Eliminar alarmas y Auto Scaling Group
aws cloudwatch delete-alarms --region "${AWS_REGION}" \
  --alarm-names "${PROJECT_TAG}-cpu-high" "${PROJECT_TAG}-cpu-low" 2>/dev/null || true

if aws autoscaling describe-auto-scaling-groups --region "${AWS_REGION}" \
  --auto-scaling-group-names "${PROJECT_TAG}-asg" --query "AutoScalingGroups[0].AutoScalingGroupName" --output text 2>/dev/null | grep -q "${PROJECT_TAG}-asg"; then
  echo "Eliminando Auto Scaling Group..."
  aws autoscaling delete-auto-scaling-group --region "${AWS_REGION}" \
    --auto-scaling-group-name "${PROJECT_TAG}-asg" --force-delete
fi

# 2. Terminar todas las instancias EC2 con etiqueta Project=acpd-bench (ASG + generador)
INSTANCE_IDS=$(aws ec2 describe-instances --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[].Instances[].InstanceId" --output text)

if [[ -n "${INSTANCE_IDS}" ]]; then
  echo "Terminando instancias EC2: ${INSTANCE_IDS}"
  aws ec2 terminate-instances --region "${AWS_REGION}" --instance-ids ${INSTANCE_IDS} > /dev/null
  aws ec2 wait instance-terminated --region "${AWS_REGION}" --instance-ids ${INSTANCE_IDS}
fi

# 3. Eliminar Launch Template
aws ec2 delete-launch-template --region "${AWS_REGION}" --launch-template-name "${PROJECT_TAG}-lt" 2>/dev/null || true

# 4. Eliminar ALB y Target Group
ALB_ARN=$(aws elbv2 describe-load-balancers --region "${AWS_REGION}" \
  --names "${PROJECT_TAG}-alb" --query "LoadBalancers[0].LoadBalancerArn" --output text 2>/dev/null || true)
if [[ -n "${ALB_ARN}" && "${ALB_ARN}" != "None" ]]; then
  echo "Eliminando ALB..."
  aws elbv2 delete-load-balancer --region "${AWS_REGION}" --load-balancer-arn "${ALB_ARN}"
  aws elbv2 wait load-balancers-deleted --region "${AWS_REGION}" --load-balancer-arns "${ALB_ARN}"
fi

TG_ARN=$(aws elbv2 describe-target-groups --region "${AWS_REGION}" \
  --names "${PROJECT_TAG}-tg" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || true)
if [[ -n "${TG_ARN}" && "${TG_ARN}" != "None" ]]; then
  echo "Eliminando Target Group..."
  reintentar aws elbv2 delete-target-group --region "${AWS_REGION}" --target-group-arn "${TG_ARN}"
fi

# 5. Eliminar red (Security Groups, Subredes, Route Table, IGW y VPC)
# NAT Gateway y su IP elástica (las dos se cobran por hora)
NAT_IDS=$(aws ec2 describe-nat-gateways --region "${AWS_REGION}" \
  --filter "Name=tag:Project,Values=${PROJECT_TAG}" "Name=state,Values=pending,available,failed,deleting" \
  --query "NatGateways[].NatGatewayId" --output text)
if [[ -n "${NAT_IDS}" ]]; then
  echo "Eliminando NAT Gateway..."
  for NAT in ${NAT_IDS}; do
    reintentar aws ec2 delete-nat-gateway --region "${AWS_REGION}" --nat-gateway-id "${NAT}"
  done
  aws ec2 wait nat-gateway-deleted --region "${AWS_REGION}" --nat-gateway-ids ${NAT_IDS}
fi
for EIP in $(aws ec2 describe-addresses --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" --query "Addresses[].AllocationId" --output text); do
  reintentar aws ec2 release-address --region "${AWS_REGION}" --allocation-id "${EIP}"
done

# Puede haber varias VPC si algún despliegue anterior se quedó a medias
VPC_IDS=$(aws ec2 describe-vpcs --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" --query "Vpcs[].VpcId" --output text)

for VPC_ID in ${VPC_IDS}; do
  echo "Limpiando red en VPC ${VPC_ID}..."
  # sg-app referencia a sg-alb: hay que borrar antes el que referencia
  for NOMBRE in app gen alb; do
    for SG in $(aws ec2 describe-security-groups --region "${AWS_REGION}" \
      --filters "Name=vpc-id,Values=${VPC_ID}" "Name=group-name,Values=${PROJECT_TAG}-sg-${NOMBRE}" \
      --query "SecurityGroups[].GroupId" --output text); do
      reintentar aws ec2 delete-security-group --region "${AWS_REGION}" --group-id "${SG}"
    done
  done

  for SUBNET in $(aws ec2 describe-subnets --region "${AWS_REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" --query "Subnets[].SubnetId" --output text); do
    reintentar aws ec2 delete-subnet --region "${AWS_REGION}" --subnet-id "${SUBNET}"
  done

  for RT in $(aws ec2 describe-route-tables --region "${AWS_REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Project,Values=${PROJECT_TAG}" \
    --query "RouteTables[].RouteTableId" --output text); do
    reintentar aws ec2 delete-route-table --region "${AWS_REGION}" --route-table-id "${RT}"
  done

  for IGW_ID in $(aws ec2 describe-internet-gateways --region "${AWS_REGION}" \
    --filters "Name=attachment.vpc-id,Values=${VPC_ID}" \
    --query "InternetGateways[].InternetGatewayId" --output text); do
    reintentar aws ec2 detach-internet-gateway --region "${AWS_REGION}" --internet-gateway-id "${IGW_ID}" --vpc-id "${VPC_ID}"
    reintentar aws ec2 delete-internet-gateway --region "${AWS_REGION}" --internet-gateway-id "${IGW_ID}"
  done

  reintentar aws ec2 delete-vpc --region "${AWS_REGION}" --vpc-id "${VPC_ID}"
done

# --force-delete devuelve el control antes de que el grupo desaparezca: AWS lo mantiene en
# "Delete in progress" unos minutos. Se espera aquí, al final, para aprovechar el tiempo
# que ya ha pasado borrando el ALB, el NAT Gateway y la red (INC-14).
echo "Esperando a que AWS termine de borrar el Auto Scaling Group (máximo 10 min)..."
for _ in $(seq 1 40); do
  ESTADO_ASG=$(aws autoscaling describe-auto-scaling-groups --region "${AWS_REGION}" \
    --auto-scaling-group-names "${PROJECT_TAG}-asg" \
    --query "AutoScalingGroups[].AutoScalingGroupName" --output text 2>/dev/null || echo "sin respuesta")
  [[ -n "${ESTADO_ASG}" && "${ESTADO_ASG}" != "None" ]] || break
  sleep 15
done

echo "=== Verificación final ==="
QUEDAN="$(aws ec2 describe-instances --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[].Instances[].InstanceId" --output text)
$(aws elbv2 describe-load-balancers --region "${AWS_REGION}" \
  --query "LoadBalancers[?LoadBalancerName=='${PROJECT_TAG}-alb'].LoadBalancerName" --output text)
$(aws autoscaling describe-auto-scaling-groups --region "${AWS_REGION}" \
  --auto-scaling-group-names "${PROJECT_TAG}-asg" --query "AutoScalingGroups[].AutoScalingGroupName" --output text)
$(aws ec2 describe-vpcs --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" --query "Vpcs[].VpcId" --output text)
$(aws ec2 describe-nat-gateways --region "${AWS_REGION}" \
  --filter "Name=tag:Project,Values=${PROJECT_TAG}" "Name=state,Values=pending,available,failed,deleting" \
  --query "NatGateways[].NatGatewayId" --output text)
$(aws ec2 describe-addresses --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" --query "Addresses[].PublicIp" --output text)"
if [[ -z "${QUEDAN//[[:space:]]/}" ]]; then
  echo "Todo borrado: no quedan instancias, balanceador, grupo autoescalado, NAT Gateway, IP ni red."
else
  echo "AVISO: todavía quedan recursos. Repite ./destruir_entorno.sh y, si siguen, míralos en la consola:" >&2
  echo "${QUEDAN}" >&2
  exit 1
fi
