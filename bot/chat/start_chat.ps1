param(
    # node.exe - "": the dev folder's own (tools\node\node.exe), else the one on the PATH.
    [string]$Node = "",
    # The files (the launcher passes them, in logs\): the commands the bot
    # reads, the reader's state (the day's allowance, where the chat was read
    # up to), its one-line status and its log.
    [string]$Out = "",
    [string]$Settings = "",
    [string]$State = "",
    [string]$Status = "",
    [string]$LogFile = "",
    # Like the relays: the reader quits once no process with this name runs.
    [string]$ExitWhenProcessGone = "",
    # Self-healing like the relays (modules/data/relay_watch.lua): the reader
    # writes "<unix time> <pid> <version>" into this file every 2 s.
    [string]$HeartbeatFile = "",
    # Stop a copy of the reader from before first (one writing the same file).
    [switch]$Takeover
)

# Starts the YouTube chat reader (youtube_chat.js, next to this script) with
# no window and returns at once - the launcher starts it like the relays. Node itself has
# a console window; started from here it's hidden.

function Write-Log([string]$Message) {
    if (-not $LogFile) { return }
    try { Add-Content -LiteralPath $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message) -Encoding UTF8 } catch {}
}

$script = Join-Path $PSScriptRoot "youtube_chat.js"
if (-not $Out -or -not $Settings) { Write-Log "start_chat.ps1: -Out and -Settings are needed."; exit 2 }
if (-not $Node) { $Node = Join-Path $PSScriptRoot "..\..\tools\node\node.exe" }
if (-not (Test-Path -LiteralPath $Node)) {
    $found = Get-Command node.exe -ErrorAction SilentlyContinue
    if (-not $found -and $IsLinux) { $found = Get-Command node -ErrorAction SilentlyContinue }   # (Linux, the stream VPS 2026-12-16)
    if ($found) { $Node = $found.Source }
    else { Write-Log "No Node found (tools\node\node.exe, or node on the PATH) - the chat reader can't start, chat commands are off."; exit 1 }
}

if ($Takeover) {
    if ($IsLinux) {
        $old = @(Get-Process -Name node -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -and $_.CommandLine.Contains("youtube_chat.js") -and $_.CommandLine.Contains($Out) } |
            ForEach-Object { [pscustomobject]@{ ProcessId = $_.Id } })
    } else {
    $old = @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains("youtube_chat.js") -and $_.CommandLine.Contains($Out) })
    }
    foreach ($o in $old) {
        Write-Log "Stopping the chat reader before me (pid $($o.ProcessId))."
        try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch { Write-Log "Couldn't stop pid $($o.ProcessId): $_" }
    }
    if ($old.Count -gt 0) { Start-Sleep -Milliseconds 500 }
}

function Quoted([string]$s) { '"' + $s + '"' }
$list = @((Quoted $script), "--out", (Quoted $Out), "--settings", (Quoted $Settings))
if ($State) { $list += @("--state", (Quoted $State)) }
if ($Status) { $list += @("--status", (Quoted $Status)) }
if ($LogFile) { $list += @("--log", (Quoted $LogFile)) }
if ($HeartbeatFile) { $list += @("--heartbeat", (Quoted $HeartbeatFile)) }
if ($ExitWhenProcessGone) { $list += @("--exit-when-gone", $ExitWhenProcessGone) }
try {
    if ($IsLinux) { Start-Process -FilePath $Node -ArgumentList $list | Out-Null }   # (no -WindowStyle off Windows)
    else { Start-Process -FilePath $Node -ArgumentList $list -WindowStyle Hidden | Out-Null }
} catch {
    Write-Log "Couldn't start the chat reader: $_"
    exit 1
}
