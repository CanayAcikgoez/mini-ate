# push_serial.ps1 - copy files to the PYNQ over the serial console (no network)
#
#   .\push_serial.ps1 -Files ..\fpga\overlay\mini_ate_ps.bit, mini_ate_pynq.py [-RemoteDir /home/xilinx/mini_ate]
#
# Needs a shell prompt on the serial console (COM3, 115200 baud). Each file is
# gzipped, base64-encoded, written with `cat` and decoded on the board; the MD5
# of the result is compared with the local file.

param(
    [Parameter(Mandatory)] [string[]] $Files,
    [string] $RemoteDir = "/home/xilinx/mini_ate",
    [string] $Port = "COM3"
)
$ErrorActionPreference = "Stop"

function Read-Until([System.IO.Ports.SerialPort] $p, [string] $pattern, [int] $timeoutMs) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $acc = ""
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        $acc += $p.ReadExisting()
        if ($acc -match $pattern) { return $acc }
        Start-Sleep -Milliseconds 50
    }
    return $acc
}

$p = New-Object System.IO.Ports.SerialPort $Port,115200,"None",8,"One"
$p.WriteBufferSize = 1MB
$p.Open()
try {
    $p.DiscardInBuffer()
    $p.Write("stty -echo; mkdir -p $RemoteDir; echo READY_`$((40+2))`r")
    $r = Read-Until $p "READY_42" 5000
    if ($r -notmatch "READY_42") { throw "no shell prompt on $Port (got: $r)" }

    foreach ($f in $Files) {
        $path = (Resolve-Path $f).Path
        $name = Split-Path $path -Leaf
        $raw  = [IO.File]::ReadAllBytes($path)
        $md5  = (Get-FileHash $path -Algorithm MD5).Hash.ToLower()
        $ms = New-Object IO.MemoryStream
        $gz = New-Object IO.Compression.GZipStream($ms, [IO.Compression.CompressionLevel]::Optimal)
        $gz.Write($raw, 0, $raw.Length); $gz.Close()
        $b64 = [Convert]::ToBase64String($ms.ToArray(), [Base64FormattingOptions]::InsertLineBreaks)
        $lines = $b64 -split "`r`n"
        Write-Host ("{0}: {1:N0} bytes, {2:N0} bytes gzip+base64, {3} lines" -f $name, $raw.Length, $b64.Length, $lines.Count)

        $sw = [Diagnostics.Stopwatch]::StartNew()
        $p.Write("cat > /tmp/push.b64`r")
        Start-Sleep -Milliseconds 300
        $sb = New-Object System.Text.StringBuilder
        foreach ($l in $lines) { [void]$sb.Append($l).Append("`r") }
        $p.Write($sb.ToString())
        $p.Write([string][char]4)                      # Ctrl-D ends cat
        $p.Write("base64 -d /tmp/push.b64 | gunzip > $RemoteDir/$name && md5sum $RemoteDir/$name; echo DONE_`$((40+2))`r")
        $r = Read-Until $p "DONE_42" 600000
        $remote = if ($r -match "([0-9a-f]{32})\s+\S*$([regex]::Escape($name))") { $Matches[1] } else { "" }
        $ok = $remote -eq $md5
        Write-Host ("  {0:N1} s, md5 local {1} remote {2} {3}" -f $sw.Elapsed.TotalSeconds, $md5, $remote, $(if ($ok) { "OK" } else { "MISMATCH" }))
        if (-not $ok) { throw "transfer of $name failed: $r" }
    }
    $p.Write("rm -f /tmp/push.b64; stty echo`r")
    Start-Sleep -Milliseconds 300
}
finally { $p.Close() }
