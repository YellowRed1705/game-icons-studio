[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][string]$Version,
    [int]$ParentProcessId = 0,
    [string]$TempRoot = '',
    [string]$LegacyDataRoot = ''
)

$ErrorActionPreference = 'Stop'
$Root = [System.IO.Path]::GetFullPath($Root)
$Stage = [System.IO.Path]::GetFullPath($Stage)
if (-not [string]::IsNullOrWhiteSpace($LegacyDataRoot)) { $LegacyDataRoot = [System.IO.Path]::GetFullPath($LegacyDataRoot) }
$updateMigrationModule = Join-Path $PSScriptRoot 'SelfUpdate.ps1'
if (-not (Test-Path -LiteralPath $updateMigrationModule -PathType Leaf)) {
    throw "The self-update migration module is missing: $updateMigrationModule"
}
. $updateMigrationModule
if ($Version -notmatch '^\d+\.\d+
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Application root does not exist: $Root" }
if (-not (Test-Path -LiteralPath $Stage -PathType Container)) { throw "Update staging folder does not exist: $Stage" }

$logDirectory = Join-Path $Root 'data\Logs'
try { New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null } catch { }
$logPath = Join-Path $logDirectory 'SelfUpdate.log'
function Write-UpdateLog {
    param([string]$Message,[string]$Level='INFO')
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] [' + $Level + '] ' + $Message
    try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
}

try {
    Write-UpdateLog "Installer started for v$Version. Waiting for main process $ParentProcessId to exit."
    if ($ParentProcessId -gt 0 -and $ParentProcessId -ne $PID) {
        $deadline = (Get-Date).AddMinutes(3)
        while ((Get-Date) -lt $deadline) {
            $parent = Get-Process -Id $ParentProcessId -ErrorAction SilentlyContinue
            if ($null -eq $parent) { break }
            Start-Sleep -Milliseconds 350
        }
        if (Get-Process -Id $ParentProcessId -ErrorAction SilentlyContinue) {
            throw 'Game Icons Studio did not close in time. No application files were changed.'
        }
    }

    $canonicalDataRoot = Join-Path $Root 'data'
    if (-not [string]::IsNullOrWhiteSpace($LegacyDataRoot)) {
        try {
            $migrationResult = Merge-GisLegacyUserData -LegacyDataRoot $LegacyDataRoot -DestinationDataRoot $canonicalDataRoot
            if (-not [bool]$migrationResult.Skipped) {
                Write-UpdateLog "Merged nested v6.57 user data into the canonical data folder. Copied files=$($migrationResult.CopiedFiles); updated settings=$($migrationResult.UpdatedSettings); source='$($migrationResult.Source)'."
            }
        } catch {
            throw "User-data migration failed before runtime files were changed. Original data remains in '$LegacyDataRoot'. $($_.Exception.Message)"
        }
    }

    $allowedFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -ErrorAction Stop)) {
        $relative = $file.FullName.Substring($Stage.Length).TrimStart([System.IO.Path]::DirectorySeparatorChar,[System.IO.Path]::AltDirectorySeparatorChar).Replace('\','/')
        if ($relative.StartsWith('/') -or $relative -match '(^|/)\.\.(/|$)' -or $relative -match '^[a-zA-Z]:') {
            throw "Unsafe path in staged update: $relative"
        }
        $allowed = $relative -match '^Game Icons Studio\.bat$' -or
            $relative -match '^data/Create-Shortcut\.ps1$' -or
            $relative -match '^data/Assets/(app\.ico|brand\.png)$' -or
            $relative -match '^data/src/[A-Za-z0-9_.-]+\.ps1$' -or
            $relative -match '^CHANGELOG-v\d+\.\d+\.md$' -or
            $relative -match '^UPGRADE-INSTRUCTIONS-v\d+\.\d+\.txt$'
        if (-not $allowed) { throw "Unexpected staged update file: $relative" }
        $allowedFiles.Add([PSCustomObject]@{ Relative = $relative; Source = $file.FullName })
    }
    if ($allowedFiles.Count -lt 5) { throw 'The staged update does not contain the required runtime files.' }

    $backupFolder = Join-Path (Join-Path $Root 'data') ('UpdateBackups\v' + $Version + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backupFolder -Force | Out-Null
    $operations = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $allowedFiles) {
        $destination = Join-Path $Root ($entry.Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        $parent = Split-Path -Parent $destination
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
        $existed = Test-Path -LiteralPath $destination -PathType Leaf
        $backup = ''
        if ($existed) {
            $backup = Join-Path $backupFolder ($entry.Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
            New-Item -ItemType Directory -Path (Split-Path -Parent $backup) -Force | Out-Null
            Copy-Item -LiteralPath $destination -Destination $backup -Force -ErrorAction Stop
        }
        $operations.Add([PSCustomObject]@{
            Destination = $destination
            Source = $entry.Source
            Backup = $backup
            Existed = [bool]$existed
            Relative = $entry.Relative
            Applied = $false
        })
    }

    try {
        foreach ($operation in $operations) {
            Copy-Item -LiteralPath $operation.Source -Destination $operation.Destination -Force -ErrorAction Stop
            $operation.Applied = $true
            Write-UpdateLog "Updated $($operation.Relative)"
        }
    } catch {
        $installError = $_.Exception.Message
        Write-UpdateLog "Update copy failed; rolling back: $installError" 'ERROR'
        $appliedOperations = @($operations | Where-Object { $_.Applied })
        for ($rollbackIndex = $appliedOperations.Count - 1; $rollbackIndex -ge 0; $rollbackIndex--) {
            $operation = $appliedOperations[$rollbackIndex]
            try {
                if ($operation.Existed -and (Test-Path -LiteralPath $operation.Backup -PathType Leaf)) {
                    Copy-Item -LiteralPath $operation.Backup -Destination $operation.Destination -Force -ErrorAction Stop
                } elseif (Test-Path -LiteralPath $operation.Destination -PathType Leaf) {
                    Remove-Item -LiteralPath $operation.Destination -Force -ErrorAction Stop
                }
            } catch {
                Write-UpdateLog "Rollback failed for $($operation.Relative): $($_.Exception.Message)" 'ERROR'
            }
        }
        throw "Update failed and rollback was attempted: $installError"
    }

    Write-UpdateLog "Game Icons Studio v$Version was installed successfully."
    $launcher = Join-Path $Root 'Game Icons Studio.bat'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) { throw "The new launcher is missing: $launcher" }
    Start-Sleep -Milliseconds 800
    $commandProcessor = Join-Path $env:SystemRoot 'System32\cmd.exe'
    if (-not (Test-Path -LiteralPath $commandProcessor -PathType Leaf)) { throw 'Windows command processor was not found to restart the application.' }
    Start-Process -FilePath $commandProcessor -ArgumentList ('/d /c ""' + $launcher + '""') -WorkingDirectory $Root -ErrorAction Stop
    Write-UpdateLog 'Restarted the application.'
} catch {
    Write-UpdateLog $_.Exception.Message 'ERROR'
    try {
        Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
        $message = 'Game Icons Studio could not complete the update.' + [Environment]::NewLine + [Environment]::NewLine + $_.Exception.Message + [Environment]::NewLine + [Environment]::NewLine + 'Details: ' + $logPath
        [System.Windows.MessageBox]::Show(
            $message,
            'Game Icons Studio Update',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Error
        ) | Out-Null
    } catch { }
    exit 1
} finally {
    if (-not [string]::IsNullOrWhiteSpace($TempRoot) -and (Test-Path -LiteralPath $TempRoot -PathType Container)) {
        Start-Sleep -Seconds 2
        try { Remove-Item -LiteralPath $TempRoot -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
) { throw "Invalid update version: $Version" }
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Application root does not exist: $Root" }
if (-not (Test-Path -LiteralPath $Stage -PathType Container)) { throw "Update staging folder does not exist: $Stage" }

$logDirectory = Join-Path $Root 'Logs'
try { New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null } catch { }
$logPath = Join-Path $logDirectory 'SelfUpdate.log'
function Write-UpdateLog {
    param([string]$Message,[string]$Level='INFO')
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] [' + $Level + '] ' + $Message
    try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
}

try {
    Write-UpdateLog "Installer started for v$Version. Waiting for main process $ParentProcessId to exit."
    if ($ParentProcessId -gt 0 -and $ParentProcessId -ne $PID) {
        $deadline = (Get-Date).AddMinutes(3)
        while ((Get-Date) -lt $deadline) {
            $parent = Get-Process -Id $ParentProcessId -ErrorAction SilentlyContinue
            if ($null -eq $parent) { break }
            Start-Sleep -Milliseconds 350
        }
        if (Get-Process -Id $ParentProcessId -ErrorAction SilentlyContinue) {
            throw 'Game Icons Studio did not close in time. No application files were changed.'
        }
    }

    $allowedFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -ErrorAction Stop)) {
        $relative = $file.FullName.Substring($Stage.Length).TrimStart([System.IO.Path]::DirectorySeparatorChar,[System.IO.Path]::AltDirectorySeparatorChar).Replace('\','/')
        if ($relative.StartsWith('/') -or $relative -match '(^|/)\.\.(/|$)' -or $relative -match '^[a-zA-Z]:') {
            throw "Unsafe path in staged update: $relative"
        }
        $allowed = $relative -match '^Game Icons Studio\.bat$' -or
            $relative -match '^data/Create-Shortcut\.ps1$' -or
            $relative -match '^data/Assets/(app\.ico|brand\.png)$' -or
            $relative -match '^data/src/[A-Za-z0-9_.-]+\.ps1$' -or
            $relative -match '^CHANGELOG-v\d+\.\d+\.md$' -or
            $relative -match '^UPGRADE-INSTRUCTIONS-v\d+\.\d+\.txt$'
        if (-not $allowed) { throw "Unexpected staged update file: $relative" }
        $allowedFiles.Add([PSCustomObject]@{ Relative = $relative; Source = $file.FullName })
    }
    if ($allowedFiles.Count -lt 5) { throw 'The staged update does not contain the required runtime files.' }

    $backupFolder = Join-Path $Root ('UpdateBackups\v' + $Version + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backupFolder -Force | Out-Null
    $operations = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $allowedFiles) {
        $destination = Join-Path $Root ($entry.Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        $parent = Split-Path -Parent $destination
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
        $existed = Test-Path -LiteralPath $destination -PathType Leaf
        $backup = ''
        if ($existed) {
            $backup = Join-Path $backupFolder ($entry.Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
            New-Item -ItemType Directory -Path (Split-Path -Parent $backup) -Force | Out-Null
            Copy-Item -LiteralPath $destination -Destination $backup -Force -ErrorAction Stop
        }
        $operations.Add([PSCustomObject]@{
            Destination = $destination
            Source = $entry.Source
            Backup = $backup
            Existed = [bool]$existed
            Relative = $entry.Relative
            Applied = $false
        })
    }

    try {
        foreach ($operation in $operations) {
            Copy-Item -LiteralPath $operation.Source -Destination $operation.Destination -Force -ErrorAction Stop
            $operation.Applied = $true
            Write-UpdateLog "Updated $($operation.Relative)"
        }
    } catch {
        $installError = $_.Exception.Message
        Write-UpdateLog "Update copy failed; rolling back: $installError" 'ERROR'
        $appliedOperations = @($operations | Where-Object { $_.Applied })
        for ($rollbackIndex = $appliedOperations.Count - 1; $rollbackIndex -ge 0; $rollbackIndex--) {
            $operation = $appliedOperations[$rollbackIndex]
            try {
                if ($operation.Existed -and (Test-Path -LiteralPath $operation.Backup -PathType Leaf)) {
                    Copy-Item -LiteralPath $operation.Backup -Destination $operation.Destination -Force -ErrorAction Stop
                } elseif (Test-Path -LiteralPath $operation.Destination -PathType Leaf) {
                    Remove-Item -LiteralPath $operation.Destination -Force -ErrorAction Stop
                }
            } catch {
                Write-UpdateLog "Rollback failed for $($operation.Relative): $($_.Exception.Message)" 'ERROR'
            }
        }
        throw "Update failed and rollback was attempted: $installError"
    }

    Write-UpdateLog "Game Icons Studio v$Version was installed successfully."
    $launcher = Join-Path $Root 'Game Icons Studio.bat'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf)) { throw "The new launcher is missing: $launcher" }
    Start-Sleep -Milliseconds 800
    $commandProcessor = Join-Path $env:SystemRoot 'System32\cmd.exe'
    if (-not (Test-Path -LiteralPath $commandProcessor -PathType Leaf)) { throw 'Windows command processor was not found to restart the application.' }
    Start-Process -FilePath $commandProcessor -ArgumentList ('/d /c ""' + $launcher + '""') -WorkingDirectory $Root -ErrorAction Stop
    Write-UpdateLog 'Restarted the application.'
} catch {
    Write-UpdateLog $_.Exception.Message 'ERROR'
    try {
        Add-Type -AssemblyName PresentationFramework -ErrorAction SilentlyContinue
        $message = 'Game Icons Studio could not complete the update.' + [Environment]::NewLine + [Environment]::NewLine + $_.Exception.Message + [Environment]::NewLine + [Environment]::NewLine + 'Details: ' + $logPath
        [System.Windows.MessageBox]::Show(
            $message,
            'Game Icons Studio Update',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Error
        ) | Out-Null
    } catch { }
    exit 1
} finally {
    if (-not [string]::IsNullOrWhiteSpace($TempRoot) -and (Test-Path -LiteralPath $TempRoot -PathType Container)) {
        Start-Sleep -Seconds 2
        try { Remove-Item -LiteralPath $TempRoot -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
