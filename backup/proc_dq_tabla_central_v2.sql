-- BACKUP proc_dq_tabla_central (v2), tomado de BigQuery el 09/12/2026.
-- Ultima modificacion en BigQuery: 2026-11-24 20:51 UTC. Igual a sql/05_cutover.sql (5.1).
-- Rollback del control al final del SP: ejecutar este archivo.
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_tabla_central`(
  p_dataset STRING,
  p_tabla   STRING
)
BEGIN
  CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v2`(p_dataset, p_tabla, 'EJECUTAR');
END;
