param([switch]$CheckOnly, [string]$CaptureDirectory)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
$instance = 'FitClubPortable_Alexander'
$database = 'FitClub_Portable'
$data = Join-Path $root 'Data'
$mdf = Join-Path $data 'FitClub.mdf'
$ldf = Join-Path $data 'FitClub_log.ldf'
$initial = Join-Path $root 'Backup\Initial.bak'
$latest = Join-Path $root 'Backup\Latest.bak'
$lockFile = $null
$attached = $false
$started = $false
$appProcess = $null
$failed = $false
$connection = $null
$mutex = $null
$mutexHeld = $false

function SqlLiteral([string]$value) { return "N'" + $value.Replace("'", "''") + "'" }
function Query([string]$sql) {
    $command = $connection.CreateCommand()
    $command.CommandTimeout = 120
    $command.CommandText = $sql
    try {
        $table = New-Object System.Data.DataTable
        $reader = $command.ExecuteReader()
        try { $table.Load($reader) } finally { $reader.Dispose() }
        return ,$table
    } finally { $command.Dispose() }
}

try {
    Write-Host 'FitClub — запуск с переносного диска' -ForegroundColor Cyan
    Write-Host 'Не отключайте диск и не закрывайте это окно, пока работает FitClub.'
    $localdb = Join-Path $env:ProgramFiles 'Microsoft SQL Server\170\Tools\Binn\SqlLocalDB.exe'
    if (!(Test-Path -LiteralPath $localdb)) {
        throw 'Сначала запустите 1-Install-Database.cmd в папке комплекта. Установите SQL Server 2025 LocalDB, затем повторите запуск.'
    }
    $mutex = New-Object System.Threading.Mutex($false, 'Local\FitClubPortable_Alexander')
    try { $mutexHeld = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $mutexHeld = $true }
    if (!$mutexHeld) { throw 'Переносной FitClub уже открыт. Используйте существующее окно.' }
    New-Item -ItemType Directory -Force $data | Out-Null
    $lockFile = [IO.File]::Open((Join-Path $data '.run.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    $instances = @(& $localdb info)
    if ($LASTEXITCODE -ne 0) { throw 'Не удалось прочитать список LocalDB.' }
    if ($instances -notcontains $instance) {
        & $localdb create $instance '17.0' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Не удалось создать экземпляр LocalDB 2025.' }
    }
    & $localdb start $instance | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Не удалось запустить LocalDB.' }
    $started = $true
    Add-Type -AssemblyName System.Data
    $builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
    $builder['Data Source'] = "(localdb)\$instance"
    $builder['Initial Catalog'] = 'master'
    $builder['Integrated Security'] = $true
    $builder['Encrypt'] = $false
    $builder['TrustServerCertificate'] = $true
    $builder['Connect Timeout'] = 30
    $builder['Pooling'] = $false
    $connection = New-Object System.Data.SqlClient.SqlConnection($builder.ConnectionString)
    $connection.Open()
    $existing = Query "SELECT physical_name FROM sys.master_files WHERE database_id=DB_ID(N'$database') AND type=0"
    if ($existing.Rows.Count -gt 0) {
        if (![string]::Equals([string]$existing.Rows[0].physical_name, $mdf, [StringComparison]::OrdinalIgnoreCase)) {
            $started = $false
            throw 'Этот экземпляр занят другой копией FitClub. Закройте её штатным способом и повторите запуск.'
        }
        $attached = $true
    } elseif (Test-Path -LiteralPath $mdf) {
        if (!(Test-Path -LiteralPath $ldf)) { throw 'Отсутствует Data\FitClub_log.ldf. Восстановите полную папку Data из копии.' }
        Query "CREATE DATABASE [$database] ON (FILENAME=$(SqlLiteral $mdf)),(FILENAME=$(SqlLiteral $ldf)) FOR ATTACH" | Out-Null
        $attached = $true
    } else {
        if (Test-Path -LiteralPath $ldf) { throw 'Неполный комплект Data: найден журнал без основного файла базы. Автоматическая перезапись отменена.' }
        $restoreFrom = $initial
        if (Test-Path -LiteralPath $latest) { $restoreFrom = $latest }
        if (!(Test-Path -LiteralPath $restoreFrom)) { throw 'Не найдена резервная копия в Backup.' }
        Write-Host 'Перенос текущих данных в базу на диске...'
        Query "RESTORE DATABASE [$database] FROM DISK=$(SqlLiteral $restoreFrom) WITH MOVE N'FitClub_Study' TO $(SqlLiteral $mdf), MOVE N'FitClub_Study_log' TO $(SqlLiteral $ldf), CHECKSUM" | Out-Null
        $attached = $true
    }
    $counts = Query "SELECT (SELECT COUNT(*) FROM [$database].dbo.Members) AS Clients,(SELECT COUNT(*) FROM [$database].dbo.Sessions) AS Sessions,(SELECT COUNT(*) FROM [$database].dbo.Bookings) AS Bookings"
    Write-Host ("База подключена. Клиентов: {0}; занятий: {1}; записей: {2}." -f $counts.Rows[0].Clients,$counts.Rows[0].Sessions,$counts.Rows[0].Bookings)
    Write-Host "Данные: $data"
    if ($CheckOnly) {
        Query "DBCC CHECKDB (N'$database') WITH NO_INFOMSGS" | Out-Null
        Write-Host 'Целостность базы проверена.' -ForegroundColor Green
    } else {
        $builder['Initial Catalog'] = $database
        $builder['Encrypt'] = $true
        $appExe = Join-Path $root 'App\FitClub.exe'
        if (!(Test-Path -LiteralPath $appExe)) { throw 'Не найден App\FitClub.exe.' }
        $runtimeExe = Join-Path $root 'Runtime\dotnet.exe'
        if (!(Test-Path -LiteralPath $runtimeExe)) { throw 'Не найдена переносная среда Runtime\dotnet.exe.' }
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $runtimeExe
        $startInfo.WorkingDirectory = Split-Path -Parent $appExe
        $startInfo.UseShellExecute = $false
        $startInfo.EnvironmentVariables['FITCLUB_CONNECTION_STRING'] = $builder.ConnectionString
        $startInfo.EnvironmentVariables['DOTNET_ROOT'] = Join-Path $root 'Runtime'
        $startInfo.EnvironmentVariables['DOTNET_MULTILEVEL_LOOKUP'] = '0'
        $startInfo.Arguments = '"' + (Join-Path $root 'App\FitClub.dll') + '"'
        if ($CaptureDirectory) {
            if ($CaptureDirectory.Contains('"')) { throw 'Недопустимый путь для снимков.' }
            $startInfo.Arguments += ' --capture "' + $CaptureDirectory + '"'
        }
        $appProcess = [Diagnostics.Process]::Start($startInfo)
        $appProcess.WaitForExit()
        if ($appProcess.ExitCode -ne 0) { throw "FitClub завершился с ошибкой $($appProcess.ExitCode)." }
    }
    Query "BACKUP DATABASE [$database] TO DISK=$(SqlLiteral $latest) WITH INIT,CHECKSUM" | Out-Null
    Query "RESTORE VERIFYONLY FROM DISK=$(SqlLiteral $latest) WITH CHECKSUM" | Out-Null
    Write-Host 'Резервная копия обновлена.'
} catch {
    $failed = $true
    Write-Host $_.Exception.Message -ForegroundColor Red
    try {
        New-Item -ItemType Directory -Force (Join-Path $root 'Logs') | Out-Null
        $_ | Out-String | Add-Content -LiteralPath (Join-Path $root 'Logs\errors.txt') -Encoding UTF8
    } catch { }
} finally {
    if ($appProcess -and !$appProcess.HasExited) {
        Write-Host 'Сначала закройте окно FitClub. Ожидаю завершения...'
        $appProcess.WaitForExit()
    }
    if ($attached -and $connection -and $connection.State -eq 'Open') {
        try {
            Query "EXEC master.dbo.sp_detach_db @dbname=N'$database'" | Out-Null
            $attached = $false
        } catch { $failed = $true; Write-Host "Не удалось отсоединить базу: $($_.Exception.Message)" -ForegroundColor Red }
    }
    if ($connection) { $connection.Dispose() }
    if ($started -and !$attached) {
        & $localdb stop $instance | Out-Null
        if ($LASTEXITCODE -ne 0) { $failed = $true }
    }
    if ($lockFile) { $lockFile.Dispose() }
    if ($mutexHeld) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}
if ($failed) { Write-Host 'Возникла ошибка. Не отключайте диск, пока FitClub работает.'; exit 1 }
Write-Host 'FitClub закрыт. Теперь можно безопасно извлечь диск средствами Windows.' -ForegroundColor Green
exit 0
