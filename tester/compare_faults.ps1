# compare_faults.ps1 - compare a hardware log with the simulation, fault by fault
#
#   .\compare_faults.ps1 -HwLog logs\hw_....log [-SimLog ..\sim\logs\tb_ate_top.log]
#
# Compared line types (each present in both logs is compared):
#   FAULT  <site>,<bit>,sa<v>,<class>,<first detecting pattern>      logic faults, scan test (T5)
#   MFAULT <fault>,<algorithm>,<result>,elem..,addr..,nfail..        memory faults, MBIST (T8)
#   LFAULT <site>,<bit>,sa<v>,<det16>,<det64>,<det256>               logic faults, LBIST (T9)
# Same seed and pattern count on both sides -> every line must be identical.

param(
    [Parameter(Mandatory)] [string] $HwLog,
    [string] $SimLog = (Join-Path $PSScriptRoot "..\sim\logs\tb_ate_top.log")
)
$ErrorActionPreference = "Stop"

# key = the fields that name the fault, value = the rest of the line
$types = [ordered]@{
    FAULT  = '^FAULT (\w+,\d+,sa\d),(.*)$'
    MFAULT = '^MFAULT ([^,]+,[^,]+),(.*)$'
    LFAULT = '^LFAULT (\w+,\d+,sa\d),(.*)$'
}

function Get-Lines([string] $path, [string] $re) {
    $map = [ordered]@{}
    foreach ($m in (Select-String -Path $path -Pattern $re)) {
        $map[$m.Matches[0].Groups[1].Value] = $m.Matches[0].Groups[2].Value.Trim()
    }
    return $map
}

$all = $true; $any = $false
foreach ($t in $types.Keys) {
    $hw  = Get-Lines $HwLog  $types[$t]
    $sim = Get-Lines $SimLog $types[$t]
    if ($hw.Count -eq 0 -or $sim.Count -eq 0) { continue }
    $any = $true
    $same = 0; $diff = 0
    foreach ($k in $sim.Keys) {
        if ($hw.Contains($k) -and $hw[$k] -eq $sim[$k]) { $same++ }
        else {
            $diff++
            Write-Host ("  {0} {1}: simulation {2}, hardware {3}" -f $t, $k, $sim[$k], $(if ($hw.Contains($k)) { $hw[$k] } else { "missing" }))
        }
    }
    $ok = ($diff -eq 0 -and $hw.Count -eq $sim.Count)
    if (-not $ok) { $all = $false }
    "COMPARE {0}: {1} in simulation, {2} on hardware, {3} identical, {4} different {5}" -f `
        $t, $sim.Count, $hw.Count, $same, $diff, $(if ($ok) { "PASS" } else { "FAIL" })
}
if (-not $any) { throw "no comparable FAULT/MFAULT/LFAULT lines in both logs" }
"COMPARE ALL: {0}" -f $(if ($all) { "PASS" } else { "FAIL" })
