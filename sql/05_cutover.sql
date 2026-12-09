-- =====================================================================
-- 05. Puesta en produccion
-- Antes: guardar backup/proc_dq_tabla_central_v1.sql (ya generado).
-- Los SP de carga siguen llamando proc_dq_tabla_central(dataset, tabla): no se modifican.
-- Rollback: ejecutar backup/proc_dq_tabla_central_v1.sql.
-- =====================================================================

-- 5.1 El SP existente delega en el motor generico
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_tabla_central`(
  p_dataset STRING,
  p_tabla   STRING
)
BEGIN
  CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v2`(p_dataset, p_tabla, 'EJECUTAR');
END;

-- 5.2 Notificacion a Chat solo para la tabla piloto (PENDIENTE: descomentar para activar)
-- UPDATE `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas`
-- SET notificar = TRUE
-- WHERE dataset_nombre = 'seguros_bolivar_full'
--   AND tabla_nombre   = 't_polizas_riesgos_endosos_full';
