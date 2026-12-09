# Hoja de ruta, dependencias y riesgos

## Hoja de ruta propuesta
| Etapa | Contenido | Resultado | Depende de |
|---|---|---|---|
| 0. Acuerdos | Responsables por tabla, severidades, decisión sobre YAML en Git y sobre el LLM | Catálogo inicial de las 58 tablas | Equipo y dueños |
| 1. Inventario | Particionamiento, campo de fecha y SLA de cada tabla (ya hecho el particionamiento) | Insumo para reglas de volumen | Etapa 0 |
| 2. Datos de control | Snapshots diarios de metadatos y métricas diarias | Historia para las bandas dinámicas | Etapa 1 |
| 3. Reglas base | Frescura de carga, frescura de dato y volumen con banda para las 58; YAML y carga | Cobertura de 58 de 58 tablas del MVP | Etapa 2 |
| 4. Operación en paralelo | Dos semanas en modo `SIMULAR` frente al motor v2; medir falsos positivos | Umbrales ajustados | Etapa 3 |
| 5. Alertas y tablero | Despachador a Chat, deduplicación, alerta de "control no ejecutó", tablero de semáforo | Alertas activas por grupos de tablas | Etapa 4 |
| 6. Reglas de negocio | Nulidad, unicidad y reglas personalizadas en las 10 a 15 tablas más críticas | Cobertura profunda en las críticas | Dueños de tablas |
| 7. Agente en sombra | Diagnóstico sin acción durante 4 semanas | Precisión del diagnóstico medida | Etapa 5 |
| 8. Remediación | Reintentos controlados (N1) en un piloto y aprobación humana (N2) | Autonomía gradual | Etapa 7 y marcado de tablas reintentables |
| 9. Particionamiento (opcional) | Análisis de filtros y simulación con `--dry_run` en las tablas candidatas | Estimación de ahorro de cuota por tabla | Autorización explícita |

Los plazos dependen sobre todo de la disponibilidad de los dueños de las tablas. La estimación inicial es de 2 a 3 semanas para las etapas 1 a 3 con una persona; las demás no se estimaron.

## Dependencias
- **Servicios de GCP:** BigQuery, Cloud Scheduler, Workflows, Pub/Sub, Cloud Run, Vertex AI, BigQuery Data Transfer API, Secret Manager, Cloud Logging y Looker Studio. Falta confirmar cuáles están habilitados.
- **Objetos existentes:** `proc_dq_motor_v2`, `dq_parametria_reglas`, `dq_plantillas_reglas`, `dq_resultados_sp` y la función `notificar_chat` (hoy sin uso; no se verificó que siga operativa).
- **Permisos:** lectura de `INFORMATION_SCHEMA` de los datasets `_full`; escritura solo en `oficina_de_datos`; ejecución manual de consultas programadas permitidas; uso de Vertex AI. Los roles exactos los define el equipo de seguridad.
- **Normas internas:** retención máxima de 90 días, entornos separados Dev/Stage/Prod, librerías solo desde JFrog con versiones fijas, backend en FastAPI con Python 3.12 o superior.
- **Personas:** un responsable por tabla y una lista de aprobadores.

## Riesgos y mitigación
| Riesgo | Mitigación |
|---|---|
| Poca historia para las bandas dinámicas | Sembrar con `PARTITIONS` y con `dq_resultados_sp`; usar el umbral por ratio actual mientras tanto |
| Falsos positivos al activar alertas | Dos semanas en `SIMULAR`, piso relativo, calendario de excepciones y activación por grupos |
| Ruido de alertas | Deduplicación, agrupación, resumen diario para severidad media |
| El propio control falla sin que nadie lo note | Alerta "control no ejecutó" |
| Acción incorrecta del agente | Modo sombra, solo acciones de una lista permitida, aprobación humana, interruptor global, bitácora completa |
| Datos de negocio enviados a un modelo | Solo metadatos y mensajes de error redactados |
| Cambiar particionamiento rompe cargas | Fuera del alcance actual; requiere copia previa, validación con dueños y ajuste de SPs |

## Limitaciones de la medición
- Las cifras de uso excluyen cuentas de servicio en la vista de usuarios; una herramienta BI con cuenta de servicio quedaría fuera.
- El consumo de bytes y slots solo incluye consultas que referencian una única tabla, por lo que es un piso.
- Solo se cubre el proyecto `sb-ecosistemaanalitico-lago` y 180 días de historia.
- Las valoraciones de costo de las opciones son cualitativas y deben validarse con precios vigentes y una prueba pequeña.
