-- =====================================================================
-- 04. Prueba en paralelo (no escribe resultados ni notifica)
-- Requiere haber ejecutado 01, 02 y 03.
-- =====================================================================

-- 4.1 Simular el motor v2 sobre la tabla piloto
CALL `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v2`(
  'seguros_bolivar_full', 't_polizas_riesgos_endosos_full', 'SIMULAR'
);

-- 4.2 Comparar contra lo que dejo el SP v1 hoy (ultima corrida por regla).
--     El estado de v2 debe coincidir con v1 en FRESCURA y VOLUMEN
--     (v1 no evalua volumen cuando hay rezago; v2 si, puede haber alertas extra).
SELECT nombre_regla, estado_calidad, mensaje_detalle, fecha_ejecucion
FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp`
WHERE tabla_nombre = 't_polizas_riesgos_endosos_full'
QUALIFY ROW_NUMBER() OVER (PARTITION BY nombre_regla ORDER BY fecha_ejecucion DESC) = 1
ORDER BY nombre_regla;
