# Guía de despliegue en AWS (borrador)

Pasos para montar el entorno de AWS desde cero con los scripts de `infra/aws/`. Se irá completando con los comandos y resultados reales de cada despliegue.

> Estado (12 dic 2026): primer despliegue completo probado en `eu-north-1` (VPC, NAT Gateway, ALB, ASG con 2 `t3.medium`, reparto alterno en `/work`, acceso SSH al generador y prueba de caída/recuperación controlada en 49 s con `prueba-fallo.sh`). Pendiente ejecutar `./destruir_entorno.sh` al cierre de sesión para detener el consumo.

## Punto de partida

* Linux o WSL (Ubuntu) con Bash, `curl` y [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) (con AWS CLI v1 en Ubuntu 24.04 falla con `badly formed help string`).

* Credenciales configuradas con `aws configure` para un usuario IAM en `eu-north-1` (Estocolmo), única región permitida por las políticas SCP de la cuenta.

* Un par de claves (*Key Pair*) creado en `eu-north-1` (por ejemplo, `acpd-aws-key`) y guardado en local con permisos `chmod 400 ~/.ssh/acpd-aws-key.pem`.

* Cuenta migrada del plan gratuito restringido (*Free Plan*) al plan estándar de pago por uso para poder lanzar instancias `t3.medium` consumiendo los créditos educativos (ver INC-09 en `incidencias.md`).

* Un presupuesto con alerta en AWS Budgets. El script `crear_entorno.sh` comprueba su existencia y se niega a desplegar si no lo detecta (salvo que se exporte `ACPD_SIN_PRESUPUESTO=1` si el usuario IAM no tiene acceso a facturación).

## Configuración

```
cd infra/aws
# Edita config.env: KEY_NAME (nombre del Key Pair en eu-north-1) y GEN_SSH_ORIGEN (opcional)

```

Todos los parámetros (región, tipo de instancia, mín./máx. del ASG, *health check*, umbrales y ventanas de escalado) están centralizados en `config.env`.

Las VMs web instalan la app real con `app/cloud-init.yaml`, el mismo fichero que en Azure. Para probar solo la infraestructura con la app de prueba: `CLOUD_INIT=user-data-app.sh ./crear_entorno.sh`.

## Ficheros

| Fichero | Qué hace | 
| ----- | ----- | 
| `config.env` | Parámetros de despliegue (región, tamaños, umbrales de escalado y clave SSH) | 
| `crear_entorno.sh` | Crea VPC, subredes, NAT Gateway, Security Groups, ALB, Launch Template, ASG y generador `k6` | 
| `destruir_entorno.sh` | Borra todos los recursos con etiqueta `Project=acpd-bench`, con reintentos ante `DependencyViolation`, y espera a que desaparezca el ASG (INC-14) | 
| `prueba-fallo.sh` | Apaga de golpe una VM sana del ASG (`parar`) suspendiendo la sustitución y la vuelve a arrancar (`arrancar <id>`) | 
| `user-data-app.sh` | Opcional. App de prueba: stub de Nginx con `/health` y `/work` de prueba (solo caracteres ASCII, ver INC-08) | 
| `cloud-init-generador.yaml` | Instala `k6` y herramientas de carga en la instancia generadora | 

## Pasos

Los scripts `crear_entorno.sh` y `destruir_entorno.sh` piden confirmación interactiva (`crear` / `borrar`), que puede omitirse pasando `--si`.

1. **Despliegue completo:** `./crear_entorno.sh` (3-4 min)

   * Valida credenciales, ausencia de VPC previa de `acpd-bench`, presupuesto en AWS Budgets y plan de cuenta.

   * Crea VPC `10.10.0.0/16` con tres subredes: `subnet-pub` (`10.10.0.0/24` en AZ1 para ALB y NAT Gateway), `subnet-app` (`10.10.1.0/24` privada en AZ1 para las VMs web) y `subnet-gen` (`10.10.2.0/24` pública en AZ2 para el ALB y el generador `k6`).

   * Levanta el Application Load Balancer (`acpd-bench-alb`), el Target Group (`GET /health` en puerto 80) y el Auto Scaling Group (`acpd-bench-asg`) con 2 instancias `t3.medium` en modo `unlimited` (ver INC-10) y alarmas de CloudWatch (CPU > 70 % durante 5 min sube 1; CPU < 30 % durante 10 min baja 1).

   * Lanza la instancia generadora `t3.medium` en AZ2 con acceso SSH restringido a `GEN_SSH_ORIGEN`.

2. **Comprobar salud y reparto:** esperar unos minutos tras finalizar el script (la app real tarda más que la de prueba) y consultar `/health` y `/work` contra el DNS del ALB.

3. **Comprobar generador `k6`:** conectar por SSH (`ssh -i ~/.ssh/acpd-aws-key.pem ubuntu@<IP_GENERADOR>`) y verificar `k6 version`.

4. **Prueba de fallo controlado:** `./prueba-fallo.sh parar` para apagar una VM web y `./prueba-fallo.sh arrancar <id>` para recuperarla.

5. **Al terminar la sesión:** `./destruir_entorno.sh` y comprobar el mensaje final de limpieza completa.

## Resultados de verificación (12 dic 2026)

### 1. Endpoints del balanceador (`user-data-app.sh` y ALB)

* **DNS del ALB:** `http://acpd-bench-alb-916552251.eu-north-1.elb.amazonaws.com`

* **Comprobación de salud (`/health`):**

  ```
  $ curl -i http://acpd-bench-alb-916552251.eu-north-1.elb.amazonaws.com/health
  HTTP/1.1 200 OK
  Date: Sat, 12 Dec 2026 17:48:11 GMT
  Content-Type: text/plain
  Content-Length: 2
  Connection: keep-alive
  Server: nginx/1.24.0 (Ubuntu)
  
  ```

* **Reparto de peticiones (`/work`):** se alternan las respuestas entre las dos instancias web de la subred privada `10.10.1.0/24` (`ip-10-10-1-127` e `ip-10-10-1-184`):

  ```
  $ for i in {1..6}; do curl -s http://acpd-bench-alb-916552251.eu-north-1.elb.amazonaws.com/work; echo ""; done
  {"host":"ip-10-10-1-127","n":0,"ms":0}
  {"host":"ip-10-10-1-184","n":0,"ms":0}
  {"host":"ip-10-10-1-127","n":0,"ms":0}
  {"host":"ip-10-10-1-127","n":0,"ms":0}
  {"host":"ip-10-10-1-184","n":0,"ms":0}
  {"host":"ip-10-10-1-127","n":0,"ms":0}
  
  ```

### 2. Acceso SSH a la VM generadora

* **IP pública:** `13.53.132.213` | **IP privada (AZ2):** `10.10.2.182`

* Conexión verificada correctamente como usuario `ubuntu@ip-10-10-2-182`.

### 3. Prueba de caída y recuperación (`prueba-fallo.sh`)

1. **Apagado brusco (`parar`):** se detuvo la instancia `i-02204ca8599c8b31e` (`ip-10-10-1-184`) a las `2026-12-12T17:50:35Z` tras suspender los procesos `HealthCheck` y `ReplaceUnhealthy` del ASG.

2. **Comportamiento durante la caída:** el ALB dejó de enrutar tráfico a la instancia apagada y sirvió todas las peticiones a través de la instancia superviviente (`ip-10-10-1-127`) sin errores:

   ```
   $ for i in {1..4}; do curl -s http://acpd-bench-alb-916552251.eu-north-1.elb.amazonaws.com/work; echo ""; done
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   
   ```

3. **Recuperación (`arrancar`):** arranque solicitado a las `2026-12-12T17:51:37Z` y registrada como `InService` (sana de nuevo en el Target Group) a las `2026-12-12T17:52:26Z` (**49 s** desde la orden de arranque, con consulta del *health check* cada 15 s), reactivando los procesos del ASG y recuperando el reparto entre ambos hosts:

   ```
   $ for i in {1..4}; do curl -s http://acpd-bench-alb-916552251.eu-north-1.elb.amazonaws.com/work; echo ""; done
   {"host":"ip-10-10-1-184","n":0,"ms":0}
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   {"host":"ip-10-10-1-127","n":0,"ms":0}
   
   ```

## Decisiones de diseño

* **Subred privada + NAT Gateway para las VMs web.** Replica la topología de Azure: las instancias del ASG viven en `10.10.1.0/24` sin IP pública ni puerto 22 abierto, recibiendo tráfico HTTP únicamente desde el Security Group del ALB y saliendo a Internet a través del NAT Gateway de `subnet-pub` para instalar paquetes durante el arranque.

* **Modo `unlimited` en instancias `t3.medium`.** Se configura `"CpuCredits": "unlimited"` en el Launch Template para evitar estrangulamiento (*throttling*) de CPU durante las pruebas sostenidas con `k6` (ver INC-10).

* **Suspensión temporal de `ReplaceUnhealthy` en `prueba-fallo.sh`.** Por defecto, el ASG con *health check* de tipo `ELB` reemplaza automáticamente cualquier instancia parada o enferma lanzando una nueva. Para mantener paridad con la prueba de Azure (donde se apaga y vuelve a encender la misma VM sin sustituirla), `prueba-fallo.sh` suspende `HealthCheck` y `ReplaceUnhealthy` al parar y los reactiva solo cuando la instancia vuelve a estar sana en el Target Group.

* **Reintentos ante `DependencyViolation` en `destruir_entorno.sh`.** Tras borrar el ALB, AWS tarda unos segundos en liberar sus interfaces de red (ENI); la función `reintentar` espera en intervalos de 10 s (hasta 3 min) antes de eliminar subredes, tablas de rutas, Internet Gateway y VPC.

## Paridad con Azure

| Parámetro | AWS (`infra/aws/`) | Azure (`infra/azure/`) | Nota | 
| ----- | ----- | ----- | ----- | 
| Tipo de instancia | `t3.medium` (2 vCPU, 4 GiB, *burstable*, modo `unlimited`) | `Standard_B2als_v2` (2 vCPU, 4 GiB, *burstable*) | Misma capacidad y familia *burstable* | 
| Health check | Target Group del ALB: `/health`, puerto 80 | Application Gateway: `/health`, puerto 80, cada 10 s, timeout 5 s, 2 fallos | En el ALB existe umbral de «sano» configurable; en Azure basta 1 sonda correcta | 
| Escalado | EC2 Auto Scaling: CPU > 70 % (5 min) sube 1; < 30 % (10 min) baja 1; cooldown 5 min | VMSS Autoscale: mismos umbrales y ventanas | Evalúa la CPU media de un único periodo en ambas nubes | 
| Zonas del balanceador | El ALB exige al menos 2 subredes en zonas distintas (`AZ1` y `AZ2`) | Application Gateway regional (sin zona fijada) | Las VMs web sí van en una sola zona en ambas nubes | 
| Escalado del balanceador | El ALB escala automáticamente | Autoescalado del gateway de 1 a 3 instancias | Sin equivalente exacto configurable en ALB | 
| Timeout de petición al backend | Idle timeout del ALB: 60 s (`ALB_TIMEOUT`) | Request timeout: 60 s (`APPGW_TIMEOUT`) | Nginx 60 s y Gunicorn 30 s; `N_MAX` queda por debajo | 
| Sustitución de VMs caídas | Activa por defecto en ASG (`ELB`); suspendida durante `prueba-fallo.sh` | Pendiente de activar reparaciones automáticas en VMSS | Comportamiento alineado para la prueba de caída y recuperación | 
