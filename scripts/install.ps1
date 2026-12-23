[CmdletBinding()]
param(
    [string]$PackageRoot = (Split-Path -Parent $PSScriptRoot),
    [string]$UserProfileRoot = $env:USERPROFILE,
    [string]$CodexHome = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $UserProfileRoot '.codex' }),
    [string]$PythonExe,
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
    if ($full -ne $base -and -not $full.StartsWith($base + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Target is outside its owned directory: $full"
    }
    return $full
}

function Assert-NoLink([string]$Path) {
    $itemPath = Full-Path $Path
    while ($itemPath) {
        if (Test-Path -LiteralPath $itemPath) {
            $item = Get-Item -LiteralPath $itemPath -Force
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw "Symbolic links and junctions are not allowed in installation paths: $itemPath" }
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

function Set-Property($Object, [string]$Name, $Value) {
    if ($null -eq $Object.PSObject.Properties[$Name]) { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
    else { $Object.PSObject.Properties[$Name].Value = $Value }
}

function Json-Object([string]$Text, [string]$Label) {
    try { $value = ConvertFrom-Json -InputObject $Text -ErrorAction Stop }
    catch { throw "$Label is not valid JSON. No installation files were changed." }
    if ($null -eq $value -or $value -isnot [pscustomobject]) { throw "$Label must be a JSON object." }
    return $value
}

function Validate-Hooks($Config) {
    $hooks = Property $Config 'hooks'
    if ($null -eq $hooks) { return }
    if ($hooks -isnot [pscustomobject]) { throw 'The hooks property must be a JSON object.' }
    foreach ($event in $hooks.PSObject.Properties) {
        if ($event.Value -isnot [Array]) { throw "Hook event $($event.Name) must contain an array." }
        foreach ($group in $event.Value) {
            if ($group -isnot [pscustomobject] -or (Property $group 'hooks') -isnot [Array]) { throw "Invalid hook group in event $($event.Name)." }
            foreach ($hook in (Property $group 'hooks')) {
                if ($hook -isnot [pscustomobject]) { throw "Invalid hook entry in event $($event.Name)." }
            }
        }
    }
}

function Hook-Matches($Config, [string]$Command) {
    $hits = @()
    $hooks = Property $Config 'hooks'
    if ($null -ne $hooks) {
        $groups = Property $hooks 'UserPromptSubmit'
        foreach ($group in $groups) {
            foreach ($hook in (Property $group 'hooks')) {
                if ((Property $hook 'command') -ceq $Command) { $hits += $hook }
            }
        }
    }
    return ,$hits
}

function Hash-File([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

function Resolve-Python([string]$Requested) {
    $candidates = @()
    if ($Requested) { $candidates = @($Requested) } else { $candidates = @('python', 'python3', 'py') }
    foreach ($candidate in $candidates) {
        try {
            $command = Get-Command -Name $candidate -CommandType Application -ErrorAction Stop | Select-Object -First 1
            $result = & $command.Source -c 'import json,sys; print(json.dumps({"executable":sys.executable,"major":sys.version_info.major}))' 2>$null
            if ($LASTEXITCODE -ne 0) { continue }
            $details = ConvertFrom-Json -InputObject ($result -join "`n") -ErrorAction Stop
            if ($details.major -eq 3 -and (Test-Path -LiteralPath $details.executable -PathType Leaf)) { return Full-Path $details.executable }
        } catch { continue }
    }
    throw 'A working Python 3 executable is required. Pass -PythonExe with its full path.'
}

function PowerShell-Command([string]$Python, [string]$Hook, [string]$Skill) {
    $literals = @()
    foreach ($path in @($Python, $Hook, $Skill)) {
        if ($path.IndexOfAny([char[]]@('"', "`r", "`n")) -ge 0) { throw 'Installation command paths cannot contain quotes or line breaks.' }
        $literals += "'" + $path.Replace("'", "''") + "'"
    }
    return '& ' + $literals[0] + ' ' + $literals[1] + ' --skill-root ' + $literals[2]
}

function Assert-PackageHook([string]$Python, [string]$Hook, [string]$Skill) {
    # Exercise the actual configured command through the native PowerShell shell before writes.
    $shell = Get-Command -Name pwsh -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $shellCommand = PowerShell-Command $Python $Hook $Skill
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $shell.Source
    $start.Arguments = '-NoLogo -NoProfile -NonInteractive -Command "' + $shellCommand + '"'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $start
    try {
        if (-not $process.Start()) { throw 'Package hook preflight could not start.' }
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.WriteLine('{"hook_event_name":"UserPromptSubmit","prompt":"Super prompt: Installer read-only preflight"}')
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(5000)) {
            $process.Kill()
            throw 'Package hook preflight exceeded five seconds.'
        }
        $output = $outputTask.GetAwaiter().GetResult()
        $null = $errorTask.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) { throw 'Package hook preflight failed. Review the source hook and routing resources.' }
        $response = Json-Object $output 'The package hook preflight response'
        $specific = Property $response 'hookSpecificOutput'
        $context = Property $specific 'additionalContext'
        $skillFile = Join-Path $Skill 'SKILL.md'
        if ((Property $specific 'hookEventName') -cne 'UserPromptSubmit' -or $context -isnot [string] -or -not $context.Contains('SUPER_PROMPT_ROUTE_V1') -or -not $context.Contains('Selected mode: standard.') -or -not $context.Contains($skillFile)) {
            throw 'Package hook preflight did not route the standard mode with the expected source skill. Review the package resources.'
        }
    } finally { $process.Dispose() }
}

function Atomic-Bytes([string]$Path, [byte[]]$Bytes) {
    $parent = Split-Path -Parent $Path
    [IO.Directory]::CreateDirectory($parent) | Out-Null
    $temporary = Join-Path $parent ('.super-prompt-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $replacementBackup = Join-Path $parent ('.super-prompt-' + [guid]::NewGuid().ToString('N') + '.replace-backup')
    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($temporary, $Path, $replacementBackup) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
        if (Test-Path -LiteralPath $replacementBackup) { Remove-Item -LiteralPath $replacementBackup -Force }
    }
}

$PackageRoot = Full-Path $PackageRoot
$UserProfileRoot = Full-Path $UserProfileRoot
$CodexHome = Full-Path $CodexHome
$sourceSkill = Join-Path $PackageRoot 'skills\super-prompt'
$sourceHook = Join-Path $PackageRoot 'hooks\super_prompt.py'
$skillRoot = Full-Path (Join-Path $UserProfileRoot '.agents\skills\super-prompt')
$hookRoot = Full-Path (Join-Path $CodexHome 'hooks\super-prompt')
$hookScript = Join-Path $hookRoot 'super_prompt.py'
$receiptPath = Join-Path $hookRoot 'install-receipt.json'
$configPath = Join-Path $CodexHome 'hooks.json'
$legacyRoot = Join-Path $CodexHome 'skills\super-prompt'
foreach ($path in @($PackageRoot, $skillRoot, $hookRoot, $configPath, $legacyRoot)) { Assert-NoLink $path }
if (Test-Path -LiteralPath $legacyRoot) { throw "A legacy super-prompt installation exists at $legacyRoot. Resolve it before installing another copy." }
foreach ($required in @((Join-Path $sourceSkill 'SKILL.md'), (Join-Path $sourceSkill 'agents\openai.yaml'), (Join-Path $sourceSkill 'references\modes.md'), (Join-Path $sourceSkill 'references\goal-template.md'), (Join-Path $sourceSkill 'references\handoff.md'), (Join-Path $sourceSkill 'references\routes.json'), $sourceHook)) {
    Assert-NoLink $required
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Package resource is missing: $required" }
}
$null = Json-Object ([IO.File]::ReadAllText((Join-Path $sourceSkill 'references\routes.json'))) 'The routing definition'
$python = Resolve-Python $PythonExe
Assert-PackageHook $python $sourceHook $sourceSkill
$ownedCommand = PowerShell-Command $python $hookScript $skillRoot

$configBefore = $null
if (Test-Path -LiteralPath $configPath) {
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw 'The hooks configuration path is not a file.' }
    $configBefore = [IO.File]::ReadAllBytes($configPath)
    $config = Json-Object ([IO.File]::ReadAllText($configPath)) 'The hooks configuration'
} else { $config = [pscustomobject]@{ hooks = [pscustomobject]@{} } }
Validate-Hooks $config

$receipt = $null
$oldManifest = @()
$oldCommand = $null
if (Test-Path -LiteralPath $receiptPath) {
    $receipt = Json-Object ([IO.File]::ReadAllText($receiptPath)) 'The installation receipt'
    if ((Property $receipt 'schemaVersion') -ne 1 -or (Full-Path (Property $receipt 'skillRoot')) -ne $skillRoot -or (Full-Path (Property $receipt 'hookRoot')) -ne $hookRoot) { throw 'The installation receipt does not own the intended target directories.' }
    $oldCommand = Property $receipt 'command'
    $receiptPython = Property $receipt 'pythonExe'
    $expectedLegacy = '"' + $receiptPython + '" "' + $hookScript + '" --skill-root "' + $skillRoot + '"'
    $expectedPowerShell = PowerShell-Command $receiptPython $hookScript $skillRoot
    if (($oldCommand -cne $expectedLegacy -and $oldCommand -cne $expectedPowerShell) -or (Property $receipt 'configPath') -ne $configPath) { throw 'The installation receipt has invalid command ownership.' }
    $files = Property $receipt 'files'
    if ($files -isnot [Array]) { throw 'The installation receipt has no valid file manifest.' }
    $seenPaths = @{}
    foreach ($file in $files) {
        $path = Full-Path (Property $file 'path')
        if ($path -eq $receiptPath) { throw 'The receipt cannot include itself in its file manifest.' }
        if ($path.StartsWith($skillRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { $null = Assert-Within $path $skillRoot }
        elseif ($path.StartsWith($hookRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { $null = Assert-Within $path $hookRoot }
        else { throw "Receipt file is outside the owned directories: $path" }
        Assert-NoLink $path
        if ($seenPaths.ContainsKey($path)) { throw 'The installation receipt contains a duplicate file.' }
        $seenPaths[$path] = $true
        if ((Property $file 'sha256') -notmatch '^[a-fA-F0-9]{64}$') { throw 'The installation receipt contains an invalid file hash.' }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Hash-File $path) -ne (Property $file 'sha256')) { throw "An installed file is missing or was modified. Preserve and review it before updating: $path" }
        $oldManifest += [pscustomobject]@{ path = $path; sha256 = (Property $file 'sha256').ToLowerInvariant() }
    }
} elseif ((Test-Path -LiteralPath $skillRoot) -or (Test-Path -LiteralPath $hookRoot)) {
    throw 'An existing skill or hook directory has no valid ownership receipt. It will not be overwritten.'
}

$oldHits = @()
if ($oldCommand) { $oldHits = Hook-Matches $config $oldCommand }
if ($oldHits.Count -gt 1) { throw 'Multiple hook entries match the ownership receipt. Resolve the ambiguity before updating.' }
$newHits = Hook-Matches $config $ownedCommand
if ($newHits.Count -gt 0 -and (-not $receipt -or $oldCommand -cne $ownedCommand)) { throw 'The target hook command already exists without matching ownership. It will not be duplicated.' }
$configChanged = $false
if ($oldHits.Count -eq 1) {
    $existing = $oldHits[0]
    $windowsCommand = Property $existing 'commandWindows'
    if ((Property $existing 'type') -cne 'command' -or (Property $existing 'timeout') -ne 5 -or (Property $existing 'statusMessage') -cne 'Preparing Super Prompt' -or (Property $existing 'async') -eq $true -or ($null -ne $windowsCommand -and $windowsCommand -cne $oldCommand)) { throw 'The owned hook entry was modified. Preserve and review it before updating.' }
    $configuredGroups = Property (Property $config 'hooks') 'UserPromptSubmit'
    foreach ($group in $configuredGroups) {
        foreach ($entry in (Property $group 'hooks')) {
            if ((Property $entry 'command') -ceq $oldCommand -and $null -ne $group.PSObject.Properties['matcher']) { throw 'The owned hook group was modified with a matcher. Preserve and review it before updating.' }
        }
    }
    if ($oldCommand -cne $ownedCommand) {
        Set-Property $existing 'command' $ownedCommand
        if ($null -ne $windowsCommand) { Set-Property $existing 'commandWindows' $ownedCommand }
        $configChanged = $true
    }
} else {
    $hooks = Property $config 'hooks'
    if ($null -eq $hooks) { $hooks = [pscustomobject]@{}; Set-Property $config 'hooks' $hooks }
    $groupsValue = Property $hooks 'UserPromptSubmit'
    $groups = @($groupsValue | Where-Object { $null -ne $_ })
    $newGroup = [pscustomobject]@{ hooks = @([pscustomobject]@{ type = 'command'; command = $ownedCommand; timeout = 5; statusMessage = 'Preparing Super Prompt' }) }
    Set-Property $hooks 'UserPromptSubmit' @($groups + $newGroup)
    $configChanged = $true
}
Validate-Hooks $config
$configAfterText = ($config | ConvertTo-Json -Depth 100) + "`n"
$null = Json-Object $configAfterText 'The merged hooks configuration'
if ((Hook-Matches $config $ownedCommand).Count -ne 1) { throw 'The merged configuration must contain exactly one owned hook entry.' }

$copyItems = @()
foreach ($file in Get-ChildItem -LiteralPath $sourceSkill -File -Recurse -Force) {
    Assert-NoLink $file.FullName
    $relative = $file.FullName.Substring($sourceSkill.Length).TrimStart('\', '/')
    $target = Assert-Within (Join-Path $skillRoot $relative) $skillRoot
    $copyItems += [pscustomobject]@{ source = $file.FullName; path = $target; sha256 = Hash-File $file.FullName }
}
$copyItems += [pscustomobject]@{ source = $sourceHook; path = $hookScript; sha256 = Hash-File $sourceHook }
$oldByPath = @{}
foreach ($file in $oldManifest) { $oldByPath[$file.path] = $file }
foreach ($item in $copyItems) {
    Assert-NoLink $item.path
    if ((Test-Path -LiteralPath $item.path) -and -not $oldByPath.ContainsKey($item.path)) { throw "A package target exists without file ownership: $($item.path)" }
}
$newByPath = @{}
foreach ($item in $copyItems) { $newByPath[$item.path] = $item }
$staleItems = @($oldManifest | Where-Object { -not $newByPath.ContainsKey($_.path) })
$changedCopies = @($copyItems | Where-Object { -not $oldByPath.ContainsKey($_.path) -or $oldByPath[$_.path].sha256 -ne $_.sha256 })
$hasChanges = $configChanged -or $changedCopies.Count -gt 0 -or $staleItems.Count -gt 0 -or -not $receipt
if (-not $hasChanges) {
    Write-Host 'Super Prompt is already installed with identical owned files and hook configuration.'
    return [pscustomobject]@{ status = 'unchanged'; skillRoot = $skillRoot; hookRoot = $hookRoot; backup = $null }
}
if ($DryRun) {
    Write-Host "Dry run: install $($copyItems.Count) owned files and one synchronous Super Prompt hook. No files were changed."
    return [pscustomobject]@{ status = 'dry-run'; skillRoot = $skillRoot; hookRoot = $hookRoot; backup = $null }
}

$stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffffffZ') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$backupRoot = Full-Path (Join-Path $CodexHome ("backups\super-prompt\$stamp"))
Assert-NoLink $backupRoot
[IO.Directory]::CreateDirectory($backupRoot) | Out-Null
$backupFiles = @()
if ($null -ne $configBefore) { [IO.File]::WriteAllBytes((Join-Path $backupRoot 'hooks.json'), $configBefore); $backupFiles += $configPath }
foreach ($file in $oldManifest) {
    if ($file.path.StartsWith($skillRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { $relative = 'skill\' + $file.path.Substring($skillRoot.Length + 1) }
    else { $relative = 'hook\' + $file.path.Substring($hookRoot.Length + 1) }
    $backupPath = Assert-Within (Join-Path $backupRoot $relative) $backupRoot
    [IO.Directory]::CreateDirectory((Split-Path -Parent $backupPath)) | Out-Null
    [IO.File]::WriteAllBytes($backupPath, [IO.File]::ReadAllBytes($file.path))
    if ((Hash-File $backupPath) -ne $file.sha256) { throw 'Backup verification failed. The installed files were not changed.' }
    $backupFiles += $file.path
}
if ($receipt) { [IO.File]::WriteAllBytes((Join-Path $backupRoot 'install-receipt.json'), [IO.File]::ReadAllBytes($receiptPath)); $backupFiles += $receiptPath }
[IO.File]::WriteAllText((Join-Path $backupRoot 'backup-manifest.json'), (@{ createdAtUtc = [DateTime]::UtcNow.ToString('o'); originalFiles = @($backupFiles) } | ConvertTo-Json -Depth 20), $utf8)

$priorBackups = @()
if ($receipt) { $backupsValue = Property $receipt 'backups'; $priorBackups = @($backupsValue | Where-Object { $null -ne $_ }) }
$installId = if ($receipt) { Property $receipt 'installId' } else { [guid]::NewGuid().ToString() }
$newReceipt = [pscustomobject]@{
    schemaVersion = 1; installId = $installId; installedAtUtc = [DateTime]::UtcNow.ToString('o')
    skillRoot = $skillRoot; hookRoot = $hookRoot; configPath = $configPath; pythonExe = $python; command = $ownedCommand
    files = @($copyItems | ForEach-Object { [pscustomobject]@{ path = $_.path; sha256 = $_.sha256 } })
    backups = @($priorBackups + $backupRoot)
}
$receiptText = ($newReceipt | ConvertTo-Json -Depth 30) + "`n"
$null = Json-Object $receiptText 'The new installation receipt'
$mutations = New-Object System.Collections.ArrayList
try {
    # Recheck observations immediately before the transaction to avoid stale config writes.
    if ($null -eq $configBefore) {
        if (Test-Path -LiteralPath $configPath) { throw 'The hooks configuration appeared during installation. Retry after reviewing it.' }
    } elseif (-not (Test-Path -LiteralPath $configPath -PathType Leaf) -or [Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath)) -cne [Convert]::ToBase64String($configBefore)) { throw 'The hooks configuration changed during installation. No merged configuration was written.' }
    foreach ($file in $oldManifest) { if ((Hash-File $file.path) -ne $file.sha256) { throw 'An installed file changed during installation.' } }
    foreach ($item in $changedCopies) {
        $prior = $null
        if (Test-Path -LiteralPath $item.path) { $prior = [IO.File]::ReadAllBytes($item.path) }
        $bytes = [IO.File]::ReadAllBytes($item.source)
        Atomic-Bytes $item.path $bytes
        $null = $mutations.Add([pscustomobject]@{ path = $item.path; prior = $prior; after = $item.sha256; removed = $false })
        if ((Hash-File $item.path) -ne $item.sha256) { throw 'Installed file verification failed.' }
    }
    foreach ($item in $staleItems) {
        $prior = [IO.File]::ReadAllBytes($item.path)
        $null = Assert-Within $item.path $(if ($item.path.StartsWith($skillRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { $skillRoot } else { $hookRoot })
        Remove-Item -LiteralPath $item.path -Force
        $null = $mutations.Add([pscustomobject]@{ path = $item.path; prior = $prior; after = $null; removed = $true })
    }
    if ($configChanged) {
        Atomic-Bytes $configPath ($utf8.GetBytes($configAfterText))
        $null = $mutations.Add([pscustomobject]@{ path = $configPath; prior = $configBefore; after = Hash-File $configPath; removed = $false })
    }
    $priorReceipt = if ($receipt) { [IO.File]::ReadAllBytes($receiptPath) } else { $null }
    Atomic-Bytes $receiptPath ($utf8.GetBytes($receiptText))
    $null = $mutations.Add([pscustomobject]@{ path = $receiptPath; prior = $priorReceipt; after = Hash-File $receiptPath; removed = $false })
    $installedConfig = Json-Object ([IO.File]::ReadAllText($configPath)) 'The installed hooks configuration'
    Validate-Hooks $installedConfig
    if ((Hook-Matches $installedConfig $ownedCommand).Count -ne 1) { throw 'Installed hook verification failed.' }
} catch {
    $failure = $_
    for ($index = $mutations.Count - 1; $index -ge 0; $index--) {
        $change = $mutations[$index]
        try {
            if ($change.removed) {
                if (-not (Test-Path -LiteralPath $change.path)) { Atomic-Bytes $change.path $change.prior }
                else { Write-Warning "Rollback preserved a concurrently created file: $($change.path)" }
            } elseif ((Test-Path -LiteralPath $change.path -PathType Leaf) -and (Hash-File $change.path) -eq $change.after) {
                if ($null -eq $change.prior) { Remove-Item -LiteralPath $change.path -Force }
                else { Atomic-Bytes $change.path $change.prior }
            } else { Write-Warning "Rollback preserved a concurrently modified file: $($change.path)" }
        } catch { Write-Warning "Rollback needs manual review for $($change.path). The verified backup is at $backupRoot." }
    }
    throw $failure
}
Write-Host "Super Prompt was installed. Backup: $backupRoot"
Write-Host 'Complete the native hook review and trust flow before using the hook. The installer did not change trust or default permissions.'
return [pscustomobject]@{ status = 'installed'; skillRoot = $skillRoot; hookRoot = $hookRoot; backup = $backupRoot }
