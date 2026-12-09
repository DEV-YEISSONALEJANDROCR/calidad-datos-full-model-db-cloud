$ErrorActionPreference = 'Continue'
$dir = $PSScriptRoot
$q = "SELECT routine_definition FROM ``sb-ecosistemaanalitico-lago.oficina_de_datos``.INFORMATION_SCHEMA.ROUTINES WHERE routine_name='proc_dq_tabla_central'"
$tmp = Join-Path $dir 'tmp.json'
$psi = New-Object Diagnostics.ProcessStartInfo
$psi.FileName = 'cmd.exe'
$psi.Arguments = '/c bq query --use_legacy_sql=false --format=json "' + $q.Replace('"','\"') + '"'
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false
$psi.StandardOutputEncoding = [Text.Encoding]::GetEncoding(1252)
$p = [Diagnostics.Process]::Start($psi)
$out = $p.StandardOutput.ReadToEnd()
$null = $p.StandardError.ReadToEnd()
$p.WaitForExit()
$out = $out.Replace('\U0001f6a8', '')
$o = ($out | ConvertFrom-Json)[0]
$txt = "-- BACKUP proc_dq_tabla_central (v1)`r`nCREATE OR REPLACE PROCEDURE ``sb-ecosistemaanalitico-lago.oficina_de_datos.proc_dq_tabla_central``(p_dataset STRING, p_tabla STRING)`r`n$($o.routine_definition);"
[IO.File]::WriteAllText((Join-Path $dir 'proc_dq_tabla_central_v1.sql'), $txt, (New-Object Text.UTF8Encoding $false))
"Respaldo escrito: " + $txt.Length + " caracteres"
