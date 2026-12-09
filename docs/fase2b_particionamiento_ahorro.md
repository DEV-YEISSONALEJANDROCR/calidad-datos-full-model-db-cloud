# Fase 2b. Particionamiento de las 58 tablas del MVP y ahorro de cuota

Solo lectura. No se creó ni modificó ninguna tabla. Datos: `resultados/particionamiento_zona_a.csv`, `resultados/consumo_zona_a.csv`, `resultados/consumo_vs_particion.csv`.

## 1. Cómo se midió
1. **Particionamiento:** `INFORMATION_SCHEMA.COLUMNS` (`is_partitioning_column`, `clustering_ordinal_position`) y `TABLE_OPTIONS` (`require_partition_filter`) de cada dataset; tamaño con `region-us.INFORMATION_SCHEMA.TABLE_STORAGE`.
2. **Consumo:** `JOBS_BY_PROJECT`, últimos 180 días, solo consultas de usuarios (sin cuentas de servicio), sin cache hit, y solo jobs que referencian **una única tabla**. Con una sola tabla, los bytes y slots del job se atribuyen a esa tabla sin ambigüedad. Los jobs con varias tablas quedan fuera, así que las cifras son un piso.
3. **Indicadores por tabla:** TB facturados, horas-slot, mediana de GB por consulta frente al tamaño de la tabla, y % de consultas que leen casi toda la tabla (≥ 90 % de su tamaño).

## 2. Resultados
**Estado actual de las 58 tablas**
- Particionadas: 22 (10.351 GB de 11.039 GB). No particionadas: 36 (688 GB).
- Con clustering: 15. Con `require_partition_filter`: ninguna.
- 4 particionadas por una columna entera (`CODIGO_RAMO_EMISION`, `CODIGO_PRODUCTO`), no por fecha: `t_facturacion_full`, `t_siniestros_full`, `t_recaudo_full`, `t_autos_riesgos_endosos_full`.

**Consumo de usuarios en jobs de una sola tabla (51 de las 58 tablas aparecen)**
- 4.475 consultas, 55,1 TB facturados, 532 horas-slot.
- 4.400 de las 4.475 (98 %) corren con reserva de slots. Por eso el ahorro se mide en cuota (horas-slot), no en dinero por byte.
- Tablas no particionadas: 30 tablas, 6,1 TB (11 %), 1.592 consultas.
- Tablas particionadas: 21 tablas, 49,0 TB (89 %), 2.883 consultas.

## 3. Conclusión
La mayor parte del consumo está en tablas que **ya están particionadas**. Particionar las 36 restantes ahorra poco, porque son pequeñas (0,7 TB en total). El ahorro grande está en lograr que las consultas sobre tablas ya particionadas usen la partición. Hay tres frentes:

| Frente | Tablas | Evidencia | Acción propuesta |
|---|---|---|---|
| **1. Particionar tablas medianas con lecturas casi completas** | `t_cliente_portal_aliados_full` (58,6 GB, 2,6 TB facturados, 37,5 h-slot), `t_contactabilidad_clientes_full` (14 GB, 30 % de consultas leen casi todo), `t_estrategia_renovacion_portal_aliados_full` (25 %) | Sin partición, mediana de 6 GB por consulta sobre 58 GB | Particionar por fecha, previa verificación del filtro que usan los usuarios |
| **2. Tablas particionadas que se leen casi completas** | `t_polizas_tom_ase_ben_vigentes_full` (81 % de consultas leen casi toda la tabla; 33 GB), `t_datacredito_bimestral2_full` (2,6 TB; 5,3 TB facturados; mediana 13,5 GB) | La partición existe pero las consultas no la aprovechan | Revisar con usuarios los filtros; usar vistas que obliguen el filtro de fecha; `require_partition_filter` |
| **3. Particionadas por columna entera** | Las 4 de arriba, de las cuales `t_facturacion_full` (206 GB) es la más consultada | La mediana por consulta es baja (2,5 GB), pero el consumo depende del filtro por ramo | Evaluar si conviene partición por fecha (más usual en consultas) y clustering por ramo |

Las tablas con mayor consumo absoluto, `t_polizas_riesgos_endosos_full` (13,2 TB, 107 h-slot) y `t_resultados_comerciales_full` (12,5 TB, 227 h-slot), ya están particionadas por fecha con clustering, y sus consultas leen muy poco de la tabla completa (2,3 % y 0,3 %). El volumen viene del número de consultas, no de falta de partición.

## 4. Lo que falta para decidir (no se puede asegurar con los datos actuales)
- Qué columna filtran realmente los usuarios en cada tabla candidata. Requiere analizar el texto de `query` en `JOBS` solo para las ~10 tablas candidatas (más costoso; se haría acotado).
- Cuánto se ahorraría por tabla. Una estimación honesta necesita simular las consultas reales contra una copia particionada con `--dry_run` (bytes por consulta, sin ejecutar).
- Cómo se cargan hoy esas tablas (los SPs usan `CREATE OR REPLACE` o `MERGE`). Cambiar el particionamiento obliga a recrear la tabla y ajustar el SP.
- El ahorro de cuota depende de la presión sobre la reserva en las horas pico. Hay que cruzarlo con los datos de utilización de slots.

## 5. Restricciones
- Cualquier cambio de particionamiento modifica tablas y SPs. Queda fuera del alcance de solo lectura; requiere autorización explícita, copia previa y validación con los dueños.
- Las cifras de consumo son un piso: excluyen jobs con varias tablas.
