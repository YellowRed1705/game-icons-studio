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
if (-not [string]::IsNullOrWhiteSpace($LegacyDataRoot)) {
    $LegacyDataRoot = [System.IO.Path]::GetFullPath($LegacyDataRoot)
}

$updateMigrationModule = Join-Path $PSScriptRoot 'SelfUpdate.ps1'
if (-not (Test-Path -LiteralPath $updateMigrationModule -PathType Leaf)) {
    throw "The self-update migration module is missing: $updateMigrationModule"
}
. $updateMigrationModule
if ($Version -notmatch '^\d+\.\d+$') { throw "Invalid update version: $Version" }
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { throw "Application root does not exist: $Root" }
if (-not (Test-Path -LiteralPath $Stage -PathType Container)) { throw "Update staging folder does not exist: $Stage" }

$canonicalDataRoot = Join-Path $Root 'data'
$rootLauncher = Join-Path $Root 'Game Icons Studio.bat'
$rootMain = Join-Path $canonicalDataRoot 'src\Main.ps1'
if (-not (Test-Path -LiteralPath $rootLauncher -PathType Leaf) -or
    -not (Test-Path -LiteralPath $rootMain -PathType Leaf)) {
    throw "Refusing to update an incomplete or non-canonical installation. Expected launcher and data\src\Main.ps1 under '$Root'."
}

$logDirectory = Join-Path $canonicalDataRoot 'Logs'
try { New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null } catch { }
$logPath = Join-Path $logDirectory 'SelfUpdate.log'
function Write-UpdateLog {
    param([string]$Message,[string]$Level='INFO')
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] [' + $Level + '] ' + $Message
    try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
}

function Get-GisFileVersionFromMain {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Main.ps1 is missing: $Path"
    }
    $content = [System.IO.File]::ReadAllText($Path)
    $match = [regex]::Match($content, '(?m)^\s*\$script:GisVersion\s*=\s*[''"](?<version>\d+\.\d+)[''"]')
    if (-not $match.Success) { throw "Could not read Main.ps1 version: $Path" }
    return $match.Groups['version'].Value
}

function Test-GisPathWithin {
    param(
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Candidate,
        [switch]$AllowEqual
    )
    $parentFull = [System.IO.Path]::GetFullPath($Parent).TrimEnd('\','/')
    $candidateFull = [System.IO.Path]::GetFullPath($Candidate).TrimEnd('\','/')
    if ($AllowEqual -and [string]::Equals($parentFull,$candidateFull,[System.StringComparison]::OrdinalIgnoreCase)) {
        return $true
    }
    $prefix = $parentFull + [System.IO.Path]::DirectorySeparatorChar
    return $candidateFull.StartsWith($prefix,[System.StringComparison]::OrdinalIgnoreCase)
}

function Get-GisProcessForMain {
    param([Parameter(Mandatory)][string]$MainPath)
    $expected = [System.IO.Path]::GetFullPath($MainPath)
    try {
        $processes = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
    } catch {
        try { $processes = @(Get-WmiObject -Class Win32_Process -ErrorAction Stop) }
        catch { return $null }
    }
    foreach ($process in $processes) {
        if ([string]$process.Name -notmatch '^(pwsh|powershell)\.exe$') { continue }
        $commandLine = [string]$process.CommandLine
        if (-not [string]::IsNullOrWhiteSpace($commandLine) -and
            $commandLine.IndexOf($expected,[System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $process
        }
    }
    return $null
}

function Start-GisUpdatedApplication {
    param(
        [Parameter(Mandatory)][string]$Launcher,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string]$ExpectedMain
    )
    $commandProcessor = Join-Path $env:SystemRoot 'System32\cmd.exe'
    if (-not (Test-Path -LiteralPath $commandProcessor -PathType Leaf)) {
        throw 'Windows command processor was not found to restart the application.'
    }
    $launchArguments = '/d /c ""' + $Launcher + '""'
    Start-Process -FilePath $commandProcessor -ArgumentList $launchArguments -WorkingDirectory $WorkingDirectory -ErrorAction Stop | Out-Null

    $deadline = (Get-Date).AddSeconds(25)
    do {
        $process = Get-GisProcessForMain -MainPath $ExpectedMain
        if ($null -ne $process) { return $process }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)

    throw "Launch verification failed: no PowerShell process started from '$ExpectedMain'."
}

function Restore-GisOperations {
    param([Parameter(Mandatory)][System.Collections.Generic.List[object]]$Operations)
    $failures = New-Object 'System.Collections.Generic.List[string]'
    $applied = @($Operations | Where-Object { $_.Applied })
    for ($index = $applied.Count - 1; $index -ge 0; $index--) {
        $operation = $applied[$index]
        try {
            if ($operation.Existed -and (Test-Path -LiteralPath $operation.Backup -PathType Leaf)) {
                Copy-Item -LiteralPath $operation.Backup -Destination $operation.Destination -Force -ErrorAction Stop
                $restoredHash = (Get-FileHash -LiteralPath $operation.Destination -Algorithm SHA256).Hash
                $backupHash = (Get-FileHash -LiteralPath $operation.Backup -Algorithm SHA256).Hash
                if ($restoredHash -ne $backupHash) { throw 'Restored file hash does not match its backup.' }
            } elseif (Test-Path -LiteralPath $operation.Destination -PathType Leaf) {
                Remove-Item -LiteralPath $operation.Destination -Force -ErrorAction Stop
            }
            Write-UpdateLog "Rollback restored $($operation.Relative)."
        } catch {
            $failures.Add("$($operation.Relative): $($_.Exception.Message)")
            Write-UpdateLog "Rollback failed for $($operation.Relative): $($_.Exception.Message)" 'ERROR'
        }
    }
    return $failures.ToArray()
}

try {
    Write-UpdateLog "Installer started. Target=v$Version; root='$Root'; stage='$Stage'; parent=$ParentProcessId."
    $previousVersion = Get-GisFileVersionFromMain -Path $rootMain
    Write-UpdateLog "Current installed version is v$previousVersion."

    if (-not [string]::IsNullOrWhiteSpace($LegacyDataRoot)) {
        if (-not (Test-GisPathWithin -Parent $canonicalDataRoot -Candidate $LegacyDataRoot -AllowEqual)) {
            throw "Legacy data path is outside the canonical data directory. Refusing migration: '$LegacyDataRoot'."
        }
    }

    $requiredStageFiles = @(
        'Game Icons Studio.bat',
        'data\src\Main.ps1',
        'data\src\SelfUpdate.ps1',
        'data\src\GisUpdateInstaller.ps1',
        'data\src\Logger.ps1'
    )
    foreach ($relative in $requiredStageFiles) {
        $requiredPath = Join-Path $Stage $relative
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw "Update package is incomplete. Required file is missing: $relative"
        }
    }
    $stagedVersion = Get-GisFileVersionFromMain -Path (Join-Path $Stage 'data\src\Main.ps1')
    if ($stagedVersion -ne $Version) {
        throw "Package version mismatch. Requested v$Version but staged Main.ps1 reports v$stagedVersion."
    }

    if ($ParentProcessId -gt 0 -and $ParentProcessId -ne $PID) {
        Write-UpdateLog "Waiting for application process $ParentProcessId to exit."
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

    if (-not [string]::IsNullOrWhiteSpace($LegacyDataRoot)) {
        try {
            $migrationResult = Merge-GisLegacyUserData -LegacyDataRoot $LegacyDataRoot -DestinationDataRoot $canonicalDataRoot
            if (-not [bool]$migrationResult.Skipped) {
                Write-UpdateLog "Merged legacy user data. Copied files=$($migrationResult.CopiedFiles); updated settings=$($migrationResult.UpdatedSettings); source='$($migrationResult.Source)'."
            }
        } catch {
            throw "User-data migration failed before runtime files were changed. Original data remains in '$LegacyDataRoot'. $($_.Exception.Message)"
        }
    }

    $allowedFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($file in @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -ErrorAction Stop)) {
        $relative = $file.FullName.Substring($Stage.Length).TrimStart([System.IO.Path]::DirectorySeparatorChar,[System.IO.Path]::AltDirectorySeparatorChar).Replace('\','/')
        if ($relative.StartsWith('/') -or $relative -match '(^|/)\.\.(/|$)' -or $relative -match '^[a-zA-Z]:') {
            throw "Unsafe staged path: $relative"
        }
        $allowed = $relative -match '^Game Icons Studio\.bat$' -or
            $relative -match '^data/Create-Shortcut\.ps1$' -or
            $relative -match '^data/Assets/(app\.ico|brand\.png)$' -or
            $relative -match '^data/src/[A-Za-z0-9_.-]+\.ps1$' -or
            $relative -match '^CHANGELOG-v\d+\.\d+\.md$' -or
            $relative -match '^UPGRADE-INSTRUCTIONS-v\d+\.\d+\.txt$'
        if (-not $allowed) { throw "Unexpected staged path: $relative" }
        $allowedFiles.Add([PSCustomObject]@{
            Relative = $relative
            Source = $file.FullName
        })
    }

    $relativeNames = @($allowedFiles | ForEach-Object { $_.Relative })
    foreach ($required in @('Game Icons Studio.bat','data/src/Main.ps1','data/src/SelfUpdate.ps1','data/src/GisUpdateInstaller.ps1','data/src/Logger.ps1')) {
        if ($relativeNames -notcontains $required) { throw "The update archive is missing required payload '$required'." }
    }

    $backupFolder = Join-Path $canonicalDataRoot ('UpdateBackups\v' + $Version + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $backupFolder -Force | Out-Null
    Write-UpdateLog "Runtime backup directory: '$backupFolder'."

    $operations = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $allowedFiles) {
        $destination = Join-Path $Root ($entry.Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        $parent = Split-Path -Parent $destination
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
        $existed = Test-Path -LiteralPath $destination -PathType Leaf
        $backupPath = ''
        if ($existed) {
            $backupPath = Join-Path $backupFolder ($entry.Relative -replace '/', [System.IO.Path]::DirectorySeparatorChar)
            New-Item -ItemType Directory -Path (Split-Path -Parent $backupPath) -Force | Out-Null
            Copy-Item -LiteralPath $destination -Destination $backupPath -Force -ErrorAction Stop
        }
        $operations.Add([PSCustomObject]@{
            Destination = $destination
            Source = $entry.Source
            Backup = $backupPath
            Existed = [bool]$existed
            Relative = $entry.Relative
            Applied = $false
        })
    }

    try {
        foreach ($operation in $operations) {
            $operation.Applied = $true
            Copy-Item -LiteralPath $operation.Source -Destination $operation.Destination -Force -ErrorAction Stop
            $sourceHash = (Get-FileHash -LiteralPath $operation.Source -Algorithm SHA256).Hash
            $destinationHash = (Get-FileHash -LiteralPath $operation.Destination -Algorithm SHA256).Hash
            if ($sourceHash -ne $destinationHash) {
                throw "SHA256 verification failed after installing $($operation.Relative)."
            }
            Write-UpdateLog "Installed and hash-verified $($operation.Relative)."
        }

        $installedVersion = Get-GisFileVersionFromMain -Path $rootMain
        if ($installedVersion -ne $Version) {
            throw "Installation verification failed. Expected v$Version; installed Main.ps1 reports v$installedVersion."
        }

        $installedUpdater = Join-Path $canonicalDataRoot 'src\SelfUpdate.ps1'
        $installedInstaller = Join-Path $canonicalDataRoot 'src\GisUpdateInstaller.ps1'
        $updaterText = [System.IO.File]::ReadAllText($installedUpdater)
        $installerText = [System.IO.File]::ReadAllText($installedInstaller)
        foreach ($requiredToken in @('function Start-GisSelfUpdate','function Get-GisVersionFromMainFile','function Resolve-GisInstallationRoot')) {
            if (-not $updaterText.Contains($requiredToken)) {
                throw "Self-updater verification failed. Missing '$requiredToken'."
            }
        }
        foreach ($requiredToken in @('function Get-GisProcessForMain','function Start-GisUpdatedApplication','function Restore-GisOperations','Get-FileHash')) {
            if (-not $installerText.Contains($requiredToken)) {
                throw "Installer verification failed. Missing '$requiredToken'."
            }
        }
        Write-UpdateLog "Installation verification passed for v$Version. Runtime files=$($operations.Count)."
    } catch {
        $installError = $_.Exception.Message
        Write-UpdateLog "Install or verification failed; rolling back: $installError" 'ERROR'
        $rollbackFailures = @(Restore-GisOperations -Operations $operations)
        if ($rollbackFailures.Count -gt 0) {
            throw "Update failed: $installError Rollback also reported: $($rollbackFailures -join '; ')"
        }
        try {
            $rollbackProcess = Start-GisUpdatedApplication -Launcher $rootLauncher -WorkingDirectory $Root -ExpectedMain $rootMain
            Write-UpdateLog "Previous v$previousVersion runtime restored and relaunched. Process=$($rollbackProcess.ProcessId)."
        } catch {
            Write-UpdateLog "Previous runtime was restored but automatic restart failed: $($_.Exception.Message)" 'ERROR'
        }
        throw "Update failed and the previous runtime was restored: $installError"
    }

    $expectedMain = Join-Path $canonicalDataRoot 'src\Main.ps1'
    try {
        $startedProcess = Start-GisUpdatedApplication -Launcher $rootLauncher -WorkingDirectory $Root -ExpectedMain $expectedMain
        Write-UpdateLog "Launch verification passed. Process=$($startedProcess.ProcessId); Main.ps1='$expectedMain'."
        Write-UpdateLog "Game Icons Studio v$Version was installed, verified and restarted successfully."
    } catch {
        $launchError = $_.Exception.Message
        Write-UpdateLog "Updated application launch failed; restoring previous version $previousVersion. Error: $launchError" 'ERROR'
        $rollbackFailures = @(Restore-GisOperations -Operations $operations)
        if ($rollbackFailures.Count -gt 0) {
            throw "Updated files were installed but launch verification failed: $launchError Rollback also reported: $($rollbackFailures -join '; ')"
        }
        try {
            $rollbackProcess = Start-GisUpdatedApplication -Launcher $rootLauncher -WorkingDirectory $Root -ExpectedMain $rootMain
            Write-UpdateLog "Previous v$previousVersion launcher restarted after rollback. Process=$($rollbackProcess.ProcessId)."
        } catch {
            Write-UpdateLog "Could not restart the restored application: $($_.Exception.Message)" 'ERROR'
        }
        throw "The updated application did not start. The previous v$previousVersion files were restored. $launchError"
    }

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
