[CmdletBinding()]
param([string]$PythonExe, [switch]$KeepFixtures)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$installer = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\install.ps1'
$uninstaller = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\uninstall.ps1'
$realPackage = Split-Path -Parent $PSScriptRoot
$fixtureBase = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot ('.fixtures\' + [guid]::NewGuid().ToString('N').Substring(0, 16))))
[IO.Directory]::CreateDirectory($fixtureBase) | Out-Null
$passed = New-Object System.Collections.ArrayList

function Assert-True($Condition, [string]$Message) { if (-not $Condition) { throw "Assertion failed: $Message" } }
function Write-Fixture([string]$Path, [string]$Text) {
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}
function Hash-File([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Expect-Failure([scriptblock]$Operation, [string]$Pattern) {
    $failed = $false
    try { $null = & $Operation } catch { $failed = $true; Assert-True ($_.Exception.Message -match $Pattern) "Failure should mention $Pattern" }
    Assert-True $failed 'Operation must reject the fixture.'
}
function Case([string]$Name, [scriptblock]$Operation) {
    & $Operation
    $null = $passed.Add($Name)
    Write-Host "PASS: $Name"
}
function New-Fixture([string]$Name) {
    $base = Join-Path $fixtureBase $Name
    $package = Join-Path $base 'Portable package with spaces'
    $profile = Join-Path $base 'Fake user with spaces'
    $codex = Join-Path $base 'Custom Codex home with spaces'
    # Test the complete real package and dispatcher, while all installation targets remain disposable.
    [IO.Directory]::CreateDirectory((Join-Path $package 'skills')) | Out-Null
    [IO.Directory]::CreateDirectory((Join-Path $package 'hooks')) | Out-Null
    Copy-Item -LiteralPath (Join-Path $realPackage 'skills\super-prompt') -Destination (Join-Path $package 'skills') -Recurse
    Copy-Item -LiteralPath (Join-Path $realPackage 'hooks\super_prompt.py') -Destination (Join-Path $package 'hooks\super_prompt.py')
    return [pscustomobject]@{
        package = $package; profile = $profile; codex = $codex
        skill = Join-Path $profile '.agents\skills\super-prompt'
        hook = Join-Path $codex 'hooks\super-prompt'
        config = Join-Path $codex 'hooks.json'
        receipt = Join-Path $codex 'hooks\super-prompt\install-receipt.json'
    }
}
function Install-Fixture($Fixture, [switch]$DryRun) {
    $arguments = @{ PackageRoot = $Fixture.package; UserProfileRoot = $Fixture.profile; CodexHome = $Fixture.codex; DryRun = $DryRun }
    if ($PythonExe) { $arguments.PythonExe = $PythonExe }
    return & $installer @arguments
}
function Uninstall-Fixture($Fixture, [switch]$DryRun) { return & $uninstaller -UserProfileRoot $Fixture.profile -CodexHome $Fixture.codex -DryRun:$DryRun }
function Count-Owned($Config, [string]$Command) {
    $count = 0
    foreach ($group in $Config.hooks.UserPromptSubmit) { foreach ($hook in $group.hooks) { if ($hook.command -ceq $Command) { $count++ } } }
    return $count
}

function Invoke-NativeHook([string]$Command) {
    $shell = Get-Command -Name pwsh -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $shell.Source
    $start.Arguments = '-NoLogo -NoProfile -NonInteractive -Command "' + $Command + '"'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $start
    try {
        $null = $process.Start()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.WriteLine('{"hook_event_name":"UserPromptSubmit","prompt":"Super prompt: Native shell regression"}')
        $process.StandardInput.Close()
        Assert-True ($process.WaitForExit(5000)) 'Native command completes within hook timeout.'
        return [pscustomobject]@{ exitCode = $process.ExitCode; output = $outputTask.GetAwaiter().GetResult(); error = $errorTask.GetAwaiter().GetResult() }
    } finally {
        if (-not $process.HasExited) { $process.Kill() }
        $process.Dispose()
    }
}

function Set-LegacyOwnedReceipt($Fixture, [switch]$WindowsOverride) {
    $receipt = Get-Content -LiteralPath $Fixture.receipt -Raw | ConvertFrom-Json
    $legacy = '"' + $receipt.pythonExe + '" "' + (Join-Path $Fixture.hook 'super_prompt.py') + '" --skill-root "' + $Fixture.skill + '"'
    $config = Get-Content -LiteralPath $Fixture.config -Raw | ConvertFrom-Json
    foreach ($group in $config.hooks.UserPromptSubmit) {
        foreach ($entry in $group.hooks) {
            if ($entry.command -ceq $receipt.command) {
                $entry.command = $legacy
                if ($WindowsOverride) { $entry | Add-Member -NotePropertyName commandWindows -NotePropertyValue $legacy }
            }
        }
    }
    $receipt.command = $legacy
    Write-Fixture $Fixture.config ($config | ConvertTo-Json -Depth 30)
    Write-Fixture $Fixture.receipt ($receipt | ConvertTo-Json -Depth 30)
    return $legacy
}

try {
    Case 'Dry run creates no target directories or backups' {
        $f = New-Fixture 'dry run'
        $result = Install-Fixture $f -DryRun
        Assert-True ($result.status -eq 'dry-run') 'Dry run status.'
        Assert-True (-not (Test-Path -LiteralPath $f.profile)) 'Fake user tree must remain absent.'
        Assert-True (-not (Test-Path -LiteralPath $f.codex)) 'Fake Codex tree must remain absent.'
    }
    Case 'Install with spaces preserves unrelated hooks and trust and creates verified backup' {
        $f = New-Fixture 'preservation'
        $original = @{
            trust = @{ humanReviewed = $false }; defaultPermissions = 'preserve-fixture-value'
            hooks = @{
                UserPromptSubmit = @(@{ matcher = 'fixture-only'; hooks = @(@{ type = 'command'; command = 'fixture-unrelated-command'; timeout = 12; async = $true }) })
                SessionStart = @(@{ hooks = @(@{ type = 'command'; command = 'fixture-session-command' }) })
            }
        } | ConvertTo-Json -Depth 20
        Write-Fixture $f.config $original
        $beforeHash = Hash-File $f.config
        $result = Install-Fixture $f
        Assert-True ($result.status -eq 'installed') 'Installed status.'
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        $receipt = Get-Content -LiteralPath $f.receipt -Raw | ConvertFrom-Json
        Assert-True ($config.defaultPermissions -eq 'preserve-fixture-value') 'Default permissions preserved.'
        Assert-True (-not $config.trust.humanReviewed) 'Trust not granted.'
        Assert-True ($config.hooks.SessionStart[0].hooks[0].command -eq 'fixture-session-command') 'Unrelated event preserved.'
        Assert-True ($config.hooks.UserPromptSubmit[0].matcher -eq 'fixture-only') 'Unrelated matcher preserved.'
        Assert-True ($config.hooks.UserPromptSubmit[0].hooks[0].async) 'Unrelated async hook preserved.'
        Assert-True ((Count-Owned $config $receipt.command) -eq 1) 'Exactly one owned hook.'
        $owned = $config.hooks.UserPromptSubmit[-1]
        Assert-True ($null -eq $owned.PSObject.Properties['matcher']) 'Owned group has no matcher.'
        Assert-True ($null -eq $owned.hooks[0].PSObject.Properties['async']) 'Owned hook is synchronous.'
        Assert-True ($owned.hooks[0].timeout -eq 5 -and $owned.hooks[0].statusMessage -eq 'Preparing Super Prompt') 'Owned timeout and status.'
        Assert-True ($receipt.command.StartsWith("& '") -and $receipt.command.Contains(' --skill-root ')) 'PowerShell call operator and literal command arguments.'
        Assert-True ((Hash-File (Join-Path $result.backup 'hooks.json')) -eq $beforeHash) 'Backup matches prior config bytes.'
        foreach ($file in $receipt.files) { Assert-True ((Hash-File $file.path) -eq $file.sha256) 'Owned copied file hash.' }
        $script:preservedFixture = $f
    }
    Case 'Actual native PowerShell command handles spaces apostrophes and literal special characters' {
        $f = New-Fixture 'User''s $x % `t'
        $null = Install-Fixture $f
        $receipt = Get-Content -LiteralPath $f.receipt -Raw | ConvertFrom-Json
        Assert-True ($receipt.command.Contains("User''s")) 'Apostrophes are doubled in PowerShell literals.'
        $launch = Invoke-NativeHook $receipt.command
        Assert-True ($launch.exitCode -eq 0) 'Installed hook command launches through native shell.'
        $response = $launch.output | ConvertFrom-Json
        Assert-True ($response.hookSpecificOutput.hookEventName -eq 'UserPromptSubmit') 'Hook returns native event output.'
        Assert-True ($response.hookSpecificOutput.additionalContext.Contains('Selected mode: standard.')) 'Hook routes standard mode.'
        Assert-True ($response.hookSpecificOutput.additionalContext.Contains((Join-Path $f.skill 'SKILL.md'))) 'Literal paths are preserved through the shell.'
    }
    Case 'Owned legacy command migrates once and preserves unrelated config and Windows override' {
        $f = New-Fixture 'owned legacy migration'
        Write-Fixture $f.config '{"trust":{"humanReviewed":false},"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"fixture-unrelated-command"}]}]}}'
        $null = Install-Fixture $f
        $legacy = Set-LegacyOwnedReceipt $f -WindowsOverride
        $legacyConfigHash = Hash-File $f.config
        $result = Install-Fixture $f
        Assert-True ($result.status -eq 'installed') 'Legacy migration installs the corrected command.'
        Assert-True ((Hash-File (Join-Path $result.backup 'hooks.json')) -eq $legacyConfigHash) 'Legacy config backed up before migration.'
        $receipt = Get-Content -LiteralPath $f.receipt -Raw | ConvertFrom-Json
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        Assert-True ($receipt.command.StartsWith("& '") -and $receipt.command -cne $legacy) 'Receipt migrated to exact PowerShell form.'
        Assert-True ((Count-Owned $config $legacy) -eq 0 -and (Count-Owned $config $receipt.command) -eq 1) 'Exactly one corrected hook and no legacy duplicate.'
        Assert-True ($config.hooks.UserPromptSubmit[0].hooks[0].command -eq 'fixture-unrelated-command') 'Unrelated config preserved.'
        Assert-True (-not $config.trust.humanReviewed) 'Migration does not grant trust.'
        Assert-True ($config.hooks.UserPromptSubmit[-1].hooks[0].commandWindows -ceq $receipt.command) 'Exact owned Windows override migrated too.'
        $launch = Invoke-NativeHook $config.hooks.UserPromptSubmit[-1].hooks[0].commandWindows
        Assert-True ($launch.exitCode -eq 0) 'Migrated Windows command works through native shell.'
        $second = Install-Fixture $f
        Assert-True ($second.status -eq 'unchanged') 'Second migrated installation is idempotent.'
    }
    Case 'Uninstaller accepts and removes exact receipt-owned legacy command' {
        $f = New-Fixture 'legacy removal'
        $null = Install-Fixture $f
        $legacy = Set-LegacyOwnedReceipt $f
        $result = Uninstall-Fixture $f
        Assert-True ($result.status -eq 'removed') 'Legacy receipt removal accepted.'
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        Assert-True ((Count-Owned $config $legacy) -eq 0) 'Exact legacy owned entry removed.'
        Assert-True (-not (Test-Path -LiteralPath $f.skill)) 'Unchanged legacy-owned files removed.'
    }
    Case 'Reinstall is idempotent and preserves byte-identical configuration and receipt' {
        $f = $script:preservedFixture
        $configHash = Hash-File $f.config
        $receiptHash = Hash-File $f.receipt
        $backupCount = @(Get-ChildItem -LiteralPath (Join-Path $f.codex 'backups\super-prompt') -Directory).Count
        $result = Install-Fixture $f
        Assert-True ($result.status -eq 'unchanged') 'No-op reinstall status.'
        Assert-True ((Hash-File $f.config) -eq $configHash) 'Config unchanged.'
        Assert-True ((Hash-File $f.receipt) -eq $receiptHash) 'Receipt unchanged.'
        Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $f.codex 'backups\super-prompt') -Directory).Count -eq $backupCount) 'No needless backup.'
    }
    Case 'Update backs up prior owned files and removes stale owned resources' {
        $f = New-Fixture 'update'
        Write-Fixture (Join-Path $f.package 'skills\super-prompt\references\old.txt') 'Owned old resource'
        $null = Install-Fixture $f
        $priorHash = Hash-File (Join-Path $f.skill 'SKILL.md')
        Remove-Item -LiteralPath (Join-Path $f.package 'skills\super-prompt\references\old.txt') -Force
        Write-Fixture (Join-Path $f.package 'skills\super-prompt\SKILL.md') "---`nname: super-prompt`ndescription: Updated synthetic fixture`n---`n# Updated`n"
        $result = Install-Fixture $f
        Assert-True ($result.status -eq 'installed') 'Updated installation.'
        Assert-True ((Hash-File (Join-Path $result.backup 'skill\SKILL.md')) -eq $priorHash) 'Prior installed skill backup.'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $f.skill 'references\old.txt'))) 'Stale owned resource removed.'
        $receipt = Get-Content -LiteralPath $f.receipt -Raw | ConvertFrom-Json
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        Assert-True ((Count-Owned $config $receipt.command) -eq 1) 'No duplicate after update.'
    }
    Case 'Uninstall dry run preserves all bytes' {
        $f = $script:preservedFixture
        $before = @($f.config, $f.receipt, (Join-Path $f.skill 'SKILL.md')) | ForEach-Object { Hash-File $_ }
        $result = Uninstall-Fixture $f -DryRun
        $after = @($f.config, $f.receipt, (Join-Path $f.skill 'SKILL.md')) | ForEach-Object { Hash-File $_ }
        Assert-True ($result.status -eq 'dry-run') 'Removal dry run.'
        Assert-True (($before -join ',') -eq ($after -join ',')) 'Dry run preserves bytes.'
    }
    Case 'Uninstall removes only owned entry and files and preserves user additions' {
        $f = $script:preservedFixture
        $receipt = Get-Content -LiteralPath $f.receipt -Raw | ConvertFrom-Json
        Write-Fixture (Join-Path $f.skill 'user-note.txt') 'Preserve this user addition'
        $result = Uninstall-Fixture $f
        Assert-True ($result.status -eq 'removed') 'Removed status.'
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        Assert-True ((Count-Owned $config $receipt.command) -eq 0) 'Owned entry removed.'
        Assert-True ($config.hooks.UserPromptSubmit[0].hooks[0].command -eq 'fixture-unrelated-command') 'Unrelated submit hook kept.'
        Assert-True ($config.hooks.SessionStart[0].hooks[0].command -eq 'fixture-session-command') 'Other event kept.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.skill 'user-note.txt')) 'User-added file kept.'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $f.skill 'SKILL.md'))) 'Owned skill removed.'
        Assert-True (-not (Test-Path -LiteralPath $f.hook)) 'Empty owned hook directory removed.'
    }
    Case 'Modified owned files block update and survive uninstall' {
        $f = New-Fixture 'modified files'
        $null = Install-Fixture $f
        $skillPath = Join-Path $f.skill 'SKILL.md'
        Write-Fixture $skillPath 'User-modified skill content'
        $modifiedHash = Hash-File $skillPath
        $configHash = Hash-File $f.config
        Expect-Failure { Install-Fixture $f } 'modified'
        Assert-True ((Hash-File $f.config) -eq $configHash) 'Blocked update does not alter config.'
        $result = Uninstall-Fixture $f
        Assert-True ($result.status -eq 'partially-removed') 'Partial removal reported.'
        Assert-True ((Hash-File $skillPath) -eq $modifiedHash) 'Modified skill preserved.'
        Assert-True (Test-Path -LiteralPath $f.receipt) 'Receipt kept for preserved owned file.'
    }
    Case 'Modified command preserves still-referenced hook files' {
        $f = New-Fixture 'modified command'
        $null = Install-Fixture $f
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        $config.hooks.UserPromptSubmit[0].hooks[0].command += ' --user-modified'
        Write-Fixture $f.config ($config | ConvertTo-Json -Depth 20)
        $configHash = Hash-File $f.config
        $result = Uninstall-Fixture $f
        Assert-True ($result.status -eq 'partially-removed') 'Referenced file preservation reported.'
        Assert-True ((Hash-File $f.config) -eq $configHash) 'Modified command config preserved byte-for-byte.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.hook 'super_prompt.py')) 'Hook referenced by modified entry preserved.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.skill 'references\routes.json')) 'Required skill resources preserved with referenced hook.'
    }
    Case 'Unknown commandWindows reference preserves all required installation resources' {
        $f = New-Fixture 'Windows reference'
        $null = Install-Fixture $f
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        $unknown = [pscustomobject]@{ hooks = @([pscustomobject]@{ type = 'command'; command = 'unrelated-platform-command'; commandWindows = '"' + (Join-Path $f.hook 'super_prompt.py') + '" --user-owned' }) }
        $config.hooks.UserPromptSubmit += $unknown
        Write-Fixture $f.config ($config | ConvertTo-Json -Depth 30)
        $result = Uninstall-Fixture $f
        Assert-True ($result.status -eq 'partially-removed') 'Unknown Windows reference preserved.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.skill 'SKILL.md')) 'Skill preserved for unknown Windows hook.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.skill 'references\handoff.md')) 'Handoff resource preserved.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.hook 'super_prompt.py')) 'Hook preserved.'
        $after = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        Assert-True ($after.hooks.UserPromptSubmit.Count -eq 1) 'Only exact owned handler removed.'
        Assert-True ($after.hooks.UserPromptSubmit[0].hooks[0].commandWindows -eq $unknown.hooks[0].commandWindows) 'Unknown Windows handler unchanged.'
    }
    Case 'Incomplete resources and invalid routing fail package preflight without target writes' {
        $f = New-Fixture 'missing handoff'
        Remove-Item -LiteralPath (Join-Path $f.package 'skills\super-prompt\references\handoff.md') -Force
        Expect-Failure { Install-Fixture $f } 'missing'
        Assert-True (-not (Test-Path -LiteralPath $f.profile)) 'Missing resources create no profile target.'
        Assert-True (-not (Test-Path -LiteralPath $f.codex)) 'Missing resources create no Codex target.'
        $badRoutes = New-Fixture 'invalid routing'
        Write-Fixture (Join-Path $badRoutes.package 'skills\super-prompt\references\routes.json') '{"modes":["standard","fast","autonomous","safe","review","fix"]}'
        Expect-Failure { Install-Fixture $badRoutes } 'preflight'
        Assert-True (-not (Test-Path -LiteralPath $badRoutes.profile)) 'Invalid routing creates no profile target.'
        Assert-True (-not (Test-Path -LiteralPath $badRoutes.codex)) 'Invalid routing creates no Codex target.'
    }
    Case 'Modified owned Windows override blocks update and survives removal' {
        $f = New-Fixture 'owned Windows override'
        $null = Install-Fixture $f
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        $config.hooks.UserPromptSubmit[0].hooks[0] | Add-Member -NotePropertyName commandWindows -NotePropertyValue ($config.hooks.UserPromptSubmit[0].hooks[0].command + ' --user-owned')
        Write-Fixture $f.config ($config | ConvertTo-Json -Depth 30)
        $configHash = Hash-File $f.config
        Expect-Failure { Install-Fixture $f } 'modified'
        $result = Uninstall-Fixture $f
        Assert-True ($result.status -eq 'partially-removed') 'Modified override preserved.'
        Assert-True ((Hash-File $f.config) -eq $configHash) 'Modified Windows handler preserved byte-for-byte.'
        Assert-True (Test-Path -LiteralPath (Join-Path $f.skill 'SKILL.md')) 'Skill still available to modified override.'
    }
    Case 'Matcher added to owned handler group blocks update without writes' {
        $f = New-Fixture 'owned matcher'
        $null = Install-Fixture $f
        $config = Get-Content -LiteralPath $f.config -Raw | ConvertFrom-Json
        $config.hooks.UserPromptSubmit[0] | Add-Member -NotePropertyName matcher -NotePropertyValue 'User filter'
        Write-Fixture $f.config ($config | ConvertTo-Json -Depth 30)
        $configHash = Hash-File $f.config
        Expect-Failure { Install-Fixture $f } 'matcher'
        Assert-True ((Hash-File $f.config) -eq $configHash) 'Owned matcher config preserved.'
    }
    Case 'Legacy installation blocks duplicate discovery' {
        $f = New-Fixture 'legacy collision'
        Write-Fixture (Join-Path $f.codex 'skills\super-prompt\SKILL.md') 'Existing legacy skill'
        Expect-Failure { Install-Fixture $f } 'legacy'
        Assert-True (-not (Test-Path -LiteralPath $f.skill)) 'No duplicate skill created.'
        Assert-True (-not (Test-Path -LiteralPath $f.config)) 'No hook config created.'
    }
    Case 'Unowned installation is not overwritten' {
        $f = New-Fixture 'unowned collision'
        Write-Fixture (Join-Path $f.skill 'SKILL.md') 'Unowned skill'
        Expect-Failure { Install-Fixture $f } 'ownership receipt'
        Assert-True ([IO.File]::ReadAllText((Join-Path $f.skill 'SKILL.md')) -eq 'Unowned skill') 'Unowned content preserved.'
    }
    Case 'Corrupt hooks JSON and invalid hook topology fail before writes' {
        $f = New-Fixture 'corrupt config'
        Write-Fixture $f.config '{broken'
        $hash = Hash-File $f.config
        Expect-Failure { Install-Fixture $f } 'valid JSON'
        Assert-True ((Hash-File $f.config) -eq $hash) 'Corrupt config preserved.'
        Assert-True (-not (Test-Path -LiteralPath $f.skill)) 'No partial installation.'
        Write-Fixture $f.config '{"hooks":{"UserPromptSubmit":{"hooks":[]}}}'
        Expect-Failure { Install-Fixture $f } 'array'
        Assert-True (-not (Test-Path -LiteralPath $f.hook)) 'No hook writes for invalid topology.'
    }
    Case 'Corrupt config blocks uninstall without deleting installed files' {
        $f = New-Fixture 'corrupt uninstall'
        $null = Install-Fixture $f
        Write-Fixture $f.config '{broken'
        $skillHash = Hash-File (Join-Path $f.skill 'SKILL.md')
        Expect-Failure { Uninstall-Fixture $f } 'valid JSON'
        Assert-True ((Hash-File (Join-Path $f.skill 'SKILL.md')) -eq $skillHash) 'Owned file preserved on invalid config.'
    }
    Case 'Tampered receipt paths cannot remove files outside exact owned roots' {
        $f = New-Fixture 'tampered receipt'
        $null = Install-Fixture $f
        $outside = Join-Path $f.profile 'outside-owned-root.txt'
        Write-Fixture $outside 'Do not delete'
        $receipt = Get-Content -LiteralPath $f.receipt -Raw | ConvertFrom-Json
        $receipt.files[0].path = $outside
        $receipt.files[0].sha256 = (Hash-File $outside).ToLowerInvariant()
        Write-Fixture $f.receipt ($receipt | ConvertTo-Json -Depth 30)
        $configHash = Hash-File $f.config
        Expect-Failure { Uninstall-Fixture $f } 'outside'
        Assert-True (Test-Path -LiteralPath $outside) 'Outside file preserved.'
        Assert-True ((Hash-File $f.config) -eq $configHash) 'Config unchanged on tampered receipt.'
    }
    Write-Host "Installation fixture tests passed: $($passed.Count). No production profile or configuration was used."
    [pscustomobject]@{ passed = $passed.Count; cases = @($passed); productionTouched = $false }
} finally {
    if (-not $KeepFixtures -and (Test-Path -LiteralPath $fixtureBase)) {
        $approvedParent = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '.fixtures')).TrimEnd('\', '/')
        $resolvedTarget = (Resolve-Path -LiteralPath $fixtureBase).Path.TrimEnd('\', '/')
        if (-not $resolvedTarget.StartsWith($approvedParent + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture cleanup target is outside the test fixture directory.' }
        Remove-Item -LiteralPath $resolvedTarget -Recurse -Force
    } elseif ($KeepFixtures) { Write-Host "Fixture files retained at $fixtureBase" }
}
