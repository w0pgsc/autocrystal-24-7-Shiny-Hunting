param(
    # How many made-up viewers type the command, one after another.
    [int]$Viewers = 1,
    [string]$Command = "switchlocation",
    # Seconds between two of them.
    [double]$Every = 3,
    # The file the bot reads (the chat reader's) - the dev bot's by default.
    [string]$File = ""
)

# fake_chat.ps1 - chat commands without YouTube: writes the lines
# the chat reader would write (chat\youtube_chat.js) into the file the bot
# reads, so the vote, its box on the stream and the bot's move can be tried
# with nobody watching. The bot must be running (BizHawk with the launcher).
# The poll for where the hunt goes next (!switchlocation): one opens it,
# then viewers type a number - five votes count, by default -
#   powershell -File bot\tools\fake_chat.ps1 -Viewers 1                  !switchlocation
#   powershell -File bot\tools\fake_chat.ps1 -Command 1 -Viewers 5       five votes for option 1
# The poll for who leads (!switchlead), the same way -
#   powershell -File bot\tools\fake_chat.ps1 -Command switchlead -Viewers 1
#   powershell -File bot\tools\fake_chat.ps1 -Command 1 -Viewers 3       three votes for option 1

if (-not $File) { $File = Join-Path $PSScriptRoot "..\logs\chat_inbox.tsv" }
$utf8 = New-Object System.Text.UTF8Encoding($false)
$run = Get-Random -Maximum 100000
for ($i = 1; $i -le $Viewers; $i++) {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $line = "{0}`tUCfake{1}x{2}`t`t{3}`tTest viewer {2}`n" -f $now, $run, $i, $Command.TrimStart("!").ToLowerInvariant()
    [System.IO.File]::AppendAllText($File, $line, $utf8)
    "{0:HH:mm:ss}  Test viewer {1}: !{2}" -f (Get-Date), $i, $Command.TrimStart("!")
    if ($i -lt $Viewers) { Start-Sleep -Milliseconds ([int]($Every * 1000)) }
}
