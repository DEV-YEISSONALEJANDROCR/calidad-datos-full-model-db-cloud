-- =====================================================================
-- 15. proc_dq_tabla_central con motor v3
--
-- Es el procedimiento que los SPs de carga ya llaman al final:
--   CALL oficina_de_datos.proc_dq_tabla_central('<dataset>', '<tabla>');
-- Los SPs no se modifican. No se programa nada adicional.
--
-- Orden:
--   1. Motor v2 (igual que hoy).
--   2. Si la tabla esta en dq_catalogo_tablas: foto de metadatos de esa tabla y motor v3.
-- Ambos pasos escriben en el mismo log: dq_resultados_sp (los del v3 con prefijo [v3] en el mensaje).
-- Un fallo del paso 2 no tumba el SP de carga: se registra como ERROR (regla MOTOR_V3) en ese log.
-- Rollback: backup/proc_dq_tabla_central_v2.sql
-- =====================================================================
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_tabla_central`(
  p_dataset STRING,
  p_tabla   STRING
)
BEGIN
  CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v2`(p_dataset, p_tabla, 'EJECUTAR');

  BEGIN
    IF EXISTS (
      SELECT 1 FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_catalogo_tablas`
      WHERE dataset_nombre = p_dataset AND tabla_nombre = p_tabla AND activo
    ) THEN
      CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_snapshot_tabla`(p_dataset, p_tabla);
      CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v3`(p_dataset, p_tabla, 'EJECUTAR');
    END IF;
  EXCEPTION WHEN ERROR THEN
    INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp`
      (id_ejecucion, fecha_ejecucion, nombre_regla, metrica_evaluada, dataset_nombre, tabla_nombre,
       estado_calidad, mensaje_detalle, tipo_regla)
    VALUES (GENERATE_UUID(), CURRENT_DATETIME('America/Bogota'), 'MOTOR_V3', 'MOTOR',
            p_dataset, p_tabla, 'ERROR',
            SUBSTR(CONCAT('[v3] Fallo el control de metadatos al final del SP: ', @@error.message), 1, 1000),
            'MOTOR');
  END;
END;
