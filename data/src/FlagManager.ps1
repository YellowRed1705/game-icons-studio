# Flag badge manager: non-destructive flag overlays for existing game shortcuts.

function Get-FlagBadgeStatePath {
    param([Parameter(Mandatory)][string]$Root)
    return Join-Path $Root 'flag-badges.json'
}

function Get-FlagBadgeState {
    param([Parameter(Mandatory)][string]$Root)
    $map=@{}
    $path=Get-FlagBadgeStatePath -Root $Root
    if(Test-Path -LiteralPath $path -PathType Leaf){
        try{
            $raw=Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach($prop in $raw.PSObject.Properties){$map[$prop.Name]=@{
                SourcePng=[string]$prop.Value.SourcePng
                HasBadge=[bool]$prop.Value.HasBadge
                Settings=$prop.Value.Settings
                UpdatedAt=[string]$prop.Value.UpdatedAt
            }}
        }catch{Write-Log "Flag badge state could not be read: $($_.Exception.Message)" 'WARN'}
    }
    return $map
}

function Save-FlagBadgeState {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)]$State)
    $path=Get-FlagBadgeStatePath -Root $Root
    $json=ConvertTo-Json -InputObject $State -Depth 10
    [System.IO.File]::WriteAllText($path,$json,[System.Text.UTF8Encoding]::new($false))
}

function Get-FlagSourceBitmap {
    param([Parameter(Mandatory)]$Shortcut)
    $candidates=New-Object System.Collections.Generic.List[string]
    $iconLocation=[string]$Shortcut.IconLocation
    if(-not [string]::IsNullOrWhiteSpace($iconLocation)){
        $iconPath=($iconLocation -replace ',\s*-?\d+\s*$','').Trim().Trim('"')
        $iconPath=[Environment]::ExpandEnvironmentVariables($iconPath)
        if(Test-Path -LiteralPath $iconPath -PathType Leaf){$candidates.Add($iconPath)}
    }
    $target=[string]$Shortcut.Target
    if(-not [string]::IsNullOrWhiteSpace($target)){
        $target=[Environment]::ExpandEnvironmentVariables($target.Trim().Trim('"'))
        if((Test-Path -LiteralPath $target -PathType Leaf) -and -not $candidates.Contains($target)){$candidates.Add($target)}
    }

    foreach($candidate in $candidates){
        $ext=[System.IO.Path]::GetExtension($candidate).ToLowerInvariant()
        try{
            if($ext -in @('.ico','.exe','.dll')){
                $ico=$null
                try{
                    if($ext -eq '.ico'){$ico=New-Object System.Drawing.Icon($candidate,256,256)}
                    else{$ico=[System.Drawing.Icon]::ExtractAssociatedIcon($candidate)}
                    if($ico){
                        $bitmap=$ico.ToBitmap()
                        $ico.Dispose()
                        return $bitmap
                    }
                }finally{if($ico){try{$ico.Dispose()}catch{}}}
            } else {
                $image=[System.Drawing.Image]::FromFile($candidate)
                try { $copy = New-Object System.Drawing.Bitmap($image); return $copy }
                finally { $image.Dispose() }
            }
        }catch{Write-Log "Could not read icon source '$candidate': $($_.Exception.Message)" 'DEBUG'}
    }
    return $null
}

function New-FlagManagerSourcePng {
    param([Parameter(Mandatory)]$Shortcut,[Parameter(Mandatory)][string]$CacheDir,[string]$ExistingSource='')
    if(-not [string]::IsNullOrWhiteSpace($ExistingSource) -and (Test-Path -LiteralPath $ExistingSource -PathType Leaf)){
        return [System.IO.Path]::GetFullPath($ExistingSource)
    }
    $source=Get-FlagSourceBitmap -Shortcut $Shortcut
    if($null -eq $source){return $null}
    $sourceDir=Join-Path $CacheDir 'FlagBadgeSources'
    if(-not (Test-Path -LiteralPath $sourceDir -PathType Container)){New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null}
    $identity=[System.IO.Path]::GetFullPath([string]$Shortcut.Path)
    $hash=(Get-Sha256TextHash -Value $identity).Substring(0,20)
    $path=Join-Path $sourceDir ($hash+'.png')
    try{$source.Save($path,[System.Drawing.Imaging.ImageFormat]::Png)}
    finally{$source.Dispose()}
    return $path
}

function Get-FlagBadgePreviewDataUrl {
    param([Parameter(Mandatory)][string]$SourcePng,$Settings=$null)
    $image=$null;$bitmap=$null;$stream=$null
    try{
        $image=[System.Drawing.Image]::FromFile($SourcePng)
        $bitmap=New-StyledBitmap -Source $image -Size 144 -CornerRadiusPercent 0 -BorderWidthPercent 0 -ShadowEnabled $false -FlagBadge $Settings
        $stream=New-Object System.IO.MemoryStream
        $bitmap.Save($stream,[System.Drawing.Imaging.ImageFormat]::Png)
        return 'data:image/png;base64,'+[Convert]::ToBase64String($stream.ToArray())
    }finally{
        if($stream){$stream.Dispose()}
        if($bitmap){$bitmap.Dispose()}
        if($image){$image.Dispose()}
    }
}

function Get-FlagManagerItems {
    param([Parameter(Mandatory)][string]$Folder,[Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][string]$CacheDir)
    if(-not (Test-Path -LiteralPath $Folder -PathType Container)){throw 'Selected folder does not exist.'}
    $state=Get-FlagBadgeState -Root $Root
    $shortcuts=@(Get-Shortcuts -Folder $Folder | Where-Object { $_.Status -ne 'Failed' })
    $items=New-Object System.Collections.Generic.List[object]
    $index=0
    foreach($shortcut in $shortcuts){
        $index++
        $key=([string]$shortcut.Path).ToLowerInvariant()
        $record=$null
        if($state.ContainsKey($key)){$record=$state[$key]}
        $existingSource = if ($record) { [string]$record.SourcePng } else { '' }
        $currentIcon = ([string]$shortcut.IconLocation -replace ',\s*-?\d+\s*
        if([string]::IsNullOrWhiteSpace([string]$source) -or -not (Test-Path -LiteralPath $source -PathType Leaf)){
            Write-Log "Flag badge manager skipped shortcut without readable icon: $($shortcut.Path)" 'WARN'
            continue
        }
        if(-not $record){
            $record=@{SourcePng=$source;HasBadge=$false;Settings=$null;UpdatedAt=''}
            $state[$key]=$record
        }
        $preview = Get-FlagBadgePreviewDataUrl -SourcePng $source -Settings $null
        $country = 'TR'
        if ($record.Settings -and $record.Settings.country) { $country = [string]$record.Settings.country }
        $items.Add([PSCustomObject]@{
            Index = $items.Count
            Name = [string]$shortcut.Name
            Path = [string]$shortcut.Path
            SourcePng = [string]$source
            IconLocation = [string]$shortcut.IconLocation
            HasBadge = [bool]$record.HasBadge
            Country = $country
            Preview = $preview
            NormalizedName = [string]$shortcut.NormalizedName
            Shortcut = $shortcut
        })
    }
    # Persist original source copies immediately, so repeated badge edits never stack on top of a previous badge.
    Save-FlagBadgeState -Root $Root -State $state
    return @{Items=$items.ToArray();Folder=$Folder;Total=$items.Count;Skipped=($shortcuts.Count-$items.Count)}
}

function Invoke-FlagBadgeApply {
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][int[]]$Indices,
        [Parameter(Mandatory)]$Settings,
        [bool]$Remove=$false,
        [scriptblock]$ProgressCallback=$null
    )
    $selected=@($Session.FlagManagerItems | Where-Object { $Indices -contains [int]$_.Index })
    if($selected.Count -eq 0){return @{ok=$false;error='Select at least one shortcut.';updated=0;failed=0}}
    $ctx=$Session.Ctx
    $shortcuts=New-Object System.Collections.Generic.List[object]
    $resolutions=@{}
    $safeSettings=@{
        country=[string]$Settings.country
        sizePercent=[double]$Settings.sizePercent
        opacity=[int]$Settings.opacity
        offsetPercent=[double]$Settings.offsetPercent
        shape=[string]$Settings.shape
        position=[string]$Settings.position
        borderWidthPercent=[double]$Settings.borderWidthPercent
        borderColor=[string]$Settings.borderColor
        shadow=[bool]$Settings.shadow
        enabled=(-not $Remove)
    }
    $i=0
    foreach($item in $selected){
        $i++
        $shortcut=$item.Shortcut
        $identity=[System.IO.Path]::GetFullPath([string]$shortcut.Path)
        $unique='__GIS_FLAG_'+$item.Index+'_'+(Get-Sha256TextHash -Value $identity).Substring(0,10)
        $copy=[PSCustomObject]@{
            Path=[string]$shortcut.Path;Name=[string]$shortcut.Name;Target=[string]$shortcut.Target
            Arguments=[string]$shortcut.Arguments;WorkingDirectory=[string]$shortcut.WorkingDirectory
            IconLocation=[string]$shortcut.IconLocation;NormalizedName=$unique;Status='Pending';Detail=''
        }
        $shortcuts.Add($copy)
        $itemSettings=$safeSettings.Clone()
        if ($Settings.countryByIndex) {
            $countryEntry = $Settings.countryByIndex.PSObject.Properties[[string]$item.Index]
            if ($null -ne $countryEntry -and -not [string]::IsNullOrWhiteSpace([string]$countryEntry.Value)) {
                $itemSettings.country = [string]$countryEntry.Value
            }
        }
        if ($Remove) { $itemSettings.enabled = $false }
        $item | Add-Member -NotePropertyName ApplySettings -NotePropertyValue $itemSettings -Force
        $safeName=Get-SafeFileName -Name ([string]$shortcut.Name)
        $identityHash=(Get-Sha256TextHash -Value $identity).Substring(0,12)
        $dest=Join-Path $ctx.IconsDir ($safeName+'--flag--'+$identityHash+'.ico')
        $resolutions[$unique]=@{
            IcoPath=$dest;RawPath=[string]$item.SourcePng;Kind='square';GameName=[string]$shortcut.Name
            Score=1.0;Cached=$false;Failed=$false;Placeholder=$false;FlagBadge=$itemSettings;FlagManager=$true
        }
    }
    $ctx.Folder=[string]$Session.FlagManagerFolder
    Invoke-ApplyPipeline -Ctx $ctx -Shortcuts $shortcuts.ToArray() -Resolutions $resolutions -Force $true -ProgressCallback $ProgressCallback
    $updated=@($shortcuts | Where-Object {$_.Status -eq 'Updated'}).Count
    $failed=@($shortcuts | Where-Object {$_.Status -eq 'Failed'}).Count
    $state=Get-FlagBadgeState -Root $Session.Root
    foreach($i in 0..($selected.Count-1)){
        $item=$selected[$i];$shortcutResult=$shortcuts[$i]
        if($shortcutResult.Status -ne 'Updated'){continue}
        $key=([string]$item.Path).ToLowerInvariant()
        $savedSettings = if ($Remove) { $null } else { $item.ApplySettings }
        $record = @{ SourcePng = [string]$item.SourcePng; HasBadge = (-not $Remove); Settings = $savedSettings; UpdatedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') }
        $state[$key]=$record
    }
    Save-FlagBadgeState -Root $Session.Root -State $state
    try{Update-ExplorerIcons}catch{}
    $message = if ($Remove) { "Removed badges from $updated shortcut(s)." } else { "Updated badges on $updated shortcut(s)." }
    return @{ok=($updated -gt 0);partial=($updated -gt 0 -and $failed -gt 0);updated=$updated;failed=$failed;total=$selected.Count;message=$message}
}
,'').Trim().Trim('"')
        $managedFlagIcon = ($currentIcon -match '__GIS_FLAG_')
        if ($record -and [bool]$record.HasBadge -and -not $managedFlagIcon) {
            # The shortcut changed outside Flag Badges (or was undone). Use the
            # new current icon as the fresh unbadged source.
            $existingSource = ''
            $record.HasBadge = $false
        }
        $source = New-FlagManagerSourcePng -Shortcut $shortcut -CacheDir $CacheDir -ExistingSource $existingSource
        if([string]::IsNullOrWhiteSpace([string]$source) -or -not (Test-Path -LiteralPath $source -PathType Leaf)){
            Write-Log "Flag badge manager skipped shortcut without readable icon: $($shortcut.Path)" 'WARN'
            continue
        }
        if(-not $record){
            $record=@{SourcePng=$source;HasBadge=$false;Settings=$null;UpdatedAt=''}
            $state[$key]=$record
        }
        $preview = Get-FlagBadgePreviewDataUrl -SourcePng $source -Settings $null
        $country = 'TR'
        if ($record.Settings -and $record.Settings.country) { $country = [string]$record.Settings.country }
        $items.Add([PSCustomObject]@{
            Index = $items.Count
            Name = [string]$shortcut.Name
            Path = [string]$shortcut.Path
            SourcePng = [string]$source
            IconLocation = [string]$shortcut.IconLocation
            HasBadge = [bool]$record.HasBadge
            Country = $country
            Preview = $preview
            NormalizedName = [string]$shortcut.NormalizedName
            Shortcut = $shortcut
        })
    }
    # Persist original source copies immediately, so repeated badge edits never stack on top of a previous badge.
    Save-FlagBadgeState -Root $Root -State $state
    return @{Items=$items.ToArray();Folder=$Folder;Total=$items.Count;Skipped=($shortcuts.Count-$items.Count)}
}

function Invoke-FlagBadgeApply {
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][int[]]$Indices,
        [Parameter(Mandatory)]$Settings,
        [bool]$Remove=$false,
        [scriptblock]$ProgressCallback=$null
    )
    $selected=@($Session.FlagManagerItems | Where-Object { $Indices -contains [int]$_.Index })
    if($selected.Count -eq 0){return @{ok=$false;error='Select at least one shortcut.';updated=0;failed=0}}
    $ctx=$Session.Ctx
    $shortcuts=New-Object System.Collections.Generic.List[object]
    $resolutions=@{}
    $safeSettings=@{
        country=[string]$Settings.country
        sizePercent=[double]$Settings.sizePercent
        opacity=[int]$Settings.opacity
        offsetPercent=[double]$Settings.offsetPercent
        shape=[string]$Settings.shape
        position=[string]$Settings.position
        borderWidthPercent=[double]$Settings.borderWidthPercent
        borderColor=[string]$Settings.borderColor
        shadow=[bool]$Settings.shadow
        enabled=(-not $Remove)
    }
    $i=0
    foreach($item in $selected){
        $i++
        $shortcut=$item.Shortcut
        $identity=[System.IO.Path]::GetFullPath([string]$shortcut.Path)
        $unique='__GIS_FLAG_'+$item.Index+'_'+(Get-Sha256TextHash -Value $identity).Substring(0,10)
        $copy=[PSCustomObject]@{
            Path=[string]$shortcut.Path;Name=[string]$shortcut.Name;Target=[string]$shortcut.Target
            Arguments=[string]$shortcut.Arguments;WorkingDirectory=[string]$shortcut.WorkingDirectory
            IconLocation=[string]$shortcut.IconLocation;NormalizedName=$unique;Status='Pending';Detail=''
        }
        $shortcuts.Add($copy)
        $itemSettings=$safeSettings.Clone()
        if ($Settings.countryByIndex) {
            $countryEntry = $Settings.countryByIndex.PSObject.Properties[[string]$item.Index]
            if ($null -ne $countryEntry -and -not [string]::IsNullOrWhiteSpace([string]$countryEntry.Value)) {
                $itemSettings.country = [string]$countryEntry.Value
            }
        }
        if($Remove){$itemSettings.enabled=$false}
        $safeName=Get-SafeFileName -Name ([string]$shortcut.Name)
        $identityHash=(Get-Sha256TextHash -Value $identity).Substring(0,12)
        $dest=Join-Path $ctx.IconsDir ($safeName+'--flag--'+$identityHash+'.ico')
        $resolutions[$unique]=@{
            IcoPath=$dest;RawPath=[string]$item.SourcePng;Kind='square';GameName=[string]$shortcut.Name
            Score=1.0;Cached=$false;Failed=$false;Placeholder=$false;FlagBadge=$itemSettings;FlagManager=$true
        }
    }
    $ctx.Folder=[string]$Session.FlagManagerFolder
    Invoke-ApplyPipeline -Ctx $ctx -Shortcuts $shortcuts.ToArray() -Resolutions $resolutions -Force $true -ProgressCallback $ProgressCallback
    $updated=@($shortcuts | Where-Object {$_.Status -eq 'Updated'}).Count
    $failed=@($shortcuts | Where-Object {$_.Status -eq 'Failed'}).Count
    $state=Get-FlagBadgeState -Root $Session.Root
    foreach($i in 0..($selected.Count-1)){
        $item=$selected[$i];$shortcutResult=$shortcuts[$i]
        if($shortcutResult.Status -ne 'Updated'){continue}
        $key=([string]$item.Path).ToLowerInvariant()
        $record=@{SourcePng=[string]$item.SourcePng;HasBadge=(-not $Remove);Settings=if($Remove){$null}else{$safeSettings};UpdatedAt=(Get-Date).ToString('yyyy-MM-dd HH:mm:ss')}
        $state[$key]=$record
    }
    Save-FlagBadgeState -Root $Session.Root -State $state
    try{Update-ExplorerIcons}catch{}
    $message = if ($Remove) { "Removed badges from $updated shortcut(s)." } else { "Updated badges on $updated shortcut(s)." }
    return @{ok=($updated -gt 0 -and $failed -eq 0);partial=($updated -gt 0 -and $failed -gt 0);updated=$updated;failed=$failed;total=$selected.Count;message=$message}
}
