# Registro de incidencias y decisiones técnicas

Registro de los problemas encontrados al preparar las cuentas y la infraestructura, de lo que se intentó (incluidos los caminos que no funcionaron) y de cómo se resolvió. Sirve de base para el informe de evolución del coordinador (desde el 14 de diciembre) y para el apartado de limitaciones de la documentación final.

> Por seguridad, este fichero **no contiene** IDs de suscripción ni de cuenta, correos ni credenciales. Cada entrada nueva sigue la plantilla del final.

## Resumen

| Plan inicial | Resultado final | Causa |
| --- | --- | --- |
| Grupo autoescalado de 2 a 4 VMs | **De 2 a 3 VMs** en las dos nubes | Cuota de 6 vCPU por región y suscripción en Azure for Students |
| VMs repartidas en 2 zonas | **1 zona** en las dos nubes | En Azure, el tamaño elegido solo está disponible en una zona de la suscripción |
| `Standard_B2s` (Azure) | **`Standard_B2als_v2`** (2 vCPU, 4 GiB, *burstable*) | `B2s` no está disponible para estas suscripciones |
| Regiones cercanas entre sí | **Bélgica Central** (Azure) y **Estocolmo** (AWS) | Azure solo permite 5 regiones y AWS solo permite `eu-north-1` |
| Generador de carga en la misma suscripción | **Generador de Azure en la suscripción de Jose Carlos** | El grupo agota toda la cuota de la suscripción de Hugo |

La comparación sigue siendo justa porque se mantiene la **paridad** entre nubes: mismo SO, mismos vCPU y memoria (2 vCPU, 4 GiB), mismo rango de escalado, misma disposición en una zona. Las regiones no son cercanas, pero cada generador de carga está en la región de su entorno, así que la conexión doméstica no entra en las medidas.

---

## INC-01 · Cuota de vCPU en Azure insuficiente para la arquitectura planificada

- **Fecha:** 26 nov 2026 · **Responsable:** Hugo
- **Síntoma:** al consultar `az vm list-usage`, la suscripción de Azure for Students tiene un límite de **6 vCPU en total por región**, y la familia BS de solo 4. La planificación necesitaba 10 (4 servidores de 2 vCPU y 1 generador de 2 vCPU).
- **Comprobado:** `germanywestcentral` (total 6, familia BS 4) y `norwayeast` (total 6, BS 4, Basv2 10, Bpsv2 10, PBS 6). El total regional manda: aunque una familia permita 10, no se pasa de 6 entre todas.
- **Causa:** límites por defecto de Azure for Students, que además no admite solicitar aumentos de cuota. Fuentes: [hilo de Microsoft Tech Community sobre cuotas y regiones en Azure for Students](https://techcommunity.microsoft.com/discussions/microsoft-learn-for-educators/sku-quota-and-policy-restrictions-on-azure-for-students-and-free-subscriptions/4525160) y [documentación de límites de Azure](https://learn.microsoft.com/en-us/azure/azure-subscription-service-limits).
- **Solución:** reducir el máximo del grupo a 3 VMs de 2 vCPU (6 vCPU) y colocar el generador de carga en otra suscripción (ver INC-05).

## INC-02 · Tamaños de VM no disponibles o sin cuota en las regiones permitidas

- **Fechas:** 26 nov y 3 dic 2026 · **Responsable:** Hugo
- **Síntoma:** `Standard_B2s` y `Standard_B2ats_v2` en `norwayeast` aparecen en el catálogo, pero con la restricción `NotAvailableForSubscription` de tipo `Location`, es decir, no se pueden crear en ninguna zona.
- **Intentos:**
  1. Revisar `az vm list-skus --all` de las 5 regiones permitidas, con un script propio que cruza el catálogo con las cuotas por familia. Primera versión con un error de tipos (los límites vienen como texto), corregida.
  2. `italynorth` parecía la mejor opción: tamaños de 2 vCPU como `F2als_v7` en las 3 zonas. Pero la cuota de esas familias (`Falsv7`, `Fasv7`, `Dalsv7`) es **0**, así que no se pueden crear.
  3. `germanywestcentral` y `polandcentral`: solo quedan tamaños confidenciales, sin zonas o de GPU.
  4. `belgiumcentral`: los tamaños con 3 zonas son de la serie D v4, con cuota 4 en su familia (solo 2 VMs). Los tamaños *burstable* de la serie B v2 sí tienen cuota (familia Basv2: 10), pero en la suscripción de Hugo solo están en la zona 1.
- **Solución:** `Standard_B2als_v2` (2 vCPU, 4 GiB, *burstable*) en `belgiumcentral`, zona 1. Equivale a `t3.medium` de AWS en vCPU, memoria y tipo de CPU.
- **Observación:** la disponibilidad de tamaños y zonas **cambia de una suscripción a otra** aunque sean del mismo tipo. Esto es coherente con lo que se describe en el hilo de Microsoft Tech Community citado en INC-01.

## INC-03 · Política de regiones de Azure for Students

- **Fecha:** 26 nov y 3 dic 2026 · **Responsable:** Hugo
- **Síntoma:** la política de la suscripción solo permite cinco regiones: `belgiumcentral`, `germanywestcentral`, `polandcentral`, `norwayeast` e `italynorth`.
- **Intento:** `swedencentral` y `spaincentral` mostraban tamaños `B2als_v2` con cuota para 3 VMs en el catálogo. Se probó a crear un recurso gratuito (un NSG vacío en un grupo de recursos temporal) y se rechazó con `RequestDisallowedByAzure`. El catálogo y las cuotas no reflejan la política de regiones.
- **Solución:** descartar esas regiones. El grupo de prueba se borró al terminar y no quedó nada creado.
- **Nota:** el propio mensaje sugería contactar con soporte, pero Azure for Students no permite solicitar cambios de región ni de cuota.

## INC-04 · Política de la organización en AWS que bloquea casi todas las regiones

- **Fecha:** 26 nov 2026 · **Responsable:** Hugo (comprobado en su cuenta de AWS)
- **Síntoma:** consultas básicas de EC2 en `eu-central-1` fallaban con `UnauthorizedOperation` y `explicit deny in a service control policy`. También se denegaban `servicequotas:GetServiceQuota` y `ec2:DescribeAccountAttributes`, por lo que no se pudo consultar la cuota de vCPU directamente.
- **Intentos:**
  1. Probar `describe-availability-zones` en todas las regiones activadas (`aws account list-regions` y un bucle). Resultado: **solo `eu-north-1` (Estocolmo) está permitida**. Las demás regiones estándar están bloqueadas por la política y las regiones *opt-in* no están activadas.
  2. Abrir el enlace de *authorization-details* que ofrece el error: lleva a una función avanzada de AWS Organizations que no está activada en la cuenta y que pide actualizar a una cuenta de pago. No se actualizó.
  3. `run-instances --dry-run` en `eu-north-1`: permitido para `t3.medium`, `c7a.large`, `c6a.large`, `c7i.large` y `c6i.large`.
- **Comprobado en `eu-north-1`:** no existe `t2.micro`; sí `t3.micro`, `t3.small`, `t3.medium` y `t4g.micro`. Disponible un total de 16 vCPU, suficiente para la arquitectura (10 en el caso más alto).
- **Solución:** AWS en `eu-north-1`. Por paridad con Azure se usa `t3.medium`, también *burstable*, con 2 vCPU y 4 GiB.

## INC-05 · Generador de carga de Azure en otra suscripción

- **Fecha:** 3 dic 2026 · **Responsables:** Hugo y Jose Carlos
- **Problema:** 3 VMs de 2 vCPU agotan los 6 vCPU de la suscripción de Hugo, así que no cabe el generador de carga.
- **Comprobado en la suscripción de Jose Carlos:** `belgiumcentral` está permitida (se creó y borró un NSG de prueba), tiene las mismas cuotas (total 6, Basv2 10) y `B2als_v2` disponible en la zona 2 (zonas 1 y 3 restringidas). `B2s` no está disponible para él.
- **Solución:** el generador de carga es una `B2als_v2` en la suscripción de Jose Carlos, en la misma región que el grupo.
- **Detalle a documentar:** los números de zona de Azure son propios de cada suscripción, así que no se puede asegurar si el generador y el grupo están en el mismo centro de datos. La latencia entre zonas de una misma región es de pocos milisegundos y no afecta a las medidas. En AWS el generador va en una zona distinta a la del grupo, para igualarlo.

## INC-06 · Acceso cruzado entre las suscripciones de Azure

- **Fecha:** 8 dic 2026 · **Responsables:** Hugo y Jose Carlos
- **Decisión:** no compartir credenciales. Cada propietario da acceso a los demás con roles de Azure (RBAC): `Reader` en la suscripción y `Contributor` solo en el grupo de recursos del proyecto. Todas las cuentas están en el mismo directorio de la UCA, por lo que no hace falta invitar a nadie como externo.
- **Reparto:** el entorno (balanceador y grupo autoescalado) va en el grupo `acpd-bench-azure`, en la suscripción de Hugo. El generador va en `acpd-bench-loadgen`, en la de Jose Carlos.
- **Incidencia:** las dos suscripciones se llamaban igual (*Azure for Students*) y se confundió cuál era cuál. Se renombraron a nombres distintos (`AfS Hugo` y `Azure-Jose-Carlos`) y se comprobó con `az group list` que cada grupo estaba en su suscripción. Antes de ejecutar cualquier script, comprobar con `az account show -o table` en cuál se está.
- **Nota:** un grupo de recursos vacío no genera coste, por lo que puede conservarse entre sesiones.

## INC-07 · Acceso a la cuenta de AWS compartida

- **Fecha:** 8 dic 2026 · **Responsables:** Hugo, Jose Carlos y Raúl
- **Síntoma 1:** el usuario IAM de Hugo podía leer EC2 pero se denegaban SSM, balanceadores, Auto Scaling y CloudWatch (*no identity-based policy allows*), es decir, faltaban permisos.
- **Síntoma 2:** al intentar crear un grupo IAM para asignar permisos a todos, la política de la organización lo bloqueó (`iam:CreateGroup`, `explicit deny in a service control policy`).
- **Solución:** asignar las políticas directamente a cada usuario, lo que sí está permitido: `PowerUserAccess`, `AmazonEC2FullAccess`, `CloudWatchFullAccess`, `IAMReadOnlyAccess` y `AWSBudgetsReadOnlyAccess`, iguales para Hugo y Raúl. Raúl accede desde la consola y CloudShell, sin claves de acceso.
- **Falsos negativos al comprobar:**
  - Los permisos nuevos tardaron unos minutos en aplicarse: la primera comprobación salió `DENEGADO` y luego pasó.
  - Un bucle de comprobación daba `DENEGADO` en zsh (macOS) aunque el acceso estaba bien. zsh no separa en palabras una variable sin comillas, así que `aws $c` recibía un único argumento inválido. Se corrige con `aws ${=c}`. En Bash no ocurre, y por eso los scripts del repo usan Bash.
- **Pendiente:** roles de servicio de Elastic Load Balancing y de Auto Scaling, que `PowerUserAccess` no puede crear. Los crea Jose Carlos una sola vez.

## INC-08 · Primer despliegue del entorno de Azure

- **Fecha:** 8 dic 2026 · **Responsable:** Hugo
- **Síntoma 1:** la comprobación de presupuesto de los scripts no encontraba ninguno (`az consumption budget list` devolvía una lista vacía) aunque existía el presupuesto «ACPD».
  - **Causa:** en Azure for Students el presupuesto está creado en la **cuenta de facturación**, no en la suscripción, y ese comando solo mira la suscripción.
  - **Solución:** la función `hay_presupuesto` de `infra/azure/config.sh` busca también en las cuentas de facturación (`Microsoft.Billing/billingAccounts/.../budgets`).
- **Síntoma 2:** el primer lanzamiento de `crear-entorno.sh` terminó con código 0 tras las comprobaciones, sin crear nada.
  - **Causa:** se editó el script mientras se ejecutaba. Bash lee los scripts por partes mientras los ejecuta, así que al cambiar el fichero perdió el hilo y terminó.
  - **Solución:** volver a lanzarlo. No editar un script mientras se ejecuta.
- **Síntoma 3:** las 2 VMs aparecían como `Unhealthy` en el Application Gateway (*Cannot connect to backend server*) y la IP pública devolvía 502.
  - **Diagnóstico:** `az vmss run-command invoke ... --scripts "cloud-init status --long; systemctl is-active nginx"` mostró `Failed loading yaml blob. unacceptable character #xdcab` y Nginx sin instalar.
  - **Causa:** el cloud-init tenía tildes y comillas angulares en los comentarios, y la terminal no tenía configurada la codificación (`LANG` vacío), así que Azure CLI envió esos caracteres mal codificados y cloud-init descartó el fichero entero.
  - **Solución:** dejar los ficheros cloud-init solo con caracteres ASCII, borrar el VMSS y volver a crearlo con `./crear-entorno.sh vmss`. Las 2 VMs pasaron a `Healthy` y el reparto de 40 peticiones fue 21/19.
  - **Lección:** el cloud-init común de `app/` también debe ser ASCII (o hay que exportar `LANG=es_ES.UTF-8` antes de lanzar los scripts).
- **Decisión:** las VNets nuevas ya no tienen salida a Internet por defecto ([Default outbound access in Azure](https://learn.microsoft.com/azure/virtual-network/ip-services/default-outbound-access)), así que la subred de las VMs sale a Internet por un NAT Gateway.

---

## INC-09 · El plan gratuito de AWS no permite `t3.medium`

- **Fecha:** 10 dic 2026 · **Responsables:** Jose Carlos y Hugo
- **Síntoma:** el script de AWS crea la red y el balanceador, pero ninguna VM: `The specified instance type is not eligible for Free Tier`.
- **Comprobado:** no es cuota (16 vCPU) ni permisos. La cuenta está en el plan gratuito (`aws freetier get-account-plan-state`), que en `eu-north-1` solo admite `t3.micro`, `t3.small`, `t4g.micro`, `t4g.small`, `c7i-flex.large` y `m7i-flex.large`.
- **Falso positivo:** `run-instances --dry-run` responde que sí se podría crear, porque no comprueba el plan. Por eso en INC-04 se dio `t3.medium` por válido.
- **Solución:** Jose Carlos pasó la cuenta al plan estándar y el 12 dic se desplegó el entorno completo con `t3.medium` (ver `guia-aws.md`). `crear_entorno.sh` sigue comprobando el plan antes de crear nada.
- **Otros fallos corregidos en los scripts de AWS:** `base64 -w 0 fichero` no funciona en macOS y cortaba el despliegue a medias; el script de destrucción ocultaba los errores al borrar grupos de seguridad y solo borraba una VPC.

---

## INC-10 · Diferencias entre AWS y Azure en fallo, créditos de CPU y salida a Internet

- **Fecha:** 10 dic 2026 · **Responsable:** Hugo
- **Prueba de fallo:** el grupo de AWS sustituye las VMs caídas y el de Azure no. Activarlo en Azure exige la extensión Application Health y un [margen mínimo de 10 minutos](https://learn.microsoft.com/azure/virtual-machine-scale-sets/virtual-machine-scale-sets-automatic-instance-repairs) tras cada cambio de estado, y la documentación no dice qué ocurre con una VM parada. **Decisión:** la misma prueba en las dos nubes, sin sustitución: apagar la VM de golpe y volver a encenderla con `prueba-fallo.sh`. En AWS el script suspende la sustitución mientras dura la prueba. Que AWS la sustituye sola se documenta como diferencia de plataforma.
- **Créditos de CPU:** [`t3` en modo *unlimited*](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/burstable-performance-instances-unlimited-mode-concepts.html) no se frena al agotarlos, pero `B2als_v2` baja [al 30 %](https://learn.microsoft.com/azure/virtual-machines/b-series-cpu-credit-model/b-series-cpu-credit-model). El modo *standard* de `t3` no lo iguala: una VM nueva empezaría sin créditos y frenada al 20 %, mientras que la de Azure empieza con 60. **Decisión:** *unlimited* en AWS y pruebas que no agoten los créditos de Azure. Con 60 créditos y 36 por hora, una VM nueva aguanta unos 40 min al 100 % (estimado): como máximo 30 min seguidos de carga alta, mirar la métrica *CPU Credits Remaining* antes y después, y repetir la prueba si llega a 0.
- **Salida a Internet:** las VMs de AWS tenían IP pública y las de Azure usan NAT Gateway. En Azure no se puede hacer al revés: la cuota es de 3 IP públicas y harían falta 4. **Decisión:** NAT Gateway en las dos nubes, con las VMs web sin IP pública.

---

## INC-11 · El cloud-init del generador no instalaba k6

- **Fecha:** 10 dic 2026 · **Responsable:** Hugo
- **Síntoma:** al reproducir la instalación en un contenedor de Ubuntu 24.04, `gpg --recv-keys` falla (`failed to create temporary file '/root/.gnupg/...'`, `No dirmngr`) y k6 no se puede instalar. Afectaba a las dos nubes (mismo fichero) y los scripts no lo detectaban.
- **Solución:** descargar la clave con `curl`, como indica ahora la [guía oficial de k6](https://grafana.com/docs/k6/latest/set-up/install-k6/). Además se fija la versión (k6 2.4.0, igual en las dos nubes), se sube el [límite de ficheros abiertos](https://grafana.com/docs/k6/latest/set-up/fine-tune-os/) y `crear-generador.sh` espera a que k6 responda. Probado el 10 dic 2026 en una VM real de Azure: creación con k6 funcionando en 2 min 23 s, y borrado en 2 min 41 s. En AWS falta probarlo.

---

## INC-12 · Jose Carlos sin acceso a la terminal de AWS

- **Responsable:** Jose Carlos · **Fecha:** por completar
- **Síntoma:** su cuenta no le dejaba acceder a la terminal de AWS. Tuvo que contactar con el soporte y estuvo varios días sin poder trabajar en AWS, lo que retrasó el despliegue.
- **Solución:** por completar (fechas, mensaje de error y respuesta del soporte).

---

## INC-13 · El cloud-init de la app no instalaba la aplicación

- **Fecha:** 10 dic 2026 (detectado), 30 dic 2026 (corregido) · **Responsables:** Raúl y Hugo
- **Síntoma:** la VM arranca, pero la app no se instala. En `/var/log/cloud-init-output.log`: `/var/lib/cloud/instance/scripts/runcmd: 3: set: Illegal option -o pipefail`.
- **Causa:** cloud-init junta los textos de `runcmd` en un script que ejecuta con `sh`. El `#!/bin/bash` del texto queda como un comentario. En Ubuntu 24.04 `sh` es `dash`, que no admite `pipefail` y termina en esa línea. Las pruebas del 10 dic usaron `bash -n`, que no lo detecta. Además, el fichero tenía tildes y flechas (mismo problema que INC-08).
- **Solución:** guardar el script con `write_files` en `/usr/local/sbin/instalar-app.sh` y llamarlo desde `runcmd`, igual que en el generador. Fichero solo con ASCII. No hace falta mover `app-v1`: el cloud-init que se usa es el de la copia local de quien despliega.
- **Añadido:** Nginx arranca después de Gunicorn. Al reencender una VM en la prueba de fallo, `/health` podía dar 200 antes de que la app estuviera lista.
- **Probado:** en un contenedor de Ubuntu 24.04 con systemd. El fichero anterior falla con el mensaje de arriba y el nuevo deja `/health` y `/work` respondiendo. En las dos nubes funcionó el 30 dic 2026: las VMs instalaron la app solas. En Azure se comprobó también con las que añade el autoescalado.

---

## INC-14 · El Auto Scaling group tarda en borrarse

- **Fecha:** 30 dic 2026 · **Responsables:** Jose Carlos y Hugo
- **Síntoma:** `destruir_entorno.sh` termina con el aviso de que queda el grupo autoescalado y pide repetirlo al cabo de un minuto.
- **Causa:** no es un fallo del borrado. [`--force-delete`](https://docs.aws.amazon.com/autoscaling/ec2/APIReference/API_DeleteAutoScalingGroup.html) devuelve el control sin esperar a que terminen las instancias. El script esperaba a las instancias, al ALB y al NAT Gateway, pero no al grupo, y la verificación final lo miraba una sola vez.
- **Solución:** antes de la verificación, consultar cada 15 s hasta que el grupo desaparezca, con un máximo de 10 min. Probado con la CLI de AWS simulada; falta un borrado real.

---

## INC-15 · Azure aguanta casi el doble de carga que AWS

- **Fecha:** 30 dic 2026 · **Responsables:** Hugo, Jose Carlos y Raúl
- **Síntoma:** con `N=200000` y 2 VMs, la calibración da 26,1 peticiones/s en Azure y 13,4 en AWS. Sin carga, cada petición tarda unos 83 ms en Azure y unos 140 ms en AWS. En AWS se comprobó que las dos VMs se repartieron el trabajo (1609 y 1606 peticiones).
- **Causa:** sin confirmar. Lo más probable es el procesador: [Intel Xeon de 1.ª o 2.ª generación](https://aws.amazon.com/ec2/instance-types/t3/) en `t3` y [AMD EPYC 7763v](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/general-purpose/basv2-series) en `B2als_v2`.
- **Problema:** el diseño inicial usaba la capacidad menor (13,4) en las dos nubes. Con esa carga, Azure no llegaría al 70 % de CPU que activa la tercera VM.
- **Alternativas descartadas:** la misma carga en todo, calculada con Azure (AWS seguiría saturado con 3 VMs), y todo relativo a cada nube (ninguna prueba tendría la misma carga en las dos).
- **Decisión:** línea base y fallo con la misma carga en las dos nubes; rampa y pico al mismo porcentaje de la capacidad de cada una. En rampa y pico se comparan los tiempos de reacción y recuperación, no las peticiones/s.
- **Limitación:** hay una sola calibración por nube y se supone que 3 VMs rinden 1,5 veces lo que 2.

---

## INC-16 · Azure devuelve un error al crear el VMSS, pero lo crea

- **Fecha:** 30 dic 2026 · **Responsable:** Hugo
- **Síntoma:** `crear-entorno.sh vmss` termina con `NoRegisteredProviderFound`: `belgiumcentral` no admite la versión de API `2026-09-01` para `virtualMachineScaleSets`. Pasó en los dos despliegues del día. El 8 dic, con la misma Azure CLI (2.94.0), no pasaba.
- **Diagnóstico:** `az deployment operation group list` muestra la operación `Create` como `Succeeded` y solo falla la lectura posterior (`Read`). El grupo queda bien: 2 VMs sanas y reparto 20/20.
- **Causa:** sin confirmar. Parece que Azure lee el recurso con una versión de API que aún no está disponible en la región.
- **Qué hacer:** comprobar que el grupo tiene 2 VMs (`./crear-entorno.sh resumen`) y seguir con `./crear-entorno.sh autoescalado`. No hay que borrar nada.

---

## INC-17 · Primera repetición de fallo en Azure descartada

- **Fecha:** 30 dic 2026 · **Responsable:** Hugo
- **Síntoma:** la VM se apagó en el minuto 3, pero no se encendió en el 6, sino en el 10.
- **Causa:** `prueba-fallo.sh` se lanzó desde otro script, que buscaba el id de la VM en la pregunta de confirmación. Bash solo muestra esa pregunta en una terminal interactiva.
- **Solución:** leer el id de la línea «Para recuperarla: ./prueba-fallo.sh arrancar <id>», que sale siempre. La repetición `20261230-1336_rep1` se conserva marcada como descartada en su `.notas.txt`; la válida es `20261230-1349_rep1`.

---

## Pendiente

- [x] Decidir el tamaño de VM o el plan de la cuenta de AWS (INC-09).
- [ ] Presupuesto y alertas de gasto en las dos suscripciones de Azure y en la cuenta de AWS. (Suscripción de Hugo: hecho, presupuesto «ACPD» en la cuenta de facturación.)
- [ ] Proveedores de Azure registrados (`Microsoft.Compute`, `Microsoft.Network`, `Microsoft.Insights`) en las dos suscripciones.
- [ ] Roles de servicio de AWS creados (`elasticloadbalancing` y `autoscaling`).
- [ ] Acceso de Raúl en las dos suscripciones de Azure y contraseña de consola en AWS.
- [ ] Validar el cambio de arquitectura con el profesor.

## Plantilla para nuevas entradas

```
## INC-NN · Título breve
- **Fecha:** · **Responsable:**
- **Síntoma:** qué pasó y el mensaje de error literal (sin IDs ni credenciales).
- **Intentos:** lo que se probó, incluso lo que no funcionó.
- **Causa:** si se conoce, con la fuente.
- **Solución:** qué se hizo, o por qué se descartó.
```
