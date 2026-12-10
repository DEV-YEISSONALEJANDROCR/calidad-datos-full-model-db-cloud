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
-- Un fallo del paso 2 no tumba el SP de carga: se registra como ERROR en dq_resultados_v3.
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
    INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_v3`
      (id_ejecucion, ejecutado_en, fecha, dataset_nombre, tabla_nombre, nombre_regla, tipo_regla, estado, mensaje)
    VALUES (GENERATE_UUID(), CURRENT_TIMESTAMP(), CURRENT_DATE('America/Bogota'),
            COALESCE(p_dataset, '(nulo)'), COALESCE(p_tabla, '(nulo)'), 'MOTOR_V3', 'MOTOR', 'ERROR',
            SUBSTR(CONCAT('Fallo el control v3 al final del SP: ', @@error.message), 1, 1000));
  END;
END;
