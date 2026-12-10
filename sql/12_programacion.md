# Programación de procesos del control de calidad

No hay consultas programadas propias del control. Se ejecuta al final de cada SP de carga:
`CALL oficina_de_datos.proc_dq_tabla_central('<dataset>', '<tabla>')` (ver `docs/motor_v3.md`).

## Historial
| Fecha | Cambio |
|---|---|
| 09/12/2026 | Se creó la consulta programada `proc_dq_snapshot_metadatos` (`every day 10:00` UTC = 05:00 Colombia, cuenta `ingenieria-datos@sb-ecosistemaanalitico-lago.iam.gserviceaccount.com`, ID `projects/287760044484/locations/us/transferConfigs/6b196dd6-0000-2fcb-b4ba-089e082cbe00`) |
| 10/12/2026 | Se eliminó: la foto de metadatos la toma cada SP al terminar, vía `proc_dq_tabla_central` |

El monitoreo existente (`PROC_MONITOR_CALIDAD_DATOS*`, `tablas_monitor_atrasadas_hora`, `gobierno_wf_calidad_datos`) no se modificó.
