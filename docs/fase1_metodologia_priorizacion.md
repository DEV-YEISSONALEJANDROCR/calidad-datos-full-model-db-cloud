# Fase 1. Metodología de priorización de tablas `_full` (MVP de 58 tablas)

Proyecto: `sb-ecosistemaanalitico-lago` | Región: US | Fecha de ejecución: ver `resultados/fase1_usabilidad.csv`

## 1. Objetivo
Elegir qué tablas `_full` entran primero al control de calidad, según cuánto se consultan, para concentrar el esfuerzo donde hay más impacto (Pareto 80/20).

## 2. Alcance y decisiones acordadas
| Decisión | Valor |
|---|---|
| Universo | Tablas con sufijo `_full` en dataset y en tabla (ambos), excluyendo las que tienen `backup` en el nombre (sin distinguir mayúsculas). Las 16 tablas backup que existen hoy en datasets `_full` no terminan en `_full`, así que el resultado (58 tablas) no cambia |
| Ventana | 180 días (retención máxima de `INFORMATION_SCHEMA.JOBS`) |
| Proyecto | Solo `sb-ecosistemaanalitico-lago` |
| Fuente | `region-us`.`INFORMATION_SCHEMA.JOBS_BY_PROJECT` (metadatos, solo lectura) |
| Dos conteos | **Usuarios** (excluye cuentas `*.gserviceaccount.com`) y **Total** (todo) |
| Vistas | Una consulta a una vista ya cuenta sobre las tablas base `_full` (BigQuery las registra en `referenced_tables`). No se listan vistas aparte |
| Criterio de priorización | Conteo de **usuarios** |

## 3. Método
1. Se toman los jobs `QUERY` en estado `DONE`, sin error y sin cache hit (con cache, `referenced_tables` viene vacío).
2. Se expande `referenced_tables` y se conservan las tablas `_full`.
3. Se excluyen las escrituras de un job sobre su propia tabla (MERGE/UPDATE/DELETE de los SPs).
4. Se cuenta `COUNT(DISTINCT job_id)` por tabla, en las dos variantes (usuarios y total).
5. Se calcula participación `%` = consultas de la tabla / consultas de todas las tablas `_full`.
6. Se ordena de mayor a menor y se calcula el `%` acumulado.
7. Zona Pareto según el acumulado **anterior** a la tabla: A si < 80 %, B si < 95 %, C el resto. La tabla que cruza el 80 % queda dentro de A.

SQL: `sql/fase1_usabilidad_tablas_full.sql`. Costo: unas 83 GB como máximo (columnas de metadatos; no se lee `query`).

## 4. Resultado
- Tablas `_full` consultadas al menos una vez (cualquier tipo de cuenta): 622. De ellas, 108 solo fueron consultadas por cuentas de servicio (0 consultas de usuarios).
- Consultas de usuarios sobre `_full` en 180 días: **19.561**. Consultas totales (incluye cuentas de servicio): 178.432.

| Zona (por usuarios) | Tablas | % de tablas | Consultas | % de consultas | % acumulado |
|---|---|---|---|---|---|
| **A (MVP)** | **58** | **9,3 %** | **15.695** | **80,24 %** | 80,24 % |
| B | 147 | 23,6 % | 2.890 | 14,77 % | 95,01 % |
| C | 417 | 67,0 % | 976 | 4,99 % | 100 % |

La tabla 58 (la que cruza el 80 %) es `t_cartera_portal_aliados_full` con 54 consultas.
Las 58 tablas del MVP son el 9,3 % del universo y concentran el 80 % del uso. Listado: `resultados/zona_a_58.csv`.

### Composición de las 58 tablas por dataset
`seguros_bolivar_full` 25, `bancaseguros_full` 7, `davivienda_full` 6, `operaciones_log_fac_full` 5, `call_center_full` 3, y 1 a 2 tablas en `contact_center_full`, `bienestar_seguros_bolivar_full`, `golden_records_full`, `el_libertador_full`, `financiero_seguros_bolivar_full`, `cartera_full`, `jelpit_full`, `encuestas_full`.

### Las 5 más consultadas (usuarios)
`t_facturacion_full` 2.156 (11,0 %), `t_polizas_riesgos_endosos_full` 1.721 (8,8 %), `t_resultados_comerciales_full` 1.284 (6,6 %), `t_actividades_operacion_full` 801 (4,1 %), `t_creados_operaciones_full` 660 (3,4 %). Juntas suman 33,9 %.

## 5. Limitaciones
- La exclusión de cuentas de servicio también saca a una herramienta BI que consulte con una cuenta de servicio.
- Un script o SP que lee una tabla varias veces suma varias consultas (afecta sobre todo al conteo total).
- 23 de las 58 tablas tienen un conteo total más de 5 veces mayor al de usuarios: su uso lo domina algún pipeline. Siguen en el MVP por su uso humano.
- `consultas_usuarios_via_vista` es aproximada: marca el job si usó alguna vista.
- La ventana es de 180 días; no se ve histórico anterior.
- Las 108 tablas sin consultas de usuarios caen en zona C; no se evaluó su criticidad por otras vías (p. ej. consumo por pipelines).
