-- Verificacion posterior al 05 (solo lectura)
SELECT 'definicion_central' AS chequeo,
       CAST(STRPOS(routine_definition, 'proc_dq_motor_v2') > 0 AS STRING) AS valor
FROM `sb-ecosistemaanalitico-lago.oficina_de_datos`.INFORMATION_SCHEMA.ROUTINES
WHERE routine_name = 'proc_dq_tabla_central'
UNION ALL
SELECT 'reglas_con_notificar_true', CAST(COUNTIF(notificar) AS STRING)
FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas`;
