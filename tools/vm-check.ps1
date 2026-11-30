<#
.SYNOPSIS
    Run an automatic check inside the Flirps OS test VM and save the results.

.DESCRIPTION
    Needs a VM installed with: tools\vmware-test.ps1 -AutoPassword -NoScreenshots

    1. Goes back to the newest "Flirps installed" snapshot, so every check starts clean.
    2. With -Sync, copies in your changed files under dotfiles/ (no reinstall needed).
    3. Logs in to the desktop and runs tools/checks/<Check>.sh there.
    4. Saves results.txt, screenshots and logs in <VmDir>\checks\<date>-<Check>\, then shuts down.

    Anything changed in the VM since that snapshot is lost. It refuses to touch a running VM
    unless you pass -StopRunning. The VM runs without a window.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\vm-check.ps1 -Check caffeine
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]+$')][string]$Check,
    [string]$VmDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Virtual Machines\Flirps-Test'),
    [string]$User  = 'flirps',
    [int]$Minutes  = 15,        # give up on the check after this long
    [switch]$Sync,
    [switch]$StopRunning
)
$ErrorActionPreference = 'Stop'

$Repo   = Split-Path $PSScriptRoot -Parent
$Vmx    = Join-Path $VmDir "$(Split-Path $VmDir -Leaf).vmx"
$Script = Join-Path $PSScriptRoot "checks\$Check.sh"
$PwFile = Join-Path $VmDir 'test-password.txt'
$Out    = Join-Path $VmDir "checks\$(Get-Date -Format 'yyyy-MM-dd-HHmmss')-$Check"

if (-not (Test-Path $Script)) { throw "No such check: $Script" }
if (-not (Test-Path $Vmx))    { throw "No test VM at $Vmx. Run tools\vmware-test.ps1 -AutoPassword first." }
if (-not (Test-Path $PwFile)) { throw "No $PwFile. Install the VM with tools\vmware-test.ps1 -AutoPassword first." }

$vmwareDir = $null
foreach ($key in 'HKLM:\SOFTWARE\WOW6432Node\VMware, Inc.\VMware Workstation', 'HKLM:\SOFTWARE\VMware, Inc.\VMware Workstation') {
    if (Test-Path $key) { $vmwareDir = (Get-ItemProperty $key).InstallPath; if ($vmwareDir) { break } }
}
if (-not $vmwareDir) { $vmwareDir = 'C:\Program Files\VMware\VMware Workstation' }
$vmrun = Join-Path $vmwareDir 'vmrun.exe'
if (-not (Test-Path $vmrun)) { throw "VMware Workstation not found (looked for $vmrun)." }

$Auth = @('-gu', $User, '-gp', [IO.File]::ReadAllText($PwFile).Trim())

function Say($msg) { Write-Host "`n==> $msg" -ForegroundColor Magenta }
function Vm([string[]]$Cmd, [switch]$Guest, [switch]$NoThrow) {
    $a = @(); if ($Guest) { $a = $Auth }
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $text = & $vmrun -T ws @a @Cmd 2>&1 | Out-String
    $code = $LASTEXITCODE
    $ErrorActionPreference = $old
    if ($NoThrow) { return ($code -eq 0) }
    if ($code -ne 0) { throw "vmrun $($Cmd[0]) failed: $($text.Trim())" }
}
# Start the VM without a window: no pop-ups to answer, and no mouse to disturb the idle checks.
# Not through Vm, whose output pipe VMware could keep open.
function Start-Vm {
    $p = Start-Process -FilePath $vmrun -ArgumentList "-T ws start `"$Vmx`" nogui" -WindowStyle Hidden -PassThru
    $null = $p.Handle      # keeps the exit code readable
    if (-not $p.WaitForExit(120000)) { throw 'vmrun start did not finish within 2 minutes.' }
    if ($p.ExitCode -ne 0) { throw "vmrun start failed (exit code $($p.ExitCode))." }
}
function Test-Running { @(& $vmrun list) -contains $Vmx }
function Copy-Text([string]$Src, [string]$Dest) {     # with Linux line endings
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, ([IO.File]::ReadAllText($Src) -replace "`r`n", "`n"))
    try { Vm @('CopyFileFromHostToGuest', $Vmx, $tmp, $Dest) -Guest } finally { Remove-Item $tmp }
}
function Run([string]$Cmd, [switch]$NoWait, [switch]$NoThrow) {     # in the desktop session
    $tmp = [IO.Path]::GetTempFileName()
    [IO.File]::WriteAllText($tmp, "$Cmd`n")
    try {
        if (-not (Vm @('CopyFileFromHostToGuest', $Vmx, $tmp, '/tmp/flirps-cmd.sh') -Guest -NoThrow)) {
            if ($NoThrow) { return }
            throw 'Copying a command into the VM failed.'
        }
    } finally { Remove-Item $tmp }
    $c = @('runProgramInGuest', $Vmx); if ($NoWait) { $c += '-noWait' }
    Vm ($c + @('/bin/bash', '/tmp/vm-session.sh', 'bash', '/tmp/flirps-cmd.sh')) -Guest -NoThrow:$NoThrow | Out-Null
}

# --- A clean start --------------------------------------------------------------
if (Test-Running) {
    if (-not $StopRunning) { throw 'The test VM is running. Shut it down, or pass -StopRunning (its changes are lost).' }
    Vm @('stop', $Vmx, 'hard'); Start-Sleep 3
}
$snap = @(& $vmrun -T ws listSnapshots $Vmx) | Where-Object { $_ -match '^\s*Flirps installed' } | Select-Object -Last 1
if (-not $snap) { throw "The VM has no 'Flirps installed' snapshot." }
$snap = $snap.Trim()
Say "Going back to: $snap"
Vm @('revertToSnapshot', $Vmx, $snap)
Start-Vm

$end = (Get-Date).AddSeconds(300)
# (without a window, VMware never reports the tools as "running", so try a real command)
while (-not (Vm @('runProgramInGuest', $Vmx, '/usr/bin/true') -Guest -NoThrow)) {
    if ((Get-Date) -gt $end) { throw "VMware guest tools didn't start in the VM." }
    Start-Sleep 3
}
Start-Sleep 10
New-Item -ItemType Directory -Force $Out | Out-Null

$done = $false
$results = Join-Path $Out 'results.txt'
try {
    Copy-Text (Join-Path $PSScriptRoot 'vm-session.sh')  /tmp/vm-session.sh
    Copy-Text (Join-Path $PSScriptRoot 'vm-diagnose.sh') /tmp/vm-diagnose.sh
    Copy-Text $Script /tmp/flirps-check.sh

    if ($Sync) {
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $changed = @(git -C $Repo status --porcelain --untracked-files=all -- dotfiles | ForEach-Object { $_.Substring(3) } | Where-Object { Test-Path (Join-Path $Repo $_) -PathType Leaf })
        $ErrorActionPreference = $old
        foreach ($p in $changed) { Copy-Text (Join-Path $Repo $p) "/home/$User/flirps-os/$p" }
        Write-Host "Copied $($changed.Count) changed file(s) into the VM."
    }

    Say 'Logging in to the desktop'
    Vm @('runProgramInGuest', $Vmx, '/usr/bin/sudo', '/usr/local/bin/flirps-showcase', 'login') -Guest
    $ready = Join-Path $Out 'ready'
    $end = (Get-Date).AddSeconds(120)
    do {
        Start-Sleep 3
        Run 'rm -f /tmp/flirps-ready; qs -c panels ipc call launcher close && touch /tmp/flirps-ready' -NoThrow
        $up = Vm @('CopyFileFromGuestToHost', $Vmx, '/tmp/flirps-ready', $ready) -Guest -NoThrow
    } until ($up -or (Get-Date) -gt $end)
    Remove-Item $ready -ErrorAction SilentlyContinue
    if (-not $up) { throw "The desktop shell didn't come up." }
    Start-Sleep 15      # let the first-login work settle

    Say "Running the $Check check (up to $Minutes minutes). The VM has no window."
    Run 'rm -rf /tmp/flirps-check; mkdir /tmp/flirps-check; bash /tmp/flirps-check.sh >/tmp/flirps-check/results.txt 2>/tmp/flirps-check/errors.txt; echo "CHECK=finished" >>/tmp/flirps-check/results.txt' -NoWait
    $shown = 0
    $end = (Get-Date).AddMinutes($Minutes)
    while (-not $done -and (Get-Date) -lt $end) {
        Start-Sleep 2
        if (-not (Vm @('CopyFileFromGuestToHost', $Vmx, '/tmp/flirps-check/results.txt', $results) -Guest -NoThrow)) { continue }
        $lines = @(Get-Content $results)
        while ($shown -lt $lines.Count) {
            $l = $lines[$shown]; $shown++
            if ($l -match '^SHOT=([a-z0-9-]+)$') { Vm @('captureScreen', $Vmx, (Join-Path $Out "$($Matches[1]).png")) -Guest -NoThrow | Out-Null }
            elseif ($l -eq 'CHECK=finished') { $done = $true }
            elseif ($l) { Write-Host $l }
        }
    }
    if (-not $done) { Write-Warning "The check didn't finish in $Minutes minutes." }
} finally {
    foreach ($f in 'errors.txt', 'dispatch.txt') {
        Vm @('CopyFileFromGuestToHost', $Vmx, "/tmp/flirps-check/$f", (Join-Path $Out $f)) -Guest -NoThrow | Out-Null
    }
    Run 'timeout 60 bash /tmp/vm-diagnose.sh >/tmp/flirps-diag.txt 2>&1' -NoThrow
    Vm @('CopyFileFromGuestToHost', $Vmx, '/tmp/flirps-diag.txt', (Join-Path $Out 'diagnostics.txt')) -Guest -NoThrow | Out-Null
    if ((Test-Running) -and -not (Vm @('stop', $Vmx, 'soft') -NoThrow)) { Vm @('stop', $Vmx, 'hard') -NoThrow | Out-Null }
}
if (-not $done) { exit 2 }
$fails = @(Get-Content $results | Where-Object { $_ -match '^FAIL' }).Count
$pass  = @(Get-Content $results | Where-Object { $_ -match '^PASS' }).Count
Say "$pass passed, $fails failed. Saved in $Out"
if ($fails -or -not $pass) { exit 1 }
