param([string]$Dataset = 'seguros_bolivar_full', [string]$Tabla = 't_polizas_riesgos_endosos_full')
# Corre el motor v2 en modo SIMULAR y la ultima corrida del motor v1; guarda ambos en resultados/
$d = $PSScriptRoot
New-Item -ItemType Directory -Force "$d\resultados" | Out-Null
$sim = @"
CALL ``sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_motor_v2``('$Dataset','$Tabla','SIMULAR');
"@
$v1 = @"
SELECT nombre_regla, estado_calidad, mensaje_detalle, fecha_ejecucion
FROM ``sb-ecosistemaanalitico-lago.oficina_de_datos.dq_resultados_sp``
WHERE dataset_nombre = '$Dataset' AND tabla_nombre = '$Tabla' AND tipo_regla IS NULL
QUALIFY ROW_NUMBER() OVER (PARTITION BY nombre_regla ORDER BY fecha_ejecucion DESC) = 1
ORDER BY nombre_regla
"@
function Invoke-Bq([string]$sql, [string]$salida) {
  $tmp = [IO.Path]::GetTempFileName()
  [IO.File]::WriteAllText($tmp, $sql, (New-Object Text.UTF8Encoding $false))
  # stdout y stderr directo a archivo (evita bloqueo por buffer lleno en jobs largos)
  $p = Start-Process cmd.exe -ArgumentList "/c bq --headless query --use_legacy_sql=false --max_rows=200 --format=json < `"$tmp`" > `"$salida`" 2> `"$salida.err`"" -NoNewWindow -Wait -PassThru
  Remove-Item $tmp
  "ExitCode $salida : $($p.ExitCode)"
}
Invoke-Bq $sim "$d\resultados\sim_v2.txt"
Invoke-Bq $v1  "$d\resultados\ultimo_v1.txt"
'listo'
