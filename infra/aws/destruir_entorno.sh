#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  source "${SCRIPT_DIR}/config.env"
else
  AWS_REGION="eu-north-1"
  PROJECT_TAG="acpd-bench"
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
  sleep 15
fi

TG_ARN=$(aws elbv2 describe-target-groups --region "${AWS_REGION}" \
  --names "${PROJECT_TAG}-tg" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || true)
if [[ -n "${TG_ARN}" && "${TG_ARN}" != "None" ]]; then
  echo "Eliminando Target Group..."
  aws elbv2 delete-target-group --region "${AWS_REGION}" --target-group-arn "${TG_ARN}"
fi

# 5. Eliminar red (Security Groups, Subredes, Route Table, IGW y VPC)
VPC_ID=$(aws ec2 describe-vpcs --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" --query "Vpcs[0].VpcId" --output text 2>/dev/null || true)

if [[ -n "${VPC_ID}" && "${VPC_ID}" != "None" ]]; then
  sleep 20
  echo "Limpiando red en VPC ${VPC_ID}..."
  for SG in $(aws ec2 describe-security-groups --region "${AWS_REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Project,Values=${PROJECT_TAG}" \
    --query "SecurityGroups[].GroupId" --output text); do
    aws ec2 delete-security-group --region "${AWS_REGION}" --group-id "${SG}" 2>/dev/null || true
  done

  for SUBNET in $(aws ec2 describe-subnets --region "${AWS_REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" --query "Subnets[].SubnetId" --output text); do
    aws ec2 delete-subnet --region "${AWS_REGION}" --subnet-id "${SUBNET}"
  done

  for RT in $(aws ec2 describe-route-tables --region "${AWS_REGION}" \
    --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Project,Values=${PROJECT_TAG}" \
    --query "RouteTables[].RouteTableId" --output text); do
    aws ec2 delete-route-table --region "${AWS_REGION}" --route-table-id "${RT}"
  done

  IGW_ID=$(aws ec2 describe-internet-gateways --region "${AWS_REGION}" \
    --filters "Name=attachment.vpc-id,Values=${VPC_ID}" --query "InternetGateways[0].InternetGatewayId" --output text 2>/dev/null || true)
  if [[ -n "${IGW_ID}" && "${IGW_ID}" != "None" ]]; then
    aws ec2 detach-internet-gateway --region "${AWS_REGION}" --internet-gateway-id "${IGW_ID}" --vpc-id "${VPC_ID}"
    aws ec2 delete-internet-gateway --region "${AWS_REGION}" --internet-gateway-id "${IGW_ID}"
  fi

  aws ec2 delete-vpc --region "${AWS_REGION}" --vpc-id "${VPC_ID}"
fi

echo "=== Verificación final ==="
aws ec2 describe-instances --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[].Instances[].InstanceId" --output text
echo "Si la línea anterior está vacía, no quedan instancias activas."