# Estudio comparativo de rendimiento y gestión de carga bajo estrés en AWS y Azure

Repositorio del trabajo final de comparación e implementación de servicios distribuidos en la nube (Amazon Web Services vs. Microsoft Azure), centrado en balanceo de carga L7, escalado automático y recuperación ante fallos.

Montamos la misma arquitectura web balanceada y con escalado automático en AWS y en Azure, la sometemos a pruebas de carga y de fallo repetibles y comparamos cómo responde cada nube.

## Equipo y responsabilidades
| Integrante | Responsabilidad principal | Suplente de |
| --- | --- | --- |
| **Hugo Iglesias Pavón** *(Coordinador)* | Coordinación, calendario y portavoz con el profesor; informe de seguimiento del 14 de diciembre; despliegue, pruebas y guía de Azure | AWS |
| **Jose Carlos Leal Iglesias** | Despliegue, pruebas y guía de AWS; scripts de creación y destrucción de recursos en AWS | Aplicación de prueba y scripts de carga |
| **Raúl Silva Bienvenido** | Aplicación web de prueba, scripts de carga (`k6`), recogida de métricas, análisis y gráficas comparativas | Azure |

Cada guía paso a paso la prueba un integrante distinto del que la escribió, y cada parte de la documentación la revisa otro integrante.

## Arquitectura de referencia
| Elemento | AWS | Azure |
| --- | --- | --- |
| Región | `eu-north-1` (Estocolmo) | `belgiumcentral` (Bélgica Central) |
| SO | Ubuntu Server 24.04 LTS | Ubuntu Server 24.04 LTS |
| Servidores web | `t3.medium` (2 vCPU, 4 GiB) | `Standard_B2als_v2` (2 vCPU, 4 GiB) |
| Grupo autoescalado | EC2 Auto Scaling, de 2 a 3 VMs en 1 zona | Virtual Machine Scale Sets, de 2 a 3 VMs en 1 zona |
| Balanceador L7 | Application Load Balancer | Application Gateway |
| Generador de carga | 1 × `t3.medium` en la misma región | 1 × `Standard_B2als_v2` en la misma región (otra suscripción) |
| Red | VPC y Security Groups | Virtual Network y NSG |
| Monitorización | CloudWatch | Azure Monitor |
| Control de gasto | AWS Budgets | Azure Cost Management y Budgets |

Ambas familias de máquinas son *burstable* (CPU limitada), lo que se tratará como limitación del estudio.

### Cambios respecto a la planificación inicial
La planificación preveía grupos de 2 a 4 VMs repartidos en 2 zonas y regiones cercanas entre sí. Las cuentas educativas lo han impedido, y se ha ajustado manteniendo la paridad entre nubes:
- **AWS**: la política de la organización de la cuenta solo permite la región `eu-north-1`.
- **Azure for Students**: 6 vCPU por región y suscripción, sin posibilidad de aumento, despliegue limitado a cinco regiones y disponibilidad de tamaños distinta en cada suscripción. La única combinación viable ha sido `Standard_B2als_v2` en Bélgica Central, en una sola zona.
- Por ello el grupo escala **de 2 a 3 VMs en una sola zona** en las dos nubes, y el generador de carga de Azure se despliega en la suscripción de otro integrante para no consumir la cuota del grupo.

El detalle de las comprobaciones realizadas está en `docs/incidencias.md`.

## Escenarios de prueba
Cada escenario se ejecuta **tres veces por nube**. Línea base y fallo envían las mismas peticiones por segundo a las dos nubes; rampa y pico, el mismo porcentaje de la capacidad de cada una (INC-15 en `docs/incidencias.md`).

| Escenario | Qué hace | Qué permite medir |
| --- | --- | --- |
| Línea base | Carga baja y constante | Latencia y capacidad de una instancia sin escalar |
| Rampa | Aumento gradual hasta saturar | Punto de saturación y momento en que el autoescalado añade instancias |
| Pico | Subida brusca de usuarios | Tiempo de reacción del autoescalado y errores durante la subida |
| Fallo | Se detiene una instancia bajo carga | Detección por *health check* y tiempo de recuperación |

## Métricas de comparación
- Peticiones por segundo.
- Latencia: mediana, p95 y p99.
- Tasa de errores.
- Tiempo de reacción del autoescalado.
- Tiempo de recuperación ante un fallo.
- Coste de cada sesión de pruebas.

## Alcance
**Incluye**: AWS (`eu-north-1`) y Azure (`belgiumcentral`), una región cada una; máquinas virtuales, balanceador L7, autoescalado y monitorización nativa; aplicación sintética con endpoints de salud y de uso intensivo de CPU.

**No incluye** (queda como trabajo futuro): bases de datos gestionadas, CDN, contenedores, Kubernetes, servicios sin servidor, despliegues multirregión, seguridad avanzada y optimización de costes en profundidad. El balanceador L4 (Network Load Balancer / Azure Load Balancer) es una posible ampliación.

## Herramientas
| Herramienta | Uso |
| --- | --- |
| `k6` | Generar la carga y exportar resultados (JSON/CSV) |
| Nginx + Gunicorn + Flask | Aplicación de prueba sin estado |
| AWS CLI y Azure CLI (Terraform, si hay tiempo) | Crear y destruir los entornos con scripts |
| `stress-ng` y comandos de la CLI | Provocar carga de CPU y detener instancias en la prueba de fallo |
| Python (`pandas`, `matplotlib`) | Análisis de resultados y gráficas |

## Estructura del repositorio
- `/app`: Aplicación web sin estado (Flask + Gunicorn + Nginx) con endpoints `/health` y carga de CPU.
- `/infra/aws` e `/infra/azure`: Scripts de creación y destrucción rápida de recursos.
- `/load-tests`: Escenarios reproducibles en `k6` (Línea base, Rampa, Pico, Fallo).
- `/results`: Datos en bruto (`raw/`) y scripts de análisis/gráficas (`analysis/`).
- `/docs`: Documentación, guía de replicación y entregas.

## Calendario
| Fase | Fechas |
| --- | --- |
| Cuentas y repositorio | 9–15 nov |
| Investigación teórica | 9–22 nov |
| Diseño del experimento (validar alcance con el profesor) | 16–22 nov |
| Despliegue en AWS y Azure en paralelo | 23 nov–6 dic |
| Pruebas piloto e informe de seguimiento | 7–13 dic |
| Campaña de pruebas (3 repeticiones por nube) | 14–20 dic |
| Análisis y redacción | 21 dic–3 ene |
| Cierre, guía y PowerPoint | 4–8 ene |
| Ensayos de la exposición | 5–10 ene |
| Exposición y demostración | 11–12 ene |

**Fechas oficiales**: informe de evolución del coordinador desde el 14 de diciembre (13:00) · documentación completa y PowerPoint el 8 de enero (23:59) · exposición el 11 y 12 de enero. Cada día de retraso penaliza 0,25 puntos.

## Reglas de uso del repositorio
1. **Nunca subir** claves `.pem`, tokens, ficheros `.env` ni credenciales de cuenta.
2. Trabajar preferiblemente en ramas por funcionalidad (`feat/app-base`, `feat/infra-aws`, `feat/infra-azure`, `feat/k6-tests`) y hacer *Pull Request* a `main`.
3. Destruir siempre la infraestructura tras cada sesión de pruebas para conservar créditos educativos.
