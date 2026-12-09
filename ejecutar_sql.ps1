param([Parameter(Mandatory=$true)][string]$Archivo, [string]$Formato = 'pretty', [string]$Salida)
# Ejecuta un archivo .sql en BigQuery (script multi-sentencia).
# stdout y stderr van directo a archivo para evitar bloqueos en jobs largos.
if (-not $Salida) { $Salida = [IO.Path]::ChangeExtension($Archivo, '.log') }
$sql = [IO.File]::ReadAllText($Archivo, [Text.Encoding]::UTF8)
# bq lee stdin con la codepage de la consola: se escapan los caracteres no ASCII como \uXXXX (validos en literales de BigQuery)
$sql = [regex]::Replace($sql, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
$tmp = [IO.Path]::GetTempFileName()
[IO.File]::WriteAllText($tmp, $sql, (New-Object Text.UTF8Encoding $false))
$p = Start-Process cmd.exe -ArgumentList "/c bq --headless query --use_legacy_sql=false --max_rows=200 --format=$Formato < `"$tmp`" > `"$Salida`" 2>&1" -NoNewWindow -Wait -PassThru
Remove-Item $tmp -ErrorAction SilentlyContinue
"ExitCode: $($p.ExitCode) | log: $Salida"
