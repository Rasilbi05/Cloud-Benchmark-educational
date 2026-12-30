#!/bin/bash
# Crea el entorno de AWS (red, ALB, grupo autoescalado y generador k6).
# Uso: ./crear_entorno.sh [--si]     (--si omite la confirmación)
# Para borrarlo todo: ./destruir_entorno.sh
set -euo pipefail

error() { echo "ERROR: $*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  source "${SCRIPT_DIR}/config.env"
else
  error "Falta ${SCRIPT_DIR}/config.env."
fi

[[ -f "${CLOUD_INIT}" ]] || error "No existe el cloud-init ${CLOUD_INIT}."

# 0. Comprobaciones previas (solo lectura): mejor fallar aquí que a medio desplegar
CUENTA=$(aws sts get-caller-identity --query Account --output text) \
  || error "La CLI de AWS no tiene credenciales válidas."

# Restos de un despliegue anterior: los nombres chocarían
RESTOS=$(aws ec2 describe-vpcs --region "${AWS_REGION}" \
  --filters "Name=tag:Project,Values=${PROJECT_TAG}" --query "Vpcs[].VpcId" --output text)
[[ -z "${RESTOS}" ]] || error "Ya hay recursos de ${PROJECT_TAG} (${RESTOS}). Ejecuta antes ./destruir_entorno.sh"

# CLAUDE.md: no desplegar sin presupuesto y alerta de gasto
if [[ "${ACPD_SIN_PRESUPUESTO:-0}" != "1" ]]; then
  N_PRES=$(aws budgets describe-budgets --account-id "${CUENTA}" \
    --query "Budgets[].BudgetName" --output text 2>/dev/null || true)
  [[ -n "${N_PRES}" && "${N_PRES}" != "None" ]] || error "No se detecta ningún presupuesto en AWS Budgets. Si existe, exporta ACPD_SIN_PRESUPUESTO=1."
fi

# El plan gratuito solo deja lanzar tipos «free-tier-eligible», y --dry-run no lo detecta (INC-09)
PLAN=$(aws freetier get-account-plan-state --region us-east-1 \
  --query accountPlanType --output text 2>/dev/null || echo DESCONOCIDO)
if [[ "${PLAN}" == "FREE" ]]; then
  APTOS=$(aws ec2 describe-instance-types --region "${AWS_REGION}" \
    --filters "Name=free-tier-eligible,Values=true" --query "InstanceTypes[].InstanceType" --output text | tr '\t\n' '  ')
  [[ " ${APTOS} " == *" ${INSTANCE_TYPE} "* ]] \
    || error "La cuenta está en el plan gratuito y no permite ${INSTANCE_TYPE}. Tipos permitidos: ${APTOS}"
fi

if [[ -z "${GEN_SSH_ORIGEN}" ]]; then
  MI_IP=$(curl -s -m 5 https://checkip.amazonaws.com || true)
  [[ -n "${MI_IP}" ]] || error "No se pudo averiguar tu IP pública. Define GEN_SSH_ORIGEN."
  GEN_SSH_ORIGEN="${MI_IP}/32"
fi

if [[ "${1:-}" != "--si" ]]; then
  echo "Se van a CREAR recursos de pago en ${AWS_REGION}: 1 ALB, 1 NAT Gateway, de ${ASG_MIN} a ${ASG_MAX} VMs y 1 generador (${INSTANCE_TYPE})."
  read -r -p "¿Continuar? Escribe 'crear': " RESP
  [[ "${RESP}" == "crear" ]] || error "Cancelado."
fi

trap 'echo "ERROR: el despliegue ha fallado a medias. Ejecuta ./destruir_entorno.sh para no dejar recursos de pago." >&2' ERR

echo "=== Desplegando arquitectura ${PROJECT_TAG} en ${AWS_REGION} ==="

# 1. Obtener AMI oficial de Ubuntu 24.04 LTS en eu-north-1
AMI_ID=$(aws ssm get-parameter \
  --region "${AWS_REGION}" \
  --name "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id" \
  --query "Parameter.Value" --output text)

# 2. Obtener dos zonas de disponibilidad (AZ1 para el ASG, AZ2 para el generador k6)
AZS=($(aws ec2 describe-availability-zones --region "${AWS_REGION}" \
  --filters "Name=state,Values=available" \
  --query "AvailabilityZones[0:2].ZoneName" --output text))
AZ_APP="${AZS[0]}"
AZ_GEN="${AZS[1]}"
echo "Zona grupo autoescalado: ${AZ_APP} | Zona generador k6: ${AZ_GEN}"

# 3. Crear VPC, Internet Gateway y Subredes
VPC_ID=$(aws ec2 create-vpc --region "${AWS_REGION}" --cidr-block 10.10.0.0/16 \
  --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${PROJECT_TAG}-vpc},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Vpc.VpcId" --output text)
aws ec2 modify-vpc-attribute --region "${AWS_REGION}" --vpc-id "${VPC_ID}" --enable-dns-hostnames

IGW_ID=$(aws ec2 create-internet-gateway --region "${AWS_REGION}" \
  --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=${PROJECT_TAG}-igw},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "InternetGateway.InternetGatewayId" --output text)
aws ec2 attach-internet-gateway --region "${AWS_REGION}" --vpc-id "${VPC_ID}" --internet-gateway-id "${IGW_ID}"

# Subred pública en la zona del grupo: balanceador y NAT Gateway
SUBNET_PUB=$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --cidr-block 10.10.0.0/24 --availability-zone "${AZ_APP}" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-subnet-pub},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Subnet.SubnetId" --output text)

# Subred privada de las VMs web: salen a Internet por el NAT Gateway, como en Azure
SUBNET_APP=$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --cidr-block 10.10.1.0/24 --availability-zone "${AZ_APP}" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-subnet-app},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Subnet.SubnetId" --output text)

SUBNET_GEN=$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --cidr-block 10.10.2.0/24 --availability-zone "${AZ_GEN}" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-subnet-gen},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Subnet.SubnetId" --output text)

aws ec2 modify-subnet-attribute --region "${AWS_REGION}" --subnet-id "${SUBNET_GEN}" --map-public-ip-on-launch

RT_ID=$(aws ec2 create-route-table --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${PROJECT_TAG}-rt},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "RouteTable.RouteTableId" --output text)
aws ec2 create-route --region "${AWS_REGION}" --route-table-id "${RT_ID}" --destination-cidr-block 0.0.0.0/0 --gateway-id "${IGW_ID}" > /dev/null
aws ec2 associate-route-table --region "${AWS_REGION}" --subnet-id "${SUBNET_PUB}" --route-table-id "${RT_ID}" > /dev/null
aws ec2 associate-route-table --region "${AWS_REGION}" --subnet-id "${SUBNET_GEN}" --route-table-id "${RT_ID}" > /dev/null

echo "Creando NAT Gateway (tarda un par de minutos)..."
EIP_ID=$(aws ec2 allocate-address --region "${AWS_REGION}" --domain vpc \
  --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=${PROJECT_TAG}-eip-nat},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "AllocationId" --output text)
NAT_ID=$(aws ec2 create-nat-gateway --region "${AWS_REGION}" --subnet-id "${SUBNET_PUB}" --allocation-id "${EIP_ID}" \
  --tag-specifications "ResourceType=natgateway,Tags=[{Key=Name,Value=${PROJECT_TAG}-nat},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "NatGateway.NatGatewayId" --output text)
aws ec2 wait nat-gateway-available --region "${AWS_REGION}" --nat-gateway-ids "${NAT_ID}"
RT_PRIV=$(aws ec2 create-route-table --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${PROJECT_TAG}-rt-priv},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "RouteTable.RouteTableId" --output text)
aws ec2 create-route --region "${AWS_REGION}" --route-table-id "${RT_PRIV}" --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "${NAT_ID}" > /dev/null
aws ec2 associate-route-table --region "${AWS_REGION}" --subnet-id "${SUBNET_APP}" --route-table-id "${RT_PRIV}" > /dev/null

# 4. Security Groups (ALB, App y Generador k6)
SG_ALB=$(aws ec2 create-security-group --region "${AWS_REGION}" --group-name "${PROJECT_TAG}-sg-alb" \
  --description "ALB HTTP" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "GroupId" --output text)
aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${SG_ALB}" --protocol tcp --port 80 --cidr 0.0.0.0/0 > /dev/null

SG_APP=$(aws ec2 create-security-group --region "${AWS_REGION}" --group-name "${PROJECT_TAG}-sg-app" \
  --description "Web servers" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "GroupId" --output text)
aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${SG_APP}" --protocol tcp --port "${APP_PORT}" --source-group "${SG_ALB}" > /dev/null
# Sin SSH a las VMs web, igual que en Azure (el NSG solo abre el 80 desde el balanceador)

SG_GEN=$(aws ec2 create-security-group --region "${AWS_REGION}" --group-name "${PROJECT_TAG}-sg-gen" \
  --description "k6 load generator" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "GroupId" --output text)
aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${SG_GEN}" --protocol tcp --port 22 --cidr "${GEN_SSH_ORIGEN}" > /dev/null

# 5. Target Group y Application Load Balancer
TG_ARN=$(aws elbv2 create-target-group --region "${AWS_REGION}" --name "${PROJECT_TAG}-tg" \
  --protocol HTTP --port "${APP_PORT}" --vpc-id "${VPC_ID}" \
  --health-check-path "${HEALTH_PATH}" --health-check-interval-seconds "${HEALTH_INTERVAL}" \
  --health-check-timeout-seconds "${HEALTH_TIMEOUT}" \
  --healthy-threshold-count "${HEALTH_HEALTHY}" --unhealthy-threshold-count "${HEALTH_UNHEALTHY}" \
  --tags "Key=Project,Value=${PROJECT_TAG}" \
  --query "TargetGroups[0].TargetGroupArn" --output text)

ALB_INFO=$(aws elbv2 create-load-balancer --region "${AWS_REGION}" --name "${PROJECT_TAG}-alb" \
  --subnets "${SUBNET_PUB}" "${SUBNET_GEN}" --security-groups "${SG_ALB}" \
  --scheme internet-facing --type application \
  --tags "Key=Project,Value=${PROJECT_TAG}" \
  --query "LoadBalancers[0].[LoadBalancerArn,DNSName]" --output text)
ALB_ARN=$(echo "${ALB_INFO}" | awk '{print $1}')
ALB_DNS=$(echo "${ALB_INFO}" | awk '{print $2}')

aws elbv2 modify-load-balancer-attributes --region "${AWS_REGION}" --load-balancer-arn "${ALB_ARN}" \
  --attributes "Key=idle_timeout.timeout_seconds,Value=${ALB_TIMEOUT}" > /dev/null

aws elbv2 create-listener --region "${AWS_REGION}" --load-balancer-arn "${ALB_ARN}" \
  --protocol HTTP --port 80 --default-actions "Type=forward,TargetGroupArn=${TG_ARN}" > /dev/null

# 6. Launch Template y Auto Scaling Group (mín. 2, máx. 3 en 1 sola zona: SUBNET_APP)
# (base64 sin -w: en macOS esa opción no funciona con un fichero)
# Los tipos T van en modo «unlimited» (INC-10). Otros tipos no admiten este parámetro.
CREDITOS=""
case "${INSTANCE_TYPE}" in
  t*) CREDITOS='"CreditSpecification": {"CpuCredits": "unlimited"},' ;;
esac
USER_DATA_B64=$(base64 < "${CLOUD_INIT}" | tr -d '\n')
aws ec2 create-launch-template --region "${AWS_REGION}" --launch-template-name "${PROJECT_TAG}-lt" \
  --tag-specifications "ResourceType=launch-template,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
  --launch-template-data "{
    \"ImageId\": \"${AMI_ID}\",
    \"InstanceType\": \"${INSTANCE_TYPE}\",
    \"KeyName\": \"${KEY_NAME}\",
    \"SecurityGroupIds\": [\"${SG_APP}\"],
    ${CREDITOS}
    \"UserData\": \"${USER_DATA_B64}\",
    \"Monitoring\": {\"Enabled\": true},
    \"TagSpecifications\": [{
      \"ResourceType\": \"instance\",
      \"Tags\": [{\"Key\": \"Name\", \"Value\": \"${PROJECT_TAG}-web\"}, {\"Key\": \"Project\", \"Value\": \"${PROJECT_TAG}\"}]
    }]
  }" > /dev/null

aws autoscaling create-auto-scaling-group --region "${AWS_REGION}" \
  --auto-scaling-group-name "${PROJECT_TAG}-asg" \
  --launch-template "LaunchTemplateName=${PROJECT_TAG}-lt,Version=\$Latest" \
  --min-size "${ASG_MIN}" --max-size "${ASG_MAX}" --desired-capacity "${ASG_DESIRED}" \
  --vpc-zone-identifier "${SUBNET_APP}" \
  --target-group-arns "${TG_ARN}" \
  --health-check-type ELB --health-check-grace-period "${HEALTH_GRACE_SECONDS}" \
  --tags "Key=Project,Value=${PROJECT_TAG},PropagateAtLaunch=true"

# Políticas y alarmas de CloudWatch. Paridad con Azure: CPU media de toda la ventana
# (un solo periodo de 5 o 10 min), no varios minutos seguidos por encima del umbral.
SCALE_OUT_ARN=$(aws autoscaling put-scaling-policy --region "${AWS_REGION}" \
  --auto-scaling-group-name "${PROJECT_TAG}-asg" --policy-name "${PROJECT_TAG}-scale-out" \
  --adjustment-type ChangeInCapacity --scaling-adjustment 1 --cooldown "${COOLDOWN_SECONDS}" \
  --query "PolicyARN" --output text)

SCALE_IN_ARN=$(aws autoscaling put-scaling-policy --region "${AWS_REGION}" \
  --auto-scaling-group-name "${PROJECT_TAG}-asg" --policy-name "${PROJECT_TAG}-scale-in" \
  --adjustment-type ChangeInCapacity --scaling-adjustment -1 --cooldown "${COOLDOWN_SECONDS}" \
  --query "PolicyARN" --output text)

aws cloudwatch put-metric-alarm --region "${AWS_REGION}" \
  --alarm-name "${PROJECT_TAG}-cpu-high" --metric-name CPUUtilization --namespace AWS/EC2 \
  --statistic Average --period "${SCALE_OUT_WINDOW}" --threshold "${SCALE_OUT_CPU}" --comparison-operator GreaterThanThreshold \
  --dimensions "Name=AutoScalingGroupName,Value=${PROJECT_TAG}-asg" \
  --evaluation-periods 1 --alarm-actions "${SCALE_OUT_ARN}"

aws cloudwatch put-metric-alarm --region "${AWS_REGION}" \
  --alarm-name "${PROJECT_TAG}-cpu-low" --metric-name CPUUtilization --namespace AWS/EC2 \
  --statistic Average --period "${SCALE_IN_WINDOW}" --threshold "${SCALE_IN_CPU}" --comparison-operator LessThanThreshold \
  --dimensions "Name=AutoScalingGroupName,Value=${PROJECT_TAG}-asg" \
  --evaluation-periods 1 --alarm-actions "${SCALE_IN_ARN}"

# 7. Instancia generadora de carga (k6) en AZ_GEN. Su cloud-init es una copia del de Azure
GEN_ID=$(aws ec2 run-instances --region "${AWS_REGION}" \
  --image-id "${AMI_ID}" --instance-type "${INSTANCE_TYPE}" --key-name "${KEY_NAME}" \
  --subnet-id "${SUBNET_GEN}" --security-group-ids "${SG_GEN}" \
  --user-data "file://${SCRIPT_DIR}/cloud-init-generador.yaml" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${PROJECT_TAG}-generator},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Instances[0].InstanceId" --output text)

aws ec2 wait instance-running --region "${AWS_REGION}" --instance-ids "${GEN_ID}"
GEN_IP=$(aws ec2 describe-instances --region "${AWS_REGION}" --instance-ids "${GEN_ID}" \
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text)

echo ""
echo "=== Despliegue completado ==="
echo "URL Balanceador (ALB): http://${ALB_DNS}"
echo "IP Generador k6:       ${GEN_IP} (ssh -i ~/.ssh/${KEY_NAME}.pem ubuntu@${GEN_IP})"
echo "App desplegada:        ${CLOUD_INIT}"
echo "Las VMs web tardan unos minutos en estar sanas: hasta entonces el ALB responde 502 o 503."
echo "Recuerda ejecutar ./destruir_entorno.sh al terminar tus pruebas."
