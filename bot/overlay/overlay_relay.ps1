param(
    # Local port: the bot posts its messages here, and OBS loads the
    # overlay page from here (Browser Source: http://127.0.0.1:5002/).
    # Must match OVERLAY_URL in overlay.lua.
    [int]$ListenPort = 5002,

    # Like the Discord relays: when set (the launcher passes "EmuHawk"), the
    # relay quits by itself once no process with this name runs any more.
    [string]$ExitWhenProcessGone = "",

    # Where to also write what this window shows. Rotated to "<name>.old"
    # past $MaxLogBytes.
    [string]$LogFile = "",
    [long]$MaxLogBytes = 1MB,

    # Where the maintenance card's state is kept (the launcher passes one in
    # logs\), so it's still on after BizHawk - and this relay with it -
    # restarts, until the bot starts and switches it off. "": memory only.
    [string]$MaintFile = "",

    # The bot's posts as lines in a file: each new whole line is
    # read like a POST /, a few times a second. Only lines written after
    # this relay started. "": posts only.
    [string]$InboxFile = "",

    # Self-healing for a run of years: every couple of
    # seconds "<unix time> <pid> <version>" goes into this file, so the
    # launcher sees a relay that died, hung or is an old version and starts a
    # new one. "": none.
    [string]$HeartbeatFile = "",
    # Take the port over from another copy of this relay on it (an old version
    # or a hung one): that one is stopped first - only a powershell running
    # this same script on this same port.
    [switch]$Takeover
)

# The overlay relay: a tiny local web server between the bot and OBS.
#   POST /         the bot: payload=<JSON> - {"say": "..."} adds a line
#                  to the text box, {"state": {...}} replaces the state,
#                  {"maint": {"why": "..."}} / {"maint": null} switches the
#                  maintenance card on / off (maint.js; tools\maintenance.ps1)
#                  (any of them can come in one post)
#   POST /layout   editor.html's Save: writes layout.json (see Handle-SaveLayout)
#   POST /vote     a chat poll or bet for the box over the game: {"vote": {...}}
#                  or {"vote": null} (see Handle-Vote) - the editor's Test
#                  buttons; YouTube chat later
#   GET  /         pokegear.html (the radio card), for OBS's Browser Source
#   GET  /messages ?since=<id> - the lines after that id, and the state
#   GET  /<file>   another page next to this script (pokegear.html?card=...,
#                  clouds.html), or /gfx/<file> - the game graphics
# Only reachable from this PC (127.0.0.1), like the Discord relays.

function Write-Log([string]$Message) {
    Write-Host $Message
    if (-not $LogFile -or -not $Message) { return }
    try {
        Add-Content -LiteralPath $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $Message) -Encoding UTF8
        if ((Get-Item -LiteralPath $LogFile).Length -gt $MaxLogBytes) {
            Move-Item -LiteralPath $LogFile -Destination "$LogFile.old" -Force
        }
    } catch {
        # A log problem must never take the relay down with it.
    }
}

Add-Type -AssemblyName System.Web

$KeepMessages = 300    # (50 until 2026-11-11: the log shows 8-15 hours - scene.html LOG_KEEP)
$messages = New-Object System.Collections.ArrayList
$nextId = 1
# (this relay's start, in every /messages reply: the page sees a relay started
# again - with the bot - even when the line numbers happen to match; 2026-12-18)
$bootId = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$state = @{}
$vote = $null
# The maintenance card: {why, since (Unix seconds)} or $null - from the file
# if there is one (switched on before a restart).
$maint = $null
if ($MaintFile -and (Test-Path -LiteralPath $MaintFile)) {
    try { $maint = Get-Content -LiteralPath $MaintFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $maint = $null }
}

function Set-Maint($value) {
    if ($value) {
        $why = [string]$value.why
        if ($why.Length -gt 60) { $why = $why.Substring(0, 60) }
        $since = 0L
        if ($value.since) { [void][long]::TryParse([string]$value.since, [ref]$since) }
        # (on already: the time it went on stays, unless a new one is given)
        if ($since -le 0) { $since = if ($script:maint -and $script:maint.since) { [long]$script:maint.since } else { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() } }
        $script:maint = [pscustomobject]@{ why = $why; since = $since }
        Write-Log "Maintenance on: $why"
    } else {
        if ($script:maint) { Write-Log "Maintenance off." }
        $script:maint = $null
    }
    if ($MaintFile) {
        try {
            if ($script:maint) {
                [System.IO.File]::WriteAllText($MaintFile, (ConvertTo-Json $script:maint -Compress), (New-Object System.Text.UTF8Encoding($false)))
            } elseif (Test-Path -LiteralPath $MaintFile) {
                Remove-Item -LiteralPath $MaintFile -Force
            }
        } catch {
            Write-Log "Couldn't keep the maintenance state in $MaintFile ($_)"
        }
    }
}

$ContentTypes = @{
    ".html" = "text/html; charset=utf-8"; ".css" = "text/css; charset=utf-8"; ".js" = "text/javascript; charset=utf-8"
    ".png" = "image/png"; ".gif" = "image/gif"; ".webp" = "image/webp"; ".ttf" = "font/ttf"; ".woff2" = "font/woff2"
    ".json" = "application/json"; ".pal" = "text/plain; charset=utf-8"; ".rle" = "application/octet-stream"
    ".txt" = "text/plain; charset=utf-8"
}

function Send-Response($context, [int]$status, [string]$contentType, [byte[]]$bytes) {
    $response = $context.Response
    $response.StatusCode = $status
    $response.ContentType = $contentType
    # The page polls; nothing it gets may be cached.
    $response.Headers.Add("Cache-Control", "no-store")
    $response.ContentLength64 = $bytes.Length
    try { $response.OutputStream.Write($bytes, 0, $bytes.Length) } catch {}
    try { $response.OutputStream.Close() } catch {}
}

function Send-Text($context, [int]$status, [string]$contentType, [string]$text) {
    Send-Response $context $status $contentType ([System.Text.Encoding]::UTF8.GetBytes($text))
}

function Add-Message([string]$text) {
    $text = $text.Trim()
    if (-not $text) { return }
    # time: when it came in (Unix seconds) - the overlay's chat shows it.
    [void]$messages.Add([pscustomobject]@{ id = $script:nextId; text = $text; time = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() })
    $script:nextId++
    while ($messages.Count -gt $KeepMessages) { $messages.RemoveAt(0) }
    Write-Log "Says: $text"
}

function Handle-Post($context) {
    $reader = New-Object System.IO.StreamReader($context.Request.InputStream, [System.Text.Encoding]::UTF8)
    $body = $reader.ReadToEnd()
    $reader.Close()
    # Answer first: comm.httpPost holds the emulator until it gets one.
    Send-Text $context 200 "text/plain" "ok"

    # BizHawk's comm.httpPost sends "payload=<urlencoded JSON>".
    if ($body -match '^payload=(.*)$') { $json = [System.Web.HttpUtility]::UrlDecode($Matches[1]) } else { $json = $body }
    Apply-Post $json
}
# A post's JSON (a POST / or an inbox line): a line said, the maintenance
# card, the state.
function Apply-Post([string]$json) {
    try { $data = $json | ConvertFrom-Json } catch { Write-Log "Ignoring a malformed post: $json"; return }
    if ($data.say) { Add-Message ([string]$data.say) }
    if ($data.PSObject.Properties.Name -contains "maint") { Set-Maint $data.maint }
    # (the bot's own vote box - the chat's vote to move the hunt on,
    # data/chat.lua; $null: off)
    if ($data.PSObject.Properties.Name -contains "vote") {
        $script:vote = $data.vote
        if ($data.vote) { Write-Log "Vote: $($data.vote.kind) $($data.vote.count)/$($data.vote.need) $($data.vote.result)" } else { Write-Log "Vote: off" }
    }
    if ($data.state) {
        $script:state = @{}
        foreach ($p in $data.state.PSObject.Properties) { $script:state[$p.Name] = $p.Value }
    }
}

# The layout editor's Save (editor.html): the whole layout as JSON, written
# to layout.json next to this script - the only file this relay ever
# writes. The page must send an X-Autocrystal header: another website
# can't add one to a request to here without asking first (CORS), and this
# relay never says yes, so only the editor served from here can save.
$MaxLayoutBytes = 64KB
function Handle-SaveLayout($context) {
    if ($context.Request.Headers["X-Autocrystal"] -ne "editor") {
        Send-Text $context 403 "text/plain" "not allowed"
        return
    }
    $reader = New-Object System.IO.StreamReader($context.Request.InputStream, [System.Text.Encoding]::UTF8)
    $body = $reader.ReadToEnd()
    $reader.Close()
    if ($body.Length -gt $MaxLayoutBytes) { Send-Text $context 413 "text/plain" "too big"; return }
    try { $data = $body | ConvertFrom-Json } catch { Send-Text $context 400 "text/plain" "not JSON"; return }
    if (-not $data.panels) { Send-Text $context 400 "text/plain" "no panels"; return }
    [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot "layout.json"), $body, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log "Layout saved ($(@($data.panels).Count) panels)."
    Send-Text $context 200 "text/plain" "saved"
}

# A chat poll or bet (scene.html draws it over the game - what's in it is
# described there). Kept apart from the bot's state, which every post of the
# bot replaces. Like the layout's Save it needs an X-Autocrystal header, so
# no website open in a browser on this PC can put text on the stream.
$MaxVoteBytes = 16KB
function Handle-Vote($context) {
    if (-not $context.Request.Headers["X-Autocrystal"]) {
        Send-Text $context 403 "text/plain" "not allowed"
        return
    }
    $reader = New-Object System.IO.StreamReader($context.Request.InputStream, [System.Text.Encoding]::UTF8)
    $body = $reader.ReadToEnd()
    $reader.Close()
    if ($body.Length -gt $MaxVoteBytes) { Send-Text $context 413 "text/plain" "too big"; return }
    try { $data = $body | ConvertFrom-Json } catch { Send-Text $context 400 "text/plain" "not JSON"; return }
    if (-not $data -or -not ($data.PSObject.Properties.Name -contains "vote")) { Send-Text $context 400 "text/plain" "no vote"; return }
    $script:vote = $data.vote
    if ($data.vote) { Write-Log "Vote: $($data.vote.kind) - $($data.vote.question)" } else { Write-Log "Vote: off" }
    # ("vote", not "ok": an older relay answers any post with "ok" - the editor tells them apart)
    Send-Text $context 200 "text/plain" "vote"
}

# The inbox (see $InboxFile): the whole lines added since the last look.
# Opened with ReadWrite / Delete sharing, so the bot's writing - and its
# starting a new file (the old one renamed) - is never in the way. A file
# shorter than where it was read up to: a new one, read from the start.
$script:inboxPos = -1
function Read-Inbox {
    if (-not $InboxFile) { return }
    # (not there yet at the start: one made later is read from its start)
    if (-not (Test-Path -LiteralPath $InboxFile)) { if ($script:inboxPos -lt 0) { $script:inboxPos = 0 }; return }
    $fs = $null
    try {
        $fs = [System.IO.File]::Open($InboxFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
        $len = $fs.Length
        if ($script:inboxPos -lt 0) {
            # (started: only what's new - or, after a restart with the bot,
            # from where the last relay stopped if that's under 15 minutes
            # ago: the bot's lines while no relay ran reach the stream too;
            # 2026-12-18, the first story lines after a restart were lost)
            $script:inboxPos = $len
            $posFile = "$InboxFile.pos"
            if (Test-Path -LiteralPath $posFile) {
                $item = Get-Item -LiteralPath $posFile
                $p = 0L
                if (((Get-Date) - $item.LastWriteTime).TotalMinutes -lt 15 -and
                    [long]::TryParse(((Get-Content -LiteralPath $posFile -Raw) -as [string]).Trim(), [ref]$p) -and $p -le $len) {
                    $script:inboxPos = $p
                }
            }
            if ($script:inboxPos -eq $len) { return }
        }
        if ($len -lt $script:inboxPos) {
            # (the bot started a new file: the old one's lines not read yet
            # first - it renames only after a whole line; review, 2026-11-20)
            $old = "$InboxFile.old"
            if (Test-Path -LiteralPath $old) {
                $ofs = [System.IO.File]::Open($old, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
                    [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
                try {
                    if ($ofs.Length -gt $script:inboxPos) {
                        [void]$ofs.Seek($script:inboxPos, [System.IO.SeekOrigin]::Begin)
                        $ob = New-Object byte[] ($ofs.Length - $script:inboxPos)
                        $og = $ofs.Read($ob, 0, $ob.Length)
                        foreach ($line in [System.Text.Encoding]::UTF8.GetString($ob, 0, $og).Split("`n")) { $l = $line.Trim(); if ($l) { Apply-Post $l } }
                    }
                } finally { $ofs.Dispose() }
            }
            $script:inboxPos = 0
        }
        if ($len -eq $script:inboxPos) { return }
        [void]$fs.Seek($script:inboxPos, [System.IO.SeekOrigin]::Begin)
        $buf = New-Object byte[] ($len - $script:inboxPos)
        $got = $fs.Read($buf, 0, $buf.Length)
        $end = [Array]::LastIndexOf($buf, [byte]10, $got - 1)
        if ($end -lt 0) { return }                                           # (no whole line yet)
        $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $end + 1)
        $script:inboxPos += $end + 1
        foreach ($line in $text.Split("`n")) { $l = $line.Trim(); if ($l) { Apply-Post $l } }
        try { [System.IO.File]::WriteAllText("$InboxFile.pos", [string]$script:inboxPos) } catch { }
    } catch {
        Write-Log "Inbox: $_"
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

function Handle-Messages($context) {
    $since = 0
    [void][int]::TryParse($context.Request.QueryString["since"], [ref]$since)
    $newer = @($messages | Where-Object { $_.id -gt $since })
    $reply = [ordered]@{
        # (the launcher reads it: this relay reads the bot's lines from a file)
        inbox = [bool]$InboxFile
        latest = $script:nextId - 1
        boot = $script:bootId
        messages = $newer
        state = $script:state
        vote = $script:vote
        maint = $script:maint
    }
    Send-Text $context 200 "application/json; charset=utf-8" (ConvertTo-Json $reply -Depth 5 -Compress)
}

function Handle-File($context, [string]$path) {
    if ($path -eq "/" -or $path -eq "") { $path = "/pokegear.html" }
    # Only files next to this script or in its gfx folder, of the kinds
    # above: plain names, no "..", nothing else on the PC.
    $parts = @($path.TrimStart("/").Split("/"))
    $okPath = ($parts.Count -eq 1 -or ($parts.Count -eq 2 -and $parts[0] -eq "gfx")) -and
        -not ($parts | Where-Object { $_ -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' })
    $file = if ($okPath) { Join-Path $PSScriptRoot ($parts -join "\") } else { "" }
    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    if (-not $okPath -or -not $ContentTypes.ContainsKey($ext) -or -not (Test-Path -LiteralPath $file -PathType Leaf)) {
        Send-Text $context 404 "text/plain" "not found"
        return
    }
    Send-Response $context 200 $ContentTypes[$ext] ([System.IO.File]::ReadAllBytes($file))
}


# ---------------------------------------------- self-healing (see $HeartbeatFile)
$RelayVersion = 3      # (3: the bot's posts can carry a vote - 2026-11-24)
$script:lastBeat = [DateTime]::MinValue
function Write-Heartbeat {
    if (-not $HeartbeatFile) { return }
    if (((Get-Date) - $script:lastBeat).TotalSeconds -lt 2) { return }
    $script:lastBeat = Get-Date
    # Written over the last beat in place, shared both ways: the launcher's
    # read is never refused and never finds the file empty (the beat keeps
    # its length - nothing to cut). WriteAllText emptied the file first; read
    # at that moment, on 2026-12-03 04:13, it looked like a dead relay and a
    # working one was started again. (File.Replace was tried: it locks the
    # file - half the reads refused in a race test.)
    $bytes = [System.Text.Encoding]::ASCII.GetBytes(("{0} {1} {2}" -f [DateTimeOffset]::UtcNow.ToUnixTimeSeconds(), $PID, $RelayVersion))
    $fs = $null
    try {
        $fs = New-Object System.IO.FileStream($HeartbeatFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.SetLength($bytes.Length)
    } catch {} finally { if ($fs) { $fs.Dispose() } }
}
# (Linux, the stream VPS 2026-12-16: EmuHawk runs as "mono EmuHawk.exe" and
# there's no Win32_Process - the process found once by its command line,
# then watched by its /proc entry; Windows unchanged)
$script:watchPid = $null
function Test-ProcessRunning([string]$Name) {
    if (-not $IsLinux) { return [bool](Get-Process -Name $Name -ErrorAction SilentlyContinue) }
    if ($script:watchPid -and (Test-Path "/proc/$($script:watchPid)")) { return $true }
    $found = @(& pgrep -f "$Name.exe" 2>$null)
    if ($found.Count -gt 0) { $script:watchPid = $found[0]; return $true }
    return $false
}
function Get-OtherRelays([string]$Me) {
    if (-not $IsLinux) {
        return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like "*$Me*" -and $_.CommandLine -match "-ListenPort\s+$ListenPort(\s|$)" })
    }
    return @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID -and $_.CommandLine -and $_.CommandLine -like "*$Me*" -and $_.CommandLine -match "-ListenPort\s+$ListenPort(\s|$)" } |
        ForEach-Object { [pscustomobject]@{ ProcessId = $_.Id; CommandLine = $_.CommandLine } })
}
function Invoke-Takeover {
    if (-not $Takeover) { return }
    $me = Split-Path -Leaf $PSCommandPath
    $others = Get-OtherRelays $me
    foreach ($o in $others) {
        Write-Log "Taking over port $ListenPort - stopping the relay before me (pid $($o.ProcessId))."
        try { Stop-Process -Id $o.ProcessId -Force -ErrorAction Stop } catch { Write-Log "Couldn't stop pid $($o.ProcessId): $_" }
    }
    if ($others.Count -gt 0) { Start-Sleep -Milliseconds 800 }
}

Invoke-Takeover
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$ListenPort/")
try {
    $listener.Start()
} catch {
    Write-Log "Couldn't listen on port $ListenPort - is another overlay relay already running? ($_)"
    exit 1
}
Write-Log "Overlay relay running. In OBS, add a Browser Source with the URL http://127.0.0.1:$ListenPort/"

function Wait-ForRequest {
    $pending = $listener.BeginGetContext($null, $null)
    # (four times a second: the inbox, then the quit check)
    Read-Inbox
    Write-Heartbeat
    while (-not $pending.AsyncWaitHandle.WaitOne(250)) {
        Read-Inbox
        Write-Heartbeat
        if ($ExitWhenProcessGone -and -not (Test-ProcessRunning $ExitWhenProcessGone)) {
            $script:exitReason = "$ExitWhenProcessGone has closed"
            return $null
        }
    }
    return $listener.EndGetContext($pending)
}

while ($listener.IsListening) {
    $context = Wait-ForRequest
    if (-not $context) {
        Write-Log "Stopping the overlay relay - $exitReason."
        $listener.Stop()
        break
    }
    try {
        $path = $context.Request.Url.AbsolutePath
        if ($context.Request.HttpMethod -eq "POST" -and $path -eq "/layout") { Handle-SaveLayout $context }
        elseif ($context.Request.HttpMethod -eq "POST" -and $path -eq "/vote") { Handle-Vote $context }
        elseif ($context.Request.HttpMethod -eq "POST") { Handle-Post $context }
        elseif ($path -eq "/messages") { Handle-Messages $context }
        else { Handle-File $context $path }
    } catch {
        Write-Log "Request failed: $_"
        try { Send-Text $context 500 "text/plain" "error" } catch {}
    }
}
