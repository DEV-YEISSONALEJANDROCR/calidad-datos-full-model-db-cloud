# Programación de procesos del control de calidad

| Consulta programada | Horario (UTC) | Hora Colombia | Cuenta de servicio | Qué ejecuta |
|---|---|---|---|---|
| `proc_dq_snapshot_metadatos` | `every day 10:00` | 05:00 | `ingenieria-datos@sb-ecosistemaanalitico-lago.iam.gserviceaccount.com` | `CALL oficina_de_datos.proc_dq_snapshot_metadatos()` |

- Región: `us`. ID: `projects/287760044484/locations/us/transferConfigs/6b196dd6-0000-2fcb-b4ba-089e082cbe00`.
- Las consultas programadas guardan la hora en UTC. Colombia es UTC-5 todo el año (sin horario de verano).
- El procedimiento es idempotente: volver a ejecutarlo el mismo día reemplaza la foto de ese día.
- No reemplaza ni modifica el monitoreo existente (`PROC_MONITOR_CALIDAD_DATOS*`, `tablas_monitor_atrasadas_hora`, `gobierno_wf_calidad_datos`).

## Ver las últimas ejecuciones
```powershell
bq ls --transfer_run --max_results=5 projects/287760044484/locations/us/transferConfigs/6b196dd6-0000-2fcb-b4ba-089e082cbe00
```

## Deshacer
Eliminar la consulta programada desde la consola de BigQuery (Consultas programadas) o con
`bq rm --transfer_config <ID>`, y luego los objetos con `DROP` (ver `10_ddl_snapshots.sql` y `11_proc_dq_snapshot_metadatos.sql`).
