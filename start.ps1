param(
    # Also open the ROM and load the newest autosave (bot\autosaves\play_autosave_*.State) -
    # after a crash; Start in the launcher is still pressed by hand.
    [switch]$Resume,
    # A savestate to load instead of the newest autosave (implies -Resume).
    [string]$State = ""
)
# The 24/7 stream bot: BizHawk 2.11.1 (in BizHawk\ next to this file) with the
# stream launcher loaded, plus the --url_post/--url_get flags BizHawk needs
# before Lua may send anything over HTTP (the overlay relay on port 5012).
#
# Started through WMI (Win32_Process.Create), never as a child of whoever runs
# this: a program started from another program's Windows job is closed with it
# (an app's update or a closed terminal takes everything it started along).
# Started this way BizHawk belongs to no job and no program - only its own
# window or the bot's own ending closes it.
$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$exe = Join-Path $root "BizHawk\EmuHawk.exe"
$launcher = Join-Path $root "bot\launcher.lua"
if (-not (Test-Path -LiteralPath $exe)) { Write-Host "BizHawk isn't in BizHawk\ next to this file - see the README."; exit 1 }

# (one bot at a time: two on the same stats and autosave files would spoil them)
$running = @(Get-CimInstance Win32_Process -Filter "Name='EmuHawk.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($launcher) })
if ($running.Count -gt 0) {
    Write-Host "The stream bot's BizHawk is already running (pid $($running[0].ProcessId)) - not starting a second one."
    exit 1
}

$cmd = '"' + $exe + '" --url_post=http://127.0.0.1:5012/ --url_get=http://127.0.0.1:5012/ --lua="' + $launcher + '"'
if ($Resume -or $State) {
    if (-not $State) {
        $dir = Join-Path $root "bot\autosaves"
        $newest = if (Test-Path $dir) { Get-ChildItem $dir -Filter "play_autosave_*.State" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }
        if (-not $newest) { Write-Host "No autosave in bot\autosaves - start without -Resume."; exit 1 }
        $State = $newest.FullName
    }
    # (the ROM: the newest in BizHawk's recent list - BizHawk needs a ROM to load a state)
    $config = Join-Path $root "BizHawk\config.ini"
    $recent = if (Test-Path $config) { (Get-Content -Raw $config | ConvertFrom-Json).RecentRoms.recentlist }
    $rom = if ($recent) { ($recent[0] -replace '^\*OpenRom\*', '') } else { "" }
    if (-not $rom -or -not (Test-Path -LiteralPath $rom)) { Write-Host "Couldn't find the ROM from BizHawk's recent list ($rom)."; exit 1 }
    $cmd += ' --load-state="' + $State + '" "' + $rom + '"'
    Write-Host "Loading $(Split-Path -Leaf $State) ($((Get-Item -LiteralPath $State).LastWriteTime))."
}

$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $root }
if ($r.ReturnValue -ne 0) { Write-Host "Windows didn't start BizHawk (Win32_Process.Create returned $($r.ReturnValue))."; exit 1 }
Write-Host "BizHawk started (pid $($r.ProcessId)) on its own - closing the window or the program that ran this can't close it."
