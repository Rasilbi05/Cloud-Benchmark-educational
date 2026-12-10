#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  source "${SCRIPT_DIR}/config.env"
else
  echo "ERROR: Falta ${SCRIPT_DIR}/config.env. Copia config.env.example a config.env primero."
  exit 1
fi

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

SUBNET_APP=$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --cidr-block 10.10.1.0/24 --availability-zone "${AZ_APP}" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-subnet-app},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Subnet.SubnetId" --output text)

SUBNET_GEN=$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --cidr-block 10.10.2.0/24 --availability-zone "${AZ_GEN}" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-subnet-gen},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Subnet.SubnetId" --output text)

aws ec2 modify-subnet-attribute --region "${AWS_REGION}" --subnet-id "${SUBNET_APP}" --map-public-ip-on-launch
aws ec2 modify-subnet-attribute --region "${AWS_REGION}" --subnet-id "${SUBNET_GEN}" --map-public-ip-on-launch

RT_ID=$(aws ec2 create-route-table --region "${AWS_REGION}" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${PROJECT_TAG}-rt},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "RouteTable.RouteTableId" --output text)
aws ec2 create-route --region "${AWS_REGION}" --route-table-id "${RT_ID}" --destination-cidr-block 0.0.0.0/0 --gateway-id "${IGW_ID}" > /dev/null
aws ec2 associate-route-table --region "${AWS_REGION}" --subnet-id "${SUBNET_APP}" --route-table-id "${RT_ID}" > /dev/null
aws ec2 associate-route-table --region "${AWS_REGION}" --subnet-id "${SUBNET_GEN}" --route-table-id "${RT_ID}" > /dev/null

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
aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${SG_APP}" --protocol tcp --port 80 --source-group "${SG_ALB}" > /dev/null
aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${SG_APP}" --protocol tcp --port 22 --cidr 0.0.0.0/0 > /dev/null

SG_GEN=$(aws ec2 create-security-group --region "${AWS_REGION}" --group-name "${PROJECT_TAG}-sg-gen" \
  --description "k6 load generator" --vpc-id "${VPC_ID}" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "GroupId" --output text)
aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${SG_GEN}" --protocol tcp --port 22 --cidr 0.0.0.0/0 > /dev/null

# 5. Target Group y Application Load Balancer
TG_ARN=$(aws elbv2 create-target-group --region "${AWS_REGION}" --name "${PROJECT_TAG}-tg" \
  --protocol HTTP --port "${APP_PORT}" --vpc-id "${VPC_ID}" \
  --health-check-path "${HEALTH_PATH}" --health-check-interval-seconds 15 \
  --health-check-timeout-seconds 5 --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
  --tags "Key=Project,Value=${PROJECT_TAG}" \
  --query "TargetGroups[0].TargetGroupArn" --output text)

ALB_INFO=$(aws elbv2 create-load-balancer --region "${AWS_REGION}" --name "${PROJECT_TAG}-alb" \
  --subnets "${SUBNET_APP}" "${SUBNET_GEN}" --security-groups "${SG_ALB}" \
  --scheme internet-facing --type application \
  --tags "Key=Project,Value=${PROJECT_TAG}" \
  --query "LoadBalancers[0].[LoadBalancerArn,DNSName]" --output text)
ALB_ARN=$(echo "${ALB_INFO}" | awk '{print $1}')
ALB_DNS=$(echo "${ALB_INFO}" | awk '{print $2}')

aws elbv2 create-listener --region "${AWS_REGION}" --load-balancer-arn "${ALB_ARN}" \
  --protocol HTTP --port 80 --default-actions "Type=forward,TargetGroupArn=${TG_ARN}" > /dev/null

# 6. Launch Template y Auto Scaling Group (mín. 2, máx. 3 en 1 sola zona: SUBNET_APP)
USER_DATA_B64=$(base64 -w 0 "${SCRIPT_DIR}/user-data-app.sh")
aws ec2 create-launch-template --region "${AWS_REGION}" --launch-template-name "${PROJECT_TAG}-lt" \
  --tag-specifications "ResourceType=launch-template,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
  --launch-template-data "{
    \"ImageId\": \"${AMI_ID}\",
    \"InstanceType\": \"${INSTANCE_TYPE}\",
    \"KeyName\": \"${KEY_NAME}\",
    \"SecurityGroupIds\": [\"${SG_APP}\"],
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
  --health-check-type ELB --health-check-grace-period 120 \
  --tags "Key=Project,Value=${PROJECT_TAG},PropagateAtLaunch=true"

# Políticas y alarmas de CloudWatch (1 minuto de resolución)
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
  --statistic Average --period 60 --threshold "${SCALE_OUT_CPU}" --comparison-operator GreaterThanThreshold \
  --dimensions "Name=AutoScalingGroupName,Value=${PROJECT_TAG}-asg" \
  --evaluation-periods 2 --alarm-actions "${SCALE_OUT_ARN}"

aws cloudwatch put-metric-alarm --region "${AWS_REGION}" \
  --alarm-name "${PROJECT_TAG}-cpu-low" --metric-name CPUUtilization --namespace AWS/EC2 \
  --statistic Average --period 60 --threshold "${SCALE_IN_CPU}" --comparison-operator LessThanThreshold \
  --dimensions "Name=AutoScalingGroupName,Value=${PROJECT_TAG}-asg" \
  --evaluation-periods 3 --alarm-actions "${SCALE_IN_ARN}"

# 7. Instancia generadora de carga (k6) en AZ_GEN
GEN_USER_DATA=$(cat << 'EOF' | base64 -w 0
#!/bin/bash
set -euo pipefail
apt-get update -y
apt-get install -y gpg k6 || {
  gpg -k
  gpg --no-default-keyring --keyring /usr/share/keyrings/k6-archive-keyring.gpg --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69
  echo "deb [signed-by=/usr/share/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main" | tee /etc/apt/sources.list.d/k6.list
  apt-get update -y && apt-get install -y k6
}
EOF
)

GEN_ID=$(aws ec2 run-instances --region "${AWS_REGION}" \
  --image-id "${AMI_ID}" --instance-type "${INSTANCE_TYPE}" --key-name "${KEY_NAME}" \
  --subnet-id "${SUBNET_GEN}" --security-group-ids "${SG_GEN}" \
  --user-data "${GEN_USER_DATA}" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${PROJECT_TAG}-generator},{Key=Project,Value=${PROJECT_TAG}}]" \
  --query "Instances[0].InstanceId" --output text)

aws ec2 wait instance-running --region "${AWS_REGION}" --instance-ids "${GEN_ID}"
GEN_IP=$(aws ec2 describe-instances --region "${AWS_REGION}" --instance-ids "${GEN_ID}" \
  --query "Reservations[0].Instances[0].PublicIpAddress" --output text)

echo ""
echo "=== Despliegue completado ==="
echo "URL Balanceador (ALB): http://${ALB_DNS}"
echo "IP Generador k6:       ${GEN_IP} (ssh -i ~/.ssh/${KEY_NAME}.pem ubuntu@${GEN_IP})"
echo "Recuerda ejecutar ./destroy-aws.sh al terminar tus pruebas."