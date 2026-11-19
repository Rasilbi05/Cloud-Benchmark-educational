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
- **SO base**: Ubuntu Server LTS (24.04 / 22.04) en todas las máquinas de ambas nubes.
- **Instancias**: `t3.medium` (AWS) / `Standard_B2s` (Azure), 2 vCPU y 4 GiB — Grupo autoescalado de 2 a 4 VMs en 2 zonas de disponibilidad + 1 VM generadora de carga en la misma región.
- **Balanceadores L7**: Application Load Balancer (AWS) / Application Gateway (Azure).
- **Escalado automático**: EC2 Auto Scaling (AWS) / Virtual Machine Scale Sets (Azure).
- **Red**: VPC y Security Groups (AWS) / Virtual Network y NSG (Azure).
- **Monitorización**: CloudWatch (AWS) / Azure Monitor (Azure).
- **Control de gasto**: AWS Budgets / Azure Cost Management y Budgets.

Una región por nube, preferiblemente cercanas entre sí. Los tamaños son orientativos y se ajustarán a las cuotas y créditos disponibles. Ambas familias son *burstable* (CPU limitada), lo que se tratará como limitación del estudio.

## Escenarios de prueba
Cada escenario se ejecuta **tres veces por nube**, en las mismas condiciones.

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
**Incluye**: AWS y Azure con una región cada una; máquinas virtuales, balanceador L7, autoescalado y monitorización nativa; aplicación sintética con endpoints de salud y de uso intensivo de CPU.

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
