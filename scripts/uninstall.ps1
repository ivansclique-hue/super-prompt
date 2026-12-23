[CmdletBinding()]
param(
    [string]$UserProfileRoot = $env:USERPROFILE,
    [string]$CodexHome = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $UserProfileRoot '.codex' }),
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Full-Path([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'A required directory path is empty.' }
    $full = [IO.Path]::GetFullPath($Path)
    if ($full -eq [IO.Path]::GetPathRoot($full)) { return $full }
    return $full.TrimEnd('\', '/')
}

function Assert-Within([string]$Path, [string]$Root) {
    $full = Full-Path $Path
    $base = Full-Path $Root
    if ($full -ne $base -and -not $full.StartsWith($base + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw "Target is outside its owned directory: $full" }
    return $full
}

function Assert-NoLink([string]$Path) {
    $itemPath = Full-Path $Path
    while ($itemPath) {
        if (Test-Path -LiteralPath $itemPath) {
            $item = Get-Item -LiteralPath $itemPath -Force
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Symbolic links and junctions are not allowed in removal paths: $itemPath" }
        }
        $parent = Split-Path -Parent $itemPath
        if ($parent -eq $itemPath) { break }
        $itemPath = $parent
    }
}

function Property($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $found = $Object.PSObject.Properties[$Name]
    if ($null -ne $found) { return ,$found.Value }
    return $null
}

function Json-Object([string]$Text, [string]$Label) {
    try { $value = ConvertFrom-Json -InputObject $Text -ErrorAction Stop }
    catch { throw "$Label is not valid JSON. No removal was performed." }
    if ($null -eq $value -or $value -isnot [pscustomobject]) { throw "$Label must be a JSON object." }
    return $value
}

function Hash-File([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

function PowerShell-Command([string]$Python, [string]$Hook, [string]$Skill) {
    $literals = @()
    foreach ($path in @($Python, $Hook, $Skill)) {
        if ($path.IndexOfAny([char[]]@('"', "`r", "`n")) -ge 0) { throw 'Installation command paths cannot contain quotes or line breaks.' }
        $literals += "'" + $path.Replace("'", "''") + "'"
    }
    return '& ' + $literals[0] + ' ' + $literals[1] + ' --skill-root ' + $literals[2]
}

function Is-OwnedHandler($Entry, [string]$Command) {
    $windows = Property $Entry 'commandWindows'
    return (Property $Entry 'command') -ceq $Command -and ($null -eq $windows -or $windows -ceq $Command)
}

function Atomic-Bytes([string]$Path, [byte[]]$Bytes) {
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    $temporary = Join-Path (Split-Path -Parent $Path) ('.super-prompt-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $replacementBackup = Join-Path (Split-Path -Parent $Path) ('.super-prompt-' + [guid]::NewGuid().ToString('N') + '.replace-backup')
    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($temporary, $Path, $replacementBackup) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
        if (Test-Path -LiteralPath $replacementBackup) { Remove-Item -LiteralPath $replacementBackup -Force }
    }
}

function Remove-EmptyDirectories([string]$Root) {
    # Never remove a populated directory recursively. Every candidate is resolved and bounded first.
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return }
    $directories = @(Get-ChildItem -LiteralPath $Root -Directory -Recurse -Force | Sort-Object { $_.FullName.Length } -Descending)
    foreach ($directory in $directories) {
        $target = Assert-Within $directory.FullName $Root
        Assert-NoLink $target
        if (@(Get-ChildItem -LiteralPath $target -Force).Count -eq 0) { Remove-Item -LiteralPath $target -Force }
    }
    $target = Assert-Within $Root $Root
    Assert-NoLink $target
    if (@(Get-ChildItem -LiteralPath $target -Force).Count -eq 0) { Remove-Item -LiteralPath $target -Force }
}

$UserProfileRoot = Full-Path $UserProfileRoot
$CodexHome = Full-Path $CodexHome
$skillRoot = Full-Path (Join-Path $UserProfileRoot '.agents\skills\super-prompt')
$hookRoot = Full-Path (Join-Path $CodexHome 'hooks\super-prompt')
$receiptPath = Join-Path $hookRoot 'install-receipt.json'
$hookScript = Join-Path $hookRoot 'super_prompt.py'
$configPath = Join-Path $CodexHome 'hooks.json'
foreach ($path in @($skillRoot, $hookRoot, $receiptPath, $configPath)) { Assert-NoLink $path }
if (-not (Test-Path -LiteralPath $receiptPath -PathType Leaf)) {
    Write-Host 'No Super Prompt ownership receipt was found. No files or hook entries were removed.'
    return [pscustomobject]@{ status = 'not-installed'; removedFiles = 0; preservedFiles = 0; backup = $null }
}
$receipt = Json-Object ([IO.File]::ReadAllText($receiptPath)) 'The installation receipt'
if ((Property $receipt 'schemaVersion') -ne 1 -or (Full-Path (Property $receipt 'skillRoot')) -ne $skillRoot -or (Full-Path (Property $receipt 'hookRoot')) -ne $hookRoot -or (Property $receipt 'configPath') -ne $configPath) { throw 'The installation receipt does not own the requested directories and configuration.' }
$ownedCommand = Property $receipt 'command'
$receiptPython = Property $receipt 'pythonExe'
$expectedLegacy = '"' + $receiptPython + '" "' + $hookScript + '" --skill-root "' + $skillRoot + '"'
$expectedPowerShell = PowerShell-Command $receiptPython $hookScript $skillRoot
if ($ownedCommand -cne $expectedLegacy -and $ownedCommand -cne $expectedPowerShell) { throw 'The installation receipt has invalid command ownership.' }
$manifest = Property $receipt 'files'
if ($manifest -isnot [Array]) { throw 'The installation receipt has no valid file manifest.' }
$validatedFiles = @()
$seenPaths = @{}
foreach ($file in $manifest) {
    $path = Full-Path (Property $file 'path')
    if ($path -eq $receiptPath) { throw 'The receipt cannot include itself in its file manifest.' }
    $scope = $null
    if ($path.StartsWith($skillRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { $scope = $skillRoot }
    elseif ($path.StartsWith($hookRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { $scope = $hookRoot }
    else { throw "Receipt file is outside the owned directories: $path" }
    $null = Assert-Within $path $scope
    Assert-NoLink $path
    if ($seenPaths.ContainsKey($path)) { throw 'The installation receipt contains a duplicate file.' }
    $seenPaths[$path] = $true
    if ((Property $file 'sha256') -notmatch '^[a-fA-F0-9]{64}$') { throw 'The installation receipt contains an invalid file hash.' }
    $validatedFiles += [pscustomobject]@{ path = $path; sha256 = (Property $file 'sha256').ToLowerInvariant(); root = $scope }
}

$configBefore = $null
$configChanged = $false
$protectInstallationFiles = $false
if (Test-Path -LiteralPath $configPath) {
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw 'The hooks configuration path is not a file.' }
    $configBefore = [IO.File]::ReadAllBytes($configPath)
    $config = Json-Object ([IO.File]::ReadAllText($configPath)) 'The hooks configuration'
    $hooks = Property $config 'hooks'
    if ($null -ne $hooks -and $hooks -isnot [pscustomobject]) { throw 'The hooks property must be a JSON object.' }
    $matchingCount = 0
    $newGroups = @()
    if ($null -ne $hooks) {
        foreach ($event in $hooks.PSObject.Properties) {
            if ($event.Value -isnot [Array]) { throw "Hook event $($event.Name) must contain an array." }
            foreach ($group in $event.Value) {
                $entries = Property $group 'hooks'
                if ($group -isnot [pscustomobject] -or $entries -isnot [Array]) { throw "Invalid hook group in event $($event.Name)." }
                foreach ($entry in $entries) {
                    if ($entry -isnot [pscustomobject]) { throw 'Invalid hook entry.' }
                    $command = Property $entry 'command'
                    $ownedHandler = $event.Name -ceq 'UserPromptSubmit' -and (Is-OwnedHandler $entry $ownedCommand)
                    if ($ownedHandler) { $matchingCount++ }
                    foreach ($commandField in @('command', 'commandWindows')) {
                        $reference = Property $entry $commandField
                        if ($reference -is [string] -and $reference.IndexOf($hookScript, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and -not $ownedHandler) { $protectInstallationFiles = $true }
                    }
                }
            }
        }
        if ($matchingCount -gt 1) { throw 'Multiple hook entries match the receipt. Resolve the ambiguity before removal.' }
        $groups = Property $hooks 'UserPromptSubmit'
        foreach ($group in $groups) {
            $entries = Property $group 'hooks'
            $keptEntries = @($entries | Where-Object { -not (Is-OwnedHandler $_ $ownedCommand) })
            if ($keptEntries.Count -eq $entries.Count) { $newGroups += $group }
            elseif ($keptEntries.Count -gt 0) { $group.PSObject.Properties['hooks'].Value = $keptEntries; $newGroups += $group; $configChanged = $true }
            else { $configChanged = $true }
        }
        if ($configChanged) {
            $hooks.PSObject.Properties['UserPromptSubmit'].Value = @($newGroups)
        }
    }
    if ($matchingCount -eq 0) { Write-Warning 'The exact owned hook entry is absent. Other entries were preserved.' }
} else { Write-Warning 'The hooks configuration is absent. No configuration entry needs removal.' }
if ($protectInstallationFiles) { Write-Warning 'Another or modified hook entry references the installation. Both skill and hook files will be preserved to avoid breaking that entry.' }

$removeFiles = @()
$preservedFiles = @()
foreach ($file in $validatedFiles) {
    if (-not (Test-Path -LiteralPath $file.path)) { continue }
    if (-not (Test-Path -LiteralPath $file.path -PathType Leaf) -or (Hash-File $file.path) -ne $file.sha256 -or $protectInstallationFiles) {
        $preservedFiles += $file.path
        Write-Warning "Preserving a modified or still-referenced file: $($file.path)"
    } else { $removeFiles += $file }
}
$configText = $null
if ($configChanged) {
    $configText = ($config | ConvertTo-Json -Depth 100) + "`n"
    $null = Json-Object $configText 'The configuration after removal'
}
if ($DryRun) {
    Write-Host "Dry run: remove $($removeFiles.Count) unchanged owned files and the exact owned hook entry. Preserve $($preservedFiles.Count) modified or referenced files."
    return [pscustomobject]@{ status = 'dry-run'; removedFiles = $removeFiles.Count; preservedFiles = $preservedFiles.Count; backup = $null }
}

$stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffffffZ') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '-uninstall'
$backupRoot = Full-Path (Join-Path $CodexHome ("backups\super-prompt\$stamp"))
Assert-NoLink $backupRoot
[IO.Directory]::CreateDirectory($backupRoot) | Out-Null
if ($null -ne $configBefore) { [IO.File]::WriteAllBytes((Join-Path $backupRoot 'hooks.json'), $configBefore) }
[IO.File]::WriteAllBytes((Join-Path $backupRoot 'install-receipt.json'), [IO.File]::ReadAllBytes($receiptPath))
foreach ($file in $removeFiles) {
    $relative = if ($file.root -eq $skillRoot) { 'skill\' + $file.path.Substring($skillRoot.Length + 1) } else { 'hook\' + $file.path.Substring($hookRoot.Length + 1) }
    $backupPath = Assert-Within (Join-Path $backupRoot $relative) $backupRoot
    [IO.Directory]::CreateDirectory((Split-Path -Parent $backupPath)) | Out-Null
    [IO.File]::WriteAllBytes($backupPath, [IO.File]::ReadAllBytes($file.path))
    if ((Hash-File $backupPath) -ne $file.sha256) { throw 'Backup verification failed. Removal was not performed.' }
}
if ($null -ne $configBefore) {
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf) -or [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath)) -cne [Convert]::ToBase64String($configBefore)) { throw 'The hooks configuration changed during removal. Retry after reviewing it.' }
} elseif (Test-Path -LiteralPath $configPath) { throw 'The hooks configuration appeared during removal. Retry after reviewing it.' }
foreach ($file in $removeFiles) { if ((Hash-File $file.path) -ne $file.sha256) { throw 'An owned file changed during removal. No removal was performed.' } }
if ($configChanged) { Atomic-Bytes $configPath ($utf8.GetBytes($configText)) }
foreach ($file in $removeFiles) {
    $target = Assert-Within $file.path $file.root
    Assert-NoLink $target
    Remove-Item -LiteralPath $target -Force
}
# Keep the receipt when a modified owned file remains, allowing a later careful cleanup.
$remainingOwned = @($validatedFiles | Where-Object { Test-Path -LiteralPath $_.path })
if ($remainingOwned.Count -eq 0) {
    $target = Assert-Within $receiptPath $hookRoot
    Remove-Item -LiteralPath $target -Force
} else { Write-Warning 'The ownership receipt was retained because some owned files were preserved.' }
Remove-EmptyDirectories $skillRoot
Remove-EmptyDirectories $hookRoot
Write-Host "Super Prompt removal finished. Backup: $backupRoot"
return [pscustomobject]@{ status = $(if ($preservedFiles.Count) { 'partially-removed' } else { 'removed' }); removedFiles = $removeFiles.Count; preservedFiles = $preservedFiles.Count; backup = $backupRoot }
