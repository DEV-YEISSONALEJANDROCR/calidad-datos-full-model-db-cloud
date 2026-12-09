## Qué cambia
<!-- Tablas y reglas afectadas. Código Jira de la HU: -->

## Tipo de cambio
- [ ] Reglas de una tabla (`reglas/*.yaml`)
- [ ] Herramientas (`herramientas/`)
- [ ] SQL (`sql/`)
- [ ] Documentación

## Lista de verificación
- [ ] `python herramientas/validar_reglas.py` termina sin errores
- [ ] No se agregan campos `PENDIENTE` nuevos (o se explica por qué)
- [ ] El responsable de la tabla revisó y aprobó el cambio de reglas
- [ ] Las reglas `CUSTOM` limitan el escaneo con `{{filtro_particion}}` o `TABLESAMPLE`
- [ ] No hay credenciales, tokens ni datos personales en los archivos
- [ ] Si hay SQL generado para ejecutar en BigQuery, se indica quién lo autoriza
