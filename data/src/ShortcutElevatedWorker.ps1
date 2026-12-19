[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PayloadPath,
    [Parameter(Mandatory)][string]$ResultPath
)
$ErrorActionPreference = 'Stop'
$results = New-Object 'System.Collections.Generic.List[object]'
$startupError = $null
try {
    . (Join-Path $PSScriptRoot 'NativeShellLinks.ps1')
    . (Join-Path $PSScriptRoot 'ShortcutTools.ps1')
    . (Join-Path $PSScriptRoot 'ShortcutFormats.ps1')
    if (-not (Test-Path -LiteralPath $PayloadPath -PathType Leaf)) { throw "Elevated operation payload not found: $PayloadPath" }
    $payloadText = [System.IO.File]::ReadAllText($PayloadPath,[System.Text.Encoding]::UTF8)
    $decodedOperations = ConvertFrom-Json -InputObject $payloadText
    $operations = @($decodedOperations)

    # Some PowerShell ConvertTo-Json call sites wrap an already-materialized
    # array one extra time. Normalize both nested arrays and the object form
    # whose per-operation fields have been serialized as parallel arrays.
    if ($operations.Count -eq 1 -and $operations[0] -is [System.Array]) {
        $operations = @($operations[0])
    } elseif ($operations.Count -eq 1 -and $operations[0].Path -is [System.Array]) {
        $source = $operations[0]
        $operationCount = @($source.Path).Count
        $normalized = New-Object 'System.Collections.Generic.List[object]'
        for ($index = 0; $index -lt $operationCount; $index++) {
            $item = [ordered]@{}
            foreach ($property in $source.PSObject.Properties) {
                $value = $property.Value
                $item[$property.Name] = if ($value -is [System.Array]) { $value[$index] } else { $value }
            }
            $normalized.Add([PSCustomObject]$item)
        }
        $operations = @($normalized.ToArray())
    }    foreach ($operation in $operations) {
        $path = [string]$operation.Path
        $success = $false
        $errorText = ''
        try {
            switch ([string]$operation.Action) {
                'UpdateLink' {
                    if ([System.IO.Path]::GetExtension($path) -ine '.lnk') { throw "UpdateLink requires a .lnk file: $path" }
                    $null = Set-NativeShellLinkIcon -Path $path -IconPath ([string]$operation.IcoPath) -IconIndex 0
                    $success = $true
                }
                'CreateLink' {
                    if ([System.IO.Path]::GetExtension($path) -ine '.lnk') { throw "CreateLink requires a .lnk destination: $path" }
                    if (Test-Path -LiteralPath $path -PathType Leaf) {
                        $existing = Get-NativeShellLinkInfo -Path $path
                        if ([string]$existing.Target -ne [string]$operation.TargetPath -or
                            [string]$existing.Arguments -ne [string]$operation.Arguments -or
                            [string]$existing.WorkingDirectory -ne [string]$operation.WorkingDirectory) {
                            throw "Refusing to overwrite an unrelated existing shortcut: $path"
                        }
                        $null = Set-NativeShellLinkIcon -Path $path -IconPath ([string]$operation.IcoPath) -IconIndex 0
                    } else {
                        $null = New-NativeShellLink -ShortcutPath $path -Target ([string]$operation.TargetPath) -Arguments ([string]$operation.Arguments) -WorkingDirectory ([string]$operation.WorkingDirectory) -IconPath ([string]$operation.IcoPath) -IconIndex 0
                    }
                    $success = $true
                }
                'RestoreLink' {
                    if ([System.IO.Path]::GetExtension($path) -ine '.lnk') { throw "RestoreLink requires a .lnk file: $path" }
                    $iconLocation = [string]$operation.IconLocation
                    $iconPath = Get-ShortcutIconPathFromLocation -IconLocation $iconLocation
                    $iconIndex = 0
                    if ($iconLocation -match ',\s*(-?\d+)\s*$') { $iconIndex = [int]$matches[1] }
                    $null = Set-NativeShellLinkIcon -Path $path -IconPath $iconPath -IconIndex $iconIndex
                    $success = $true
                }
                'UrlIcon' {
                    if ([System.IO.Path]::GetExtension($path) -notin @('.url','.website')) { throw "UrlIcon requires an Internet Shortcut: $path" }
                    $null = Set-InternetShortcutIconFile -Path $path -IcoPath ([string]$operation.IcoPath)
                    $success = $true
                }
                default { throw "Unsupported elevated shortcut action: $($operation.Action)" }
            }
        } catch {
            $errorText = $_.Exception.GetType().FullName + ': ' + $_.Exception.Message
        }
        $results.Add([PSCustomObject]@{ Path=$path; Action=[string]$operation.Action; Success=[bool]$success; Error=$errorText })
    }
} catch {
    $startupError = $_.Exception.GetType().FullName + ': ' + $_.Exception.Message
    $results.Add([PSCustomObject]@{ Path=''; Action='WorkerStartup'; Success=$false; Error=$startupError })
}
try {
    $resultJson = ConvertTo-Json -InputObject @($results.ToArray()) -Depth 7 -Compress
    [System.IO.File]::WriteAllText($ResultPath,$resultJson,(New-Object System.Text.UTF8Encoding($false)))
} catch {
    Write-Error ("Could not write elevated shortcut results: " + $_.Exception.Message)
    exit 2
}
if ($startupError) { exit 1 }
exit 0
