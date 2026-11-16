# Estudio comparativo de rendimiento y gestión de carga bajo estrés en AWS y Azure

Repositorio del trabajo final de comparación e implementación de servicios distribuidos en la nube (Amazon Web Services vs. Microsoft Azure), centrado en balanceo de carga L7, escalado automático y recuperación ante fallos.

## Equipo y responsabilidades
- **Hugo Iglesias Pavón** *(Coordinador)*: Despliegue y pruebas en Azure, coordinación e informe de seguimiento.
- **Jose Carlos Leal Iglesias**: Despliegue, pruebas y automatización en AWS.
- **Raúl Silva Bienvenido**: Aplicación web de prueba, scripts de carga (`k6`), recogida de métricas y análisis comparativo.

## Arquitectura de referencia
- **SO base**: Ubuntu Server LTS (24.04 / 22.04)
- **Instancias**: `t3.medium` (AWS) / `Standard_B2s` (Azure) — Grupo autoescalado de 2 a 4 VMs en 2 zonas + 1 VM generadora de carga en la misma región.
- **Balanceadores L7**: Application Load Balancer (AWS) / Application Gateway (Azure).
- **Monitorización**: CloudWatch (AWS) / Azure Monitor (Azure).

## Estructura del repositorio
- `/app`: Aplicación web sin estado (Python + Nginx) con endpoints `/health` y carga de CPU.
- `/infra/aws` e `/infra/azure`: Scripts de creación y destrucción rápida de recursos.
- `/load-tests`: Escenarios reproducibles en `k6` (Línea base, Rampa, Pico, Fallo).
- `/results`: Datos en bruto (`raw/`) y scripts de análisis/gráficas (`analysis/`).
- `/docs`: Documentación, guía de replicación y entregas.

## Reglas de uso del repositorio
1. **Nunca subir** claves `.pem`, tokens, ficheros `.env` ni credenciales de cuenta.
2. Trabajar preferiblemente en ramas por funcionalidad (`feat/app-base`, `feat/infra-aws`, `feat/infra-azure`, `feat/k6-tests`) y hacer *Pull Request* a `main`.
3. Destruir siempre la infraestructura tras cada sesión de pruebas para conservar créditos educativos.
