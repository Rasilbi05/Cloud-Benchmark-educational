# Guía de despliegue en AWS (borrador)

Pasos para montar el entorno de AWS desde cero con los scripts de `infra/aws/`. Se irá completando con los comandos y resultados reales de cada despliegue.

> Estado (30 dic 2026): segundo despliegue completo probado en `eu-north-1` **ya con la aplicación real (`app/cloud-init.yaml`)** y el generador actualizado: `/work?n=200000` calcula CPU real (~136–144 ms) alternando entre dos instancias, `k6 v2.4.0` verificado en la VM generadora y entorno destruido por completo con `./destruir_entorno.sh` (ver incidencia puntual `ResourceInUse` al borrar el Target Group en el primer intento).

## Punto de partida

* Linux o WSL (Ubuntu) con Bash, `curl` y [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) (con AWS CLI v1 en Ubuntu 24.04 falla con `badly formed help string`).

* Credenciales configuradas con `aws configure` para un usuario IAM en `eu-north-1` (Estocolmo), única región permitida por las políticas SCP de la cuenta.

* Un par de claves (*Key Pair*) creado en `eu-north-1` (por ejemplo, `acpd-aws-key`) y guardado en local con permisos `chmod 400 ~/.ssh/acpd-aws-key.pem`.

* Cuenta migrada del plan gratuito restringido (*Free Plan*) al plan estándar de pago por uso para poder lanzar instancias `t3.medium` consumiendo los créditos educativos (ver INC-09 en `incidencias.md`).

* Un presupuesto con alerta en AWS Budgets. El script `crear_entorno.sh` comprueba su existencia y se niega a desplegar si no lo detecta (salvo que se exporte `ACPD_SIN_PRESUPUESTO=1` si el usuario IAM no tiene acceso a facturación).

## Configuración

```
cd infra/aws
# Edita config.env directamente (o .env si lo tienes separado e ignorado por git):
# KEY_NAME (nombre del Key Pair en eu-north-1) y GEN_SSH_ORIGEN (opcional)
```

Todos los parámetros (región, tipo de instancia, mín./máx. del ASG, *health check*, `ALB_TIMEOUT=60`, umbrales y ventanas de escalado) están centralizados en la configuración local.

Por defecto, `crear_entorno.sh` despliega la aplicación real usando `CLOUD_INIT` apuntando a `../../app/cloud-init.yaml` (idéntico al de Azure). Si se necesita probar únicamente la infraestructura base con el stub de Nginx, se puede sobreescribir la variable al lanzar el despliegue:

```
CLOUD_INIT=user-data-app.sh ./crear_entorno.sh
```

## Ficheros

| Fichero | Qué hace | 
| ----- | ----- | 
| `config.env` / `.env` | Parámetros de despliegue (región, tamaños, `CLOUD_INIT`, `ALB_TIMEOUT=60`, umbrales y clave SSH) | 
| `crear_entorno.sh` | Crea VPC, subredes, NAT Gateway, Security Groups, ALB (timeout 60 s), Launch Template, ASG y generador `k6` | 
| `destruir_entorno.sh` | Borra todos los recursos con etiqueta `Project=acpd-bench`, con reintentos ante `DependencyViolation` y espera activa de hasta 10 min para el borrado del ASG | 
| `prueba-fallo.sh` | Apaga de golpe una VM sana del ASG (`parar`) suspendiendo la sustitución y la vuelve a arrancar (`arrancar <id>`) | 
| `user-data-app.sh` | Stub de Nginx con `/health` y `/work` de prueba para validar solo infraestructura (`"n":0,"ms":0`, solo ASCII, ver INC-08) | 
| `cloud-init-generador.yaml` | Instala `k6` v2.4.0 y ajusta límites de descriptores (`nofile 65536`) y rango de puertos efímeros | 

## Pasos

Los scripts `crear_entorno.sh` y `destruir_entorno.sh` piden confirmación interactiva (`crear` / `borrar`), que puede omitirse pasando `--si`.

1. **Despliegue completo:** `./crear_entorno.sh` (3-4 min)

   * Valida credenciales, ausencia de VPC previa de `acpd-bench`, presupuesto en AWS Budgets y plan de cuenta.

   * Crea VPC `10.10.0.0/16` con tres subredes: `subnet-pub` (`10.10.0.0/24` en AZ1 para ALB y NAT Gateway), `subnet-app` (`10.10.1.0/24` privada en AZ1 para las VMs web) y `subnet-gen` (`10.10.2.0/24` pública en AZ2 para el ALB y el generador `k6`).

   * Levanta el Application Load Balancer (`acpd-bench-alb`) con `ALB_TIMEOUT=60`, el Target Group (`GET /health` en puerto 80) y el Auto Scaling Group (`acpd-bench-asg`) con 2 instancias `t3.medium` en modo `unlimited` (ver INC-10) usando `app/cloud-init.yaml` y alarmas de CloudWatch (CPU > 70 % durante 5 min sube 1; CPU < 30 % durante 10 min baja 1).

   * Lanza la instancia generadora `t3.medium` en AZ2 con acceso SSH restringido a `GEN_SSH_ORIGEN`.

2. **Comprobar salud y carga real:** esperar unos minutos mientras se instala la app real (es normal que el ALB devuelva `502`/`503` durante este tiempo) y lanzar `curl "http://<DNS del ALB>/work?n=200000"` varias veces. Debe devolver `"n":200000`, `ms > 0` y dos `host` distintos.

3. **Comprobar generador `k6`:** conectar por SSH (`ssh -i ~/.ssh/acpd-aws-key.pem ubuntu@<IP_GENERADOR>`) y verificar `k6 version` (`v2.4.0`).

4. **Prueba de fallo controlado:** `./prueba-fallo.sh parar` para apagar una VM web y `./prueba-fallo.sh arrancar <id>` para recuperarla.

5. **Al terminar la sesión:** `./destruir_entorno.sh` y esperar al mensaje final `Todo borrado`.

## Resultados de verificación

### Sesión 2: Despliegue con la aplicación real y `k6 v2.4.0` (30 dic 2026)

* **DNS del ALB:** `http://acpd-bench-alb-509369902.eu-north-1.elb.amazonaws.com`
* **IP pública del generador `k6`:** `13.61.34.44` (IP privada: `10.10.2.155`)
* **Reparto de peticiones con carga real (`/work?n=200000`):** 9 peticiones consecutivas repartidas entre dos instancias (`ip-10-10-1-195` con 5 peticiones e `ip-10-10-1-75` con 4 peticiones), todas con cálculo real de CPU (`ms` entre `136.07` y `143.55`):

  ```
  $ curl "http://acpd-bench-alb-509369902.eu-north-1.elb.amazonaws.com/work?n=200000"
  {"host":"ip-10-10-1-195","n":200000,"ms":143.43}
  {"host":"ip-10-10-1-75","n":200000,"ms":136.07}
  {"host":"ip-10-10-1-75","n":200000,"ms":141.02}
  {"host":"ip-10-10-1-75","n":200000,"ms":136.88}
  {"host":"ip-10-10-1-195","n":200000,"ms":141.98}
  {"host":"ip-10-10-1-75","n":200000,"ms":139.32}
  {"host":"ip-10-10-1-195","n":200000,"ms":137.06}
  {"host":"ip-10-10-1-195","n":200000,"ms":142.66}
  {"host":"ip-10-10-1-195","n":200000,"ms":143.55}
  ```

* **Verificación de `k6` en el generador (`ubuntu@ip-10-10-2-155`):**

  ```
  $ k6 version
  k6 v2.4.0 (commit/dd9395906d, go1.26.11, linux/amd64)
  ```

* **Destrucción del entorno (`./destruir_entorno.sh`):**
  * **1.er intento:** eliminó las instancias EC2 (`i-03f019f65ff928fb0`, `i-06b9fc7b5519d15b4`, `i-05b957fd7533c986b`), el Launch Template (`acpd-bench-lt`) y el ALB, pero devolvió un error `ResourceInUse` al intentar borrar el Target Group inmediatamente después:

    ```
    aws: [ERROR]: An error occurred (ResourceInUse) when calling the DeleteTargetGroup operation: Target group 'arn:aws:elasticloadbalancing:eu-north-1:165223369136:targetgroup/acpd-bench-tg/1001faafa83036d797' is currently in use by a listener or a rule
    ```

  * **2.º intento:** al ser idempotente, `./destruir_entorno.sh` completó la eliminación del Target Group, NAT Gateway, VPC (`vpc-06df2d14dc6560ddc`) y esperó correctamente a que AWS finalizara el borrado del Auto Scaling Group hasta confirmar:

    ```
    Esperando a que AWS termine de borrar el Auto Scaling Group (máximo 10 min)...
    === Verificación final ===
    Todo borrado: no quedan instancias, balanceador, grupo autoescalado, NAT Gateway, IP ni red.
    ```

### Sesión 1: Despliegue inicial con stub de Nginx y prueba de fallo (12 dic 2026)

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

* **Reparto de peticiones con stub (`/work`):** se alternaron las respuestas entre `ip-10-10-1-127` e `ip-10-10-1-184` (`"n":0,"ms":0`).
* **Acceso SSH a la VM generadora:** IP pública `13.53.132.213` | IP privada `10.10.2.182` (`ubuntu@ip-10-10-2-182`).
* **Prueba de caída y recuperación (`prueba-fallo.sh`):**
  1. **Apagado brusco (`parar`):** se detuvo `i-02204ca8599c8b31e` (`ip-10-10-1-184`) a las `2026-12-12T17:50:35Z` suspendiendo `HealthCheck` y `ReplaceUnhealthy`.
  2. **Durante la caída:** el ALB sirvió todas las peticiones a través de `ip-10-10-1-127` sin errores.
  3. **Recuperación (`arrancar`):** arranque solicitado a las `2026-12-12T17:51:37Z` y registrada como `InService` a las `2026-12-12T17:52:26Z` (**49 s** desde la orden de arranque, con consulta del *health check* cada 15 s), recuperando el reparto entre ambos hosts.

## Decisiones de diseño

* **Subred privada + NAT Gateway para las VMs web.** Replica la topología de Azure: las instancias del ASG viven en `10.10.1.0/24` sin IP pública ni puerto 22 abierto, recibiendo tráfico HTTP únicamente desde el Security Group del ALB y saliendo a Internet a través del NAT Gateway de `subnet-pub` para instalar paquetes durante el arranque.

* **Modo `unlimited` en instancias `t3.medium`.** Se configura `"CpuCredits": "unlimited"` en el Launch Template para evitar estrangulamiento (*throttling*) de CPU durante las pruebas sostenidas con `k6` (ver INC-10).

* **Alineación del timeout del balanceador (`ALB_TIMEOUT=60`).** Se fija explícitamente el *idle timeout* del ALB a 60 s para igualarlo al Application Gateway de Azure (que usa 20 s por defecto).

* **Suspensión temporal de `ReplaceUnhealthy` en `prueba-fallo.sh`.** Por defecto, el ASG con *health check* de tipo `ELB` reemplaza automáticamente cualquier instancia parada o enferma lanzando una nueva. Para mantener paridad con la prueba de Azure (donde se apaga y vuelve a encender la misma VM sin sustituirla), `prueba-fallo.sh` suspende `HealthCheck` y `ReplaceUnhealthy` al parar y los reactiva solo cuando la instancia vuelve a estar sana en el Target Group.

* **Espera activa y reintentos en `destruir_entorno.sh`.** Tras borrar el ALB, AWS tarda unos segundos en liberar sus interfaces de red (ENI) y el ASG se borra de forma asíncrona con `--force-delete`. El script reintenta ante `DependencyViolation` y consulta cada 15 s hasta que desaparece el ASG (máximo 10 min). *(Nota pendiente: envolver también `delete-target-group` en `reintentar` para evitar el fallo puntual `ResourceInUse` visto en la sesión del 30 dic).*

## Paridad con Azure

| Parámetro | AWS (`infra/aws/`) | Azure (`infra/azure/`) | Nota | 
| ----- | ----- | ----- | ----- | 
| Tipo de instancia | `t3.medium` (2 vCPU, 4 GiB, *burstable*, modo `unlimited`) | `Standard_B2als_v2` (2 vCPU, 4 GiB, *burstable*) | Misma capacidad y familia *burstable* | 
| App desplegada | `app/cloud-init.yaml` (`/usr/local/sbin/instalar-app.sh`) | `app/cloud-init.yaml` (idéntico) | Solo ASCII; `runcmd` invoca el script con `bash` | 
| Generador de carga | `cloud-init-generador.yaml` (`k6 v2.4.0`) | `cloud-init-generador.yaml` (`k6 v2.4.0`) | Mismos límites `nofile 65536` y puertos | 
| Health check | Target Group del ALB: `/health`, puerto 80 | Application Gateway: `/health`, puerto 80, cada 10 s, timeout 5 s, 2 fallos | En el ALB existe umbral de «sano» configurable; en Azure basta 1 sonda correcta | 
| Escalado | EC2 Auto Scaling: CPU > 70 % (5 min) sube 1; < 30 % (10 min) baja 1; cooldown 5 min | VMSS Autoscale: mismos umbrales y ventanas | Evalúa la CPU media de un único periodo en ambas nubes | 
| Zonas del balanceador | El ALB exige al menos 2 subredes en zonas distintas (`AZ1` y `AZ2`) | Application Gateway regional (sin zona fijada) | Las VMs web sí van en una sola zona en ambas nubes | 
| Escalado del balanceador | El ALB escala automáticamente | Autoescalado del gateway de 1 a 3 instancias | Sin equivalente exacto configurable en ALB | 
| Timeout de petición al backend | `ALB_TIMEOUT=60` (60 s explícito) | Configurado a 60 s (20 s por defecto) | Alineado con Gunicorn y Nginx | 
| Sustitución de VMs caídas | Activa por defecto en ASG (`ELB`); suspendida durante `prueba-fallo.sh` | Pendiente de activar reparaciones automáticas en VMSS | Comportamiento alineado para la prueba de caída y recuperación | 