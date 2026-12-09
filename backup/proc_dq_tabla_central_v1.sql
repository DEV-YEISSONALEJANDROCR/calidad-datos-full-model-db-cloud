-- BACKUP proc_dq_tabla_central (v1)
CREATE OR REPLACE PROCEDURE `sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_tabla_central`(p_dataset STRING, p_tabla STRING)
BEGIN
    -- Declaración general de variables
    DECLARE v_id_ejecucion STRING;
    DECLARE v_sql_fecha STRING;
    DECLARE v_sql_tendencia STRING;
    DECLARE v_fecha_maxima TIMESTAMP;
    DECLARE v_prom_historico FLOAT64;
    DECLARE v_prom_reciente FLOAT64;
    DECLARE v_estado_calidad STRING;
    DECLARE v_mensaje_detalle STRING;
    DECLARE v_filtro_seguro STRING;
    DECLARE v_fecha_frescura_esperada DATE; 
    DECLARE v_chat_response STRING; 

    ----------------------------------------------------------------------
    -- INICIO DEL MOTOR: Itera sobre todas las reglas activas de la tabla
    ----------------------------------------------------------------------
    FOR regla IN (
        SELECT 
            nombre_regla, periodicidad, campo_fecha, llave_primaria, 
            metrica, filtro_where, umbral_tolerancia
        FROM `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_parametria_reglas`
        WHERE dataset_nombre = p_dataset 
          AND tabla_nombre = p_tabla 
          AND activo = TRUE
    )
    DO
        -- Reinicia identificadores y limpia el filtro por cada regla
        SET v_id_ejecucion = GENERATE_UUID();
        SET v_filtro_seguro = COALESCE(regla.filtro_where, '1=1');

        -- 1. Frescura
        IF UPPER(regla.periodicidad) = 'INTRADIARIO' THEN
            SET v_fecha_frescura_esperada = CURRENT_DATE('America/Bogota'); 
        ELSE 
            SET v_fecha_frescura_esperada = DATE_SUB(CURRENT_DATE('America/Bogota'), INTERVAL 1 DAY); 
        END IF;

        -- 2. Fecha Máxima 
        SET v_sql_fecha = FORMAT("""
            SELECT MAX(CAST(%s AS TIMESTAMP)) 
            FROM `sb-ecosistemaanalitico-lago.%s.%s`
            WHERE CAST(%s AS DATETIME) <= CURRENT_DATETIME('America/Bogota')
              AND (%s)
        """, regla.campo_fecha, p_dataset, p_tabla, regla.campo_fecha, v_filtro_seguro);
        
        EXECUTE IMMEDIATE v_sql_fecha INTO v_fecha_maxima;

        -- 3. Tendencia
        SET v_sql_tendencia = FORMAT("""
            WITH parametros AS (
                SELECT DATE_SUB(CURRENT_DATE('America/Bogota'), INTERVAL 1 DAY) AS fecha_ayer
            ),
            conteo_diario AS (
                SELECT 
                    CAST(%s AS DATE) AS fecha_registro, 
                    %s AS cantidad  
                FROM `sb-ecosistemaanalitico-lago.%s.%s`
                CROSS JOIN parametros p
                WHERE CAST(%s AS DATE) BETWEEN DATE_SUB(p.fecha_ayer, INTERVAL 27 DAY) AND p.fecha_ayer
                  AND (%s)
                GROUP BY 1
            ),
            promedios AS (
                SELECT
                    AVG(CASE WHEN c.fecha_registro < DATE_SUB(p.fecha_ayer, INTERVAL 6 DAY) THEN c.cantidad END) AS prom_hist,
                    AVG(CASE WHEN c.fecha_registro >= DATE_SUB(p.fecha_ayer, INTERVAL 6 DAY) THEN c.cantidad END) AS prom_rec
                FROM conteo_diario c
                CROSS JOIN parametros p
            )
            SELECT IFNULL(prom_hist, 0), IFNULL(prom_rec, 0) FROM promedios;
        """, 
        regla.campo_fecha, regla.metrica, p_dataset, p_tabla, regla.campo_fecha, v_filtro_seguro);

        EXECUTE IMMEDIATE v_sql_tendencia INTO v_prom_historico, v_prom_reciente;

        -- 4. Evaluación (usando el umbral dinámico de la tabla paramétrica)
        IF v_fecha_maxima IS NULL THEN
            SET v_estado_calidad = 'ALERTA';
            SET v_mensaje_detalle = 'La tabla está vacía o el filtro de negocio no arrojó resultados válidos.';
        ELSE
            IF CAST(v_fecha_maxima AS DATE) < v_fecha_frescura_esperada THEN
                SET v_estado_calidad = 'ALERTA';
                SET v_mensaje_detalle = CONCAT('Datos rezagados (', UPPER(regla.periodicidad), '). El último registro (', CAST(CAST(v_fecha_maxima AS DATE) AS STRING), ') es anterior a la fecha esperada (', CAST(v_fecha_frescura_esperada AS STRING), ').');
            ELSE
                IF v_prom_historico = 0 AND v_prom_reciente > 0 THEN
                    SET v_estado_calidad = 'OK';
                    SET v_mensaje_detalle = CONCAT('Fecha al día (', CAST(CAST(v_fecha_maxima AS DATE) AS STRING), '). Sin histórico suficiente.');
                ELSEIF v_prom_reciente < (v_prom_historico * regla.umbral_tolerancia) THEN
                    SET v_estado_calidad = 'ALERTA';
                    SET v_mensaje_detalle = CONCAT('Fecha al día. Pero el promedio reciente (', FORMAT("%'d", CAST(v_prom_reciente AS INT64)), ') cayó vs histórico (', FORMAT("%'d", CAST(v_prom_historico AS INT64)), ').');
                ELSE
                    SET v_estado_calidad = 'OK';
                    SET v_mensaje_detalle = CONCAT('Fecha al día (', CAST(CAST(v_fecha_maxima AS DATE) AS STRING), ') y volumen estable.');
                END IF;
            END IF;
        END IF;

        -- 5. Inserción de resultados
        INSERT INTO `sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp` (
            id_ejecucion, fecha_ejecucion, nombre_regla, metrica_evaluada, filtro_aplicado,
            dataset_nombre, tabla_nombre, periodicidad_carga, campo_fecha, llave_primaria, 
            fecha_maxima_encontrada, promedio_diario_historico, promedio_diario_ultimos_7_dias, 
            estado_calidad, mensaje_detalle
        )
        VALUES (
            v_id_ejecucion, CURRENT_DATETIME('America/Bogota'), UPPER(regla.nombre_regla), 
            UPPER(regla.metrica), v_filtro_seguro, p_dataset, p_tabla, UPPER(regla.periodicidad), 
            regla.campo_fecha, regla.llave_primaria, v_fecha_maxima, v_prom_historico, 
            v_prom_reciente, v_estado_calidad, v_mensaje_detalle
        );

        -- 6. Notificación a Google Chat (Solo para POC de Riesgos Endosos)
        -- IF v_estado_calidad = 'ALERTA' AND p_tabla = 't_polizas_riesgos_endosos_full' THEN
        --     SET v_chat_response = `sb-ecosistemaanalitico-lago.oficina_de_datos.notificar_chat`(
        --         CONCAT(' *ALERTA DQ* | Regla: ', regla.nombre_regla, ' | ', v_mensaje_detalle)
        --     );
        -- END IF;

    END FOR;
END;