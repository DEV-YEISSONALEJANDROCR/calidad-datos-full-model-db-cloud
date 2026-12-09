# Resumen ejecutivo

## Problema
Las tablas transformadas `_full` del lago de datos en BigQuery se actualizan con Stored Procedures programados. El control de calidad actual, un "mini SP" que evalúa tendencias contra una tabla paramétrica, no escala: las tablas son muy heterogéneas, sus conteos son muy volátiles y cada una necesita reglas de negocio propias. Hoy solo 7 de las 58 tablas más usadas tienen alguna regla (todas de frescura y volumen) y ninguna regla envía notificaciones.

## Enfoque
1. **Priorizar por uso real.** Se midió cuántas veces consultaron los usuarios cada tabla `_full` en 180 días, para concentrar el esfuerzo donde más impacto tiene.
2. **Evolucionar el motor existente.** En lugar de adoptar una herramienta nueva, se propone extender `proc_dq_motor_v2` con reglas en YAML, mediciones basadas en metadatos (casi cero bytes) y bandas dinámicas para la volatilidad.
3. **Observar, alertar y remediar.** Un tablero de salud, un despachador de alertas desacoplado y un agente de remediación que parte en modo diagnóstico y gana autonomía por etapas.

## Hallazgos clave
| Hallazgo | Cifra |
|---|---|
| Tablas `_full` consultadas en 180 días | 622 |
| Consultas de usuarios sobre `_full` | 19.561 |
| Tablas del MVP (zona A del Pareto) | **58 tablas = 9,3 % de las tablas, 15.695 consultas = 80,24 % del uso** |
| Tablas del MVP con alguna regla hoy | 7 de 58 (todas legacy) |
| Tablas del MVP particionadas | 22 de 58 (concentran 10.351 de 11.039 GB) |
| Consultas de usuarios con reserva de slots | 98 %: el ahorro se mide en cuota, no en dinero por byte |
| Consumo de usuarios en tablas ya particionadas | 49,0 TB de 55,1 TB facturados (89 %) |

## Propuesta
- **Fase 1.** Metodología repetible y SQL de solo lectura para priorizar. Resultado: 58 tablas en el MVP.
- **Fase 2.** Reglas por tabla en YAML (Git) cargadas a la tabla de parametría; controles de frescura, volumen, nulidad, unicidad, esquema y consistencia; bandas dinámicas (mediana y MAD por día de la semana) en lugar de umbrales fijos; ejecución independiente de los SPs.
- **Fase 2b (valor agregado).** El mayor ahorro de cuota no está en particionar tablas nuevas, que son pequeñas, sino en lograr que las consultas aprovechen la partición existente y en revisar 4 tablas particionadas por una columna entera.
- **Fase 3.** Tablero en Looker Studio sobre tablas de auditoría pequeñas; despachador de alertas con deduplicación; agente de remediación con cuatro niveles de acción (informar, reintento controlado, aprobación humana, escalar) y salvaguardas estrictas.

## Alcance y estado
Todo el trabajo hasta ahora es de **solo lectura**: se consultaron metadatos (`INFORMATION_SCHEMA`) y se generaron documentos y archivos de resultados en el workspace. No se modificó ningún esquema, dato ni Stored Procedure. Los DDL, YAML y esquemas de código de este documento son ejemplos para revisión.

## Decisiones que se piden al equipo
1. ¿Se acepta YAML en Git como fuente de verdad de las reglas?
2. ¿Quién es el responsable de cada una de las 58 tablas?
3. ¿Quiénes aprueban acciones de remediación (N2) y por qué canal?
4. ¿Qué tablas tienen carga idempotente (reintentables)?
5. ¿Se aprueba un LLM (Vertex AI) con las salvaguardas propuestas o se parte con un runbook determinista?
6. ¿Dónde se prueba (proyecto de pruebas o producción en modo `SIMULAR`)?
7. ¿Se autoriza evaluar cambios de particionamiento? Requiere recrear tablas y ajustar SPs.
