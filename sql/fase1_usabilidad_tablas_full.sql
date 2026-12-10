-- =====================================================================
-- FASE 1. Usabilidad de tablas _full (ultimos 180 dias) + Pareto
-- Solo lectura. Fuente: INFORMATION_SCHEMA.JOBS_BY_PROJECT (metadatos).
--
-- Parametros a ajustar:
--   * region-us          -> region de los datasets (aqui: US)
--   * v_proyecto         -> proyecto donde viven las tablas _full
--   * v_dias             -> ventana (JOBS retiene maximo 180 dias)
--
-- Dos conteos por tabla:
--   consultas_total    : todo job de lectura (usuarios + cuentas de servicio/pipelines)
--   consultas_usuarios : excluye cuentas de servicio (*.gserviceaccount.com)
-- Cada conteo trae su % de participacion, % acumulado y zona Pareto (A<=80%, B<=95%, C resto).
--
-- Vistas: si un usuario consulta una vista, JOBS registra en referenced_tables
-- las tablas base (_full) y en referenced_logical_views la vista. Por eso la
-- consulta via vista ya suma a la tabla _full. consultas_via_vista = cuantas
-- de esas fueron a traves de alguna vista (aproximado: el job uso al menos una vista).
--
-- FinOps: no lee la columna `query`; filtra por creation_time (columna de particion).
-- =====================================================================
DECLARE v_proyecto STRING DEFAULT 'sb-ecosistemaanalitico-lago';
DECLARE v_dias     INT64  DEFAULT 180;

WITH uso AS (
  SELECT
    t.dataset_id,
    t.table_id,
    j.job_id,
    j.user_email,
    j.creation_time,
    ENDS_WITH(j.user_email, '.gserviceaccount.com') AS es_cuenta_servicio,
    EXISTS (
      SELECT 1 FROM UNNEST(j.referenced_logical_views) v
      WHERE NOT CONTAINS_SUBSTR(v.dataset_id, 'INFORMATION_SCHEMA')
        AND NOT CONTAINS_SUBSTR(v.table_id, 'INFORMATION_SCHEMA')
        AND NOT STARTS_WITH(v.dataset_id, 'region-')
    ) AS via_vista
  FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT AS j,
       UNNEST(j.referenced_tables) AS t
  WHERE j.creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL v_dias DAY)
    AND j.job_type = 'QUERY'
    AND j.state = 'DONE'
    AND j.error_result IS NULL
    AND COALESCE(j.cache_hit, FALSE) = FALSE          -- referenced_tables solo se llena sin cache
    AND t.project_id = v_proyecto
    AND ENDS_WITH(t.dataset_id, '_full')
    AND ENDS_WITH(t.table_id, '_full')
    AND NOT CONTAINS_SUBSTR(t.table_id, 'backup')     -- excluye respaldos (sin distinguir mayusculas)
    -- excluye escrituras sobre la propia tabla (MERGE/UPDATE/DELETE de los SPs)
    AND NOT (j.destination_table.project_id = t.project_id
             AND j.destination_table.dataset_id = t.dataset_id
             AND j.destination_table.table_id = t.table_id)
),
agg AS (
  SELECT
    dataset_id,
    table_id,
    COUNT(DISTINCT job_id)                                              AS consultas_total,
    COUNT(DISTINCT IF(NOT es_cuenta_servicio, job_id, NULL))            AS consultas_usuarios,
    COUNT(DISTINCT IF(NOT es_cuenta_servicio, user_email, NULL))        AS usuarios_distintos,
    COUNT(DISTINCT IF(NOT es_cuenta_servicio AND via_vista, job_id, NULL)) AS consultas_usuarios_via_vista,
    MAX(IF(NOT es_cuenta_servicio, creation_time, NULL))                AS ultima_consulta_usuario
  FROM uso
  GROUP BY dataset_id, table_id
),
pareto AS (
  SELECT
    *,
    SAFE_DIVIDE(consultas_total,    SUM(consultas_total)    OVER ()) AS pct_total,
    SAFE_DIVIDE(consultas_usuarios, SUM(consultas_usuarios) OVER ()) AS pct_usuarios,
    SUM(consultas_total)    OVER (ORDER BY consultas_total DESC, table_id
                                  ROWS UNBOUNDED PRECEDING) AS acum_total,
    SUM(consultas_usuarios) OVER (ORDER BY consultas_usuarios DESC, table_id
                                  ROWS UNBOUNDED PRECEDING) AS acum_usuarios,
    SUM(consultas_total)    OVER () AS suma_total,
    SUM(consultas_usuarios) OVER () AS suma_usuarios
  FROM agg
)
SELECT
  dataset_id,
  table_id,
  consultas_usuarios,
  usuarios_distintos,
  consultas_usuarios_via_vista,
  ROUND(100 * pct_usuarios, 2)                                  AS pct_usuarios,
  ROUND(100 * SAFE_DIVIDE(acum_usuarios, suma_usuarios), 2)     AS pct_acum_usuarios,
  CASE WHEN SAFE_DIVIDE(acum_usuarios - consultas_usuarios, suma_usuarios) < 0.80 THEN 'A'
       WHEN SAFE_DIVIDE(acum_usuarios - consultas_usuarios, suma_usuarios) < 0.95 THEN 'B'
       ELSE 'C' END                                             AS zona_pareto_usuarios,
  consultas_total,
  ROUND(100 * pct_total, 2)                                     AS pct_total,
  ROUND(100 * SAFE_DIVIDE(acum_total, suma_total), 2)           AS pct_acum_total,
  CASE WHEN SAFE_DIVIDE(acum_total - consultas_total, suma_total) < 0.80 THEN 'A'
       WHEN SAFE_DIVIDE(acum_total - consultas_total, suma_total) < 0.95 THEN 'B'
       ELSE 'C' END                                             AS zona_pareto_total,
  ultima_consulta_usuario
FROM pareto
ORDER BY consultas_usuarios DESC, consultas_total DESC;
