param(
    # Why, in a few words - the card says "Why: <this>." (up to 60 letters).
    [string]$Why = "a quick hotfix",
    # Switch the card off (gone at once).
    [switch]$Off,
    # The overlay relay's port (5012: as the launcher starts it).
    [int]$Port = 5012
)
# The stream's maintenance card (maint.js, over the game): on before a
# hotfix or a restart, by hand or over SSH -
#   powershell -File maintenance.ps1 -Why "a quick hotfix"
#   powershell -File maintenance.ps1 -Off
# It stays on through a BizHawk restart (the relay keeps it in logs\) and
# the bot switches it off itself when it starts again, so -Off is only
# needed when nothing was restarted.
Add-Type -AssemblyName System.Web
if ($Off) { $json = '{"maint":null}' }
else { $json = @{ maint = @{ why = $Why } } | ConvertTo-Json -Compress -Depth 3 }
# (the way the bot posts: comm.httpPost's "payload=<urlencoded JSON>")
$body = "payload=" + [System.Web.HttpUtility]::UrlEncode($json)
try {
    $reply = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/" -Method Post -Body $body -ContentType "application/x-www-form-urlencoded" -TimeoutSec 5
    if ($Off) { Write-Host "Maintenance card off ($($reply.Content))." } else { Write-Host "Maintenance card on: $Why ($($reply.Content))." }
} catch {
    Write-Host "The overlay relay on port $Port didn't answer - is BizHawk with the bot running? ($_)"
    exit 1
}
