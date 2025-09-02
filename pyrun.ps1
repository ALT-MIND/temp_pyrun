param(
    [string]$ScriptPath
)

# ----------------- Конфіг -----------------
$PythonVersion = '3.11.4'
$PythonZipName = "python-$PythonVersion-embed-amd64.zip"
$PythonUrl = "https://www.python.org/ftp/python/$PythonVersion/$PythonZipName"
$CacheDir = Join-Path $env:TEMP 'py_embed_cache'
$PropagateExitCode = $false
# ------------------------------------------

# Примусити TLS1.2 для старих PowerShell
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

# Підготувати кеш каталог
if (-not (Test-Path $CacheDir)) {
    New-Item -ItemType Directory -Path $CacheDir | Out-Null
}
$PythonZipPath = Join-Path $CacheDir $PythonZipName

# Завантажити архів тільки якщо його нема в кеші
if (-not (Test-Path $PythonZipPath)) {
    Write-Host "Downloading $PythonZipName to cache..."
    try {
        Invoke-WebRequest -Uri $PythonUrl -OutFile $PythonZipPath -ErrorAction Stop
    } catch {
        Write-Error ("Failed to download {0} : {1}" -f $PythonUrl, $_.Exception.Message)
        exit 2
    }
} else {
    Write-Host ("Using cached archive: {0}" -f $PythonZipPath)
}

# Створити тимчасову робочу директорію
$TempDir = Join-Path $env:TEMP ("py_embed_" + [guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $TempDir | Out-Null

try {
    # Розпакувати архів
    try {
        Expand-Archive -Path $PythonZipPath -DestinationPath $TempDir -Force -ErrorAction Stop
    } catch {
        Write-Error ("Failed to extract {0} : {1}" -f $PythonZipPath, $_.Exception.Message)
        throw
    }

    $PythonExe = Join-Path $TempDir 'python.exe'
    if (-not (Test-Path $PythonExe)) {
        Write-Error ("python.exe not found after extraction in {0}" -f $TempDir)
        throw "No python.exe"
    }

    # Визначити "root" скрипта (куди відносні шляхи будуть прив'язані)
    $ScriptRoot = $PSScriptRoot
    if ([string]::IsNullOrEmpty($ScriptRoot)) {
        if ($PSCommandPath) {
            $ScriptRoot = Split-Path -Path $PSCommandPath -Parent
        } elseif ($MyInvocation -and $MyInvocation.MyCommand.Path) {
            $ScriptRoot = Split-Path -Path $MyInvocation.MyCommand.Path -Parent
        } else {
            $ScriptRoot = (Get-Location).Path
        }
    }

    # Отримати кандидат на виконання: параметр -> $args[0] -> interactive prompt
    $Candidate = $ScriptPath
    if (-not $Candidate -and $args.Count -ge 1 -and -not [string]::IsNullOrWhiteSpace($args[0])) {
        $Candidate = $args[0]
    }

    do {
        if (-not $Candidate) {
            Write-Host ''
            Write-Host 'Enter path to the Python script (.py).'
            Write-Host (" - absolute, or relative to script location: {0}" -f $ScriptRoot)
            $Candidate = Read-Host 'Path to .py (or Ctrl+C to cancel)'
        }

        if ([string]::IsNullOrWhiteSpace($Candidate)) {
            Write-Host 'Empty input. Try again.'
            $Candidate = $null
            continue
        }

        # Розгорнути змінні середовища та ~
        $Candidate = [Environment]::ExpandEnvironmentVariables($Candidate)
        if ($Candidate -like '~*') { $Candidate = $Candidate -replace '^~', $HOME }

        # Якщо шлях відносний — зробити абсолютним відносно $ScriptRoot
        if (-not [System.IO.Path]::IsPathRooted($Candidate)) {
            $Candidate = Join-Path -Path $ScriptRoot -ChildPath $Candidate
        }

        # Спробувати розв'язати шлях (на випадок ../ тощо)
        try {
            $Resolved = (Resolve-Path -LiteralPath $Candidate -ErrorAction Stop).ProviderPath
        } catch {
            Write-Host ("File not found: {0}" -f $Candidate)
            $Candidate = $null
            continue
        }

        if (-not (Test-Path $Resolved -PathType Leaf)) {
            Write-Host ("Not a file: {0}" -f $Resolved)
            $Candidate = $null
            continue
        }

        if ([System.IO.Path]::GetExtension($Resolved).ToLower() -ne '.py') {
            Write-Host 'File extension is not .py — only Python scripts are allowed.'
            $Candidate = $null
            continue
        }

        $ScriptToRun = $Resolved
        break
    } while ($true)

    Write-Host ("Running: {0} ""{1}""" -f $PythonExe, $ScriptToRun)

    # Запуск та очікування завершення
    $proc = Start-Process -FilePath $PythonExe -ArgumentList @($ScriptToRun) -Wait -PassThru
    $exitCode = $null
    try { $exitCode = $proc.ExitCode } catch { $exitCode = $LASTEXITCODE }

    Write-Host ("Python exited with code: {0}" -f $exitCode)

    if ($PropagateExitCode) { exit $exitCode } else { return }

} finally {
    # Гарантоване очищення тимчасової розпакованої папки (zip у кеші лишається)
    if (Test-Path $TempDir) {
        try {
            Remove-Item -Recurse -Force $TempDir
        } catch {
            Write-Warning ("Failed to remove temp dir {0} : {1}" -f $TempDir, $_.Exception.Message)
        }
    }
}
