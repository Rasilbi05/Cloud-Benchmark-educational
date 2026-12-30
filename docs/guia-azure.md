# Guía de despliegue en Azure (borrador)

Pasos para montar el entorno de Azure desde cero con los scripts de `infra/azure/`. Se irá completando con los comandos y resultados reales de cada despliegue.

> Estado (8 dic 2026): primer despliegue completo probado (red, Application Gateway, VMSS, reparto 21/19, autoescalado 2→3 en unos 6 min con reparto 20/20/20) y destruido; el borrado tardó unos 15 min. Ver INC-08 en `incidencias.md`.
>
> Estado (30 dic 2026): desplegado con la app real (reparto 20/20), calibrado y hecho el primer ensayo de los cuatro escenarios. Todo destruido al terminar. Resultados en `results/raw/azure/`.

## Punto de partida

- macOS o Linux con Bash, `curl` y [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) (probado con 2.94.0).
- Sesión iniciada con `az login` en una cuenta con acceso a las dos suscripciones (ver INC-06 en `incidencias.md`).
- Grupos de recursos ya creados: `acpd-bench-azure` (suscripción del entorno) y `acpd-bench-loadgen` (suscripción del generador). Los scripts no los crean ni los borran, para no perder los permisos RBAC dados sobre ellos.
- Un presupuesto con alerta en Cost Management en cada suscripción. Los scripts se niegan a desplegar si no lo detectan.

## Configuración

```bash
cd infra/azure
cp .env.example .env      # .env está ignorado por git
# Edita .env: AZ_SUB_ENTORNO y AZ_SUB_GENERADOR (nombre o ID de cada suscripción)
```

Todos los parámetros (región, zona, tamaño, mín./máx., health check, umbrales de escalado) están en `config.sh`.

Las VMs web instalan la app real con `app/cloud-init.yaml`, el mismo fichero que en AWS. Para probar solo la infraestructura con la app de prueba: `CLOUD_INIT=cloud-init-stub.yaml ./crear-entorno.sh vmss`.

## Ficheros

| Fichero | Qué hace |
| --- | --- |
| `config.sh` | Parámetros y funciones comunes |
| `crear-entorno.sh` | Red, Application Gateway, VMSS y autoescalado. Se puede lanzar por pasos |
| `destruir-entorno.sh` | Borra todos los recursos del grupo del entorno y deja el grupo vacío |
| `comprobar-reparto.sh` | Solo lectura: salud de los backends y peticiones por host |
| `prueba-fallo.sh` | Apaga y vuelve a encender una VM en el escenario `fallo` |
| `exportar-metricas.sh` | Solo lectura: guarda la CPU, los créditos, el número de VMs y las acciones de escalado de Azure Monitor |
| `crear-generador.sh` / `destruir-generador.sh` | VM con k6 en la suscripción del generador |
| `cloud-init-stub.yaml` | Nginx con `/health` y `/work` de prueba (opcional, para probar solo la infraestructura) |
| `cloud-init-generador.yaml` | Instala k6 (versión fija) y stress-ng en el generador. Idéntico al de `infra/aws/` |
| `plantilla-vacia.json` | Plantilla ARM vacía que usan los scripts de destrucción |

## Pasos

Cada paso pide confirmación (escribe `crear`) y puede repetirse: si el recurso ya existe, lo salta.

1. **Red:** `./crear-entorno.sh red`
   VNet `10.20.0.0/16` con dos subredes: `snet-appgw` (dedicada al Application Gateway) y `snet-web` (VMs). El NSG de `snet-web` solo permite el puerto 80 desde la subred del Application Gateway. Un NAT Gateway da salida a Internet a las VMs.
2. **Application Gateway:** `./crear-entorno.sh appgw` (5-10 min)
   `Standard_v2`, escucha en el 80, sonda `GET /health` al puerto 80 que espera `200` y cuerpo `ok`.
3. **Grupo de VMs:** `./crear-entorno.sh vmss`
   VMSS de 2 `Standard_B2als_v2` con Ubuntu 24.04 en la zona 1, registradas en el pool del Application Gateway, con la app real (`app/cloud-init.yaml`).
   Si termina con `NoRegisteredProviderFound`, lo normal es que el grupo se haya creado bien: ver INC-16.
4. **Comprobar reparto:** `./comprobar-reparto.sh` → las peticiones a `/work` deben repartirse entre `acpdweb000000` y `acpdweb000001`.
5. **Autoescalado:** `./crear-entorno.sh autoescalado` → regla de 2 a 3 VMs por CPU media.
6. **Generador:** `./crear-generador.sh` (en la otra suscripción). Al terminar comprueba que k6 está instalado y muestra su versión y la orden SSH para entrar.
7. **Pruebas:** seguir `load-tests/README.md`. Las VMs nuevas tardan unos minutos en publicar los créditos de CPU.
8. **Guardar las métricas, antes de destruir:** esperar unos 3 min al final de la última prueba, porque Azure Monitor publica con retraso, y ejecutar `./exportar-metricas.sh <inicio> <fin> ../../results/raw/azure/metricas/<AAAAMMDD>_rep<N>` (horas UTC, como `2026-12-30T13:28:00Z`).
9. **Al terminar la sesión:** `./destruir-entorno.sh` y `./destruir-generador.sh`, y comprobar que los grupos quedan vacíos.

## Decisiones de diseño

- **NAT Gateway para la salida a Internet.** Microsoft ha retirado el acceso de salida por defecto en las VNets nuevas ([Default outbound access in Azure](https://learn.microsoft.com/azure/virtual-network/ip-services/default-outbound-access)). Sin una salida explícita, el cloud-init no podría hacer `apt install nginx`. Usa 1 de las 3 IPs públicas de la cuota; el Application Gateway usa otra.
- **Destruir sin borrar el grupo.** Se hace un despliegue en modo *Complete* con una plantilla vacía, que borra todos los recursos y deja el grupo con sus permisos ([modos de despliegue de ARM](https://learn.microsoft.com/azure/azure-resource-manager/templates/deployment-modes)). CLAUDE.md decía «destruir es borrar los dos grupos»: el resultado en coste es el mismo, pero así no hay que volver a dar permisos a los compañeros.
- **Sin sobreaprovisionamiento en el VMSS** (`--disable-overprovision`): por defecto Azure crea VMs de más y luego las borra, lo que superaría la cuota de 6 vCPU.
- **Application Gateway `Standard_v2` y no `Basic`.** El SKU Basic seguía en *preview* según la documentación consultada ([Deploy Application Gateway Basic](https://learn.microsoft.com/azure/application-gateway/deploy-basic-portal)).

## Paridad con AWS (a revisar con Jose Carlos)

| Parámetro | Azure (`config.sh`) | AWS equivalente | Nota |
| --- | --- | --- | --- |
| Health check | `/health`, puerto 80, cada 10 s, timeout 5 s, 2 fallos | Target group del ALB: mismos valores | En el ALB también existe el umbral de «sano» (por defecto 5); en Azure basta 1 sonda correcta |
| Escalado | CPU > 70 % (5 min) sube 1; < 30 % (10 min) baja 1; cooldown 5 min | Política de EC2 Auto Scaling | Provisional, se fija en las pruebas piloto |
| Zonas del balanceador | Application Gateway regional (sin zona fijada) | El ALB exige al menos 2 subredes en zonas distintas | Diferencia a documentar; las VMs sí van en 1 zona en ambas |
| Escalado del balanceador | Autoescalado del gateway de 1 a 3 instancias | El ALB escala solo | Sin equivalente exacto |
| Timeout de petición al backend | 60 s (`APPGW_TIMEOUT`) | Idle timeout del ALB: 60 s (`ALB_TIMEOUT`) | Nginx 60 s y Gunicorn 30 s; la petición más cara (`N_MAX`) queda por debajo |
| Sustitución de VMs caídas | Pendiente (reparaciones automáticas del VMSS) | El ASG con health check del ELB las sustituye | Necesario para la prueba de fallo |
