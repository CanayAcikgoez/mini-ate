# compare_faults.ps1 - compare the hardware fault campaign with the simulation
#
#   .\compare_faults.ps1 -HwLog logs\hw_....log [-SimLog ..\sim\logs\tb_ate_top.log]
#
# Both logs have one line per fault:
#   FAULT <site>,<bit>,sa<v>,<class>,<first detecting pattern>
# Same seed and pattern count on both sides -> every line must be identical.

param(
    [Parameter(Mandatory)] [string] $HwLog,
    [string] $SimLog = (Join-Path $PSScriptRoot "..\sim\logs\tb_ate_top.log")
)
$ErrorActionPreference = "Stop"

function Get-Faults([string] $path) {
    $map = [ordered]@{}
    foreach ($m in (Select-String -Path $path -Pattern '^FAULT (\w+,\d+,sa\d),(.*)$')) {
        $map[$m.Matches[0].Groups[1].Value] = $m.Matches[0].Groups[2].Value
    }
    return $map
}

$hw  = Get-Faults $HwLog
$sim = Get-Faults $SimLog
if ($hw.Count -eq 0)  { throw "no FAULT lines in $HwLog" }
if ($sim.Count -eq 0) { throw "no FAULT lines in $SimLog" }

$same = 0; $diff = 0
foreach ($k in $sim.Keys) {
    if ($hw.Contains($k) -and $hw[$k] -eq $sim[$k]) { $same++ }
    else {
        $diff++
        Write-Host ("  {0}: simulation {1}, hardware {2}" -f $k, $sim[$k], $(if ($hw.Contains($k)) { $hw[$k] } else { "missing" }))
    }
}
$verdict = if ($diff -eq 0 -and $hw.Count -eq $sim.Count) { "PASS" } else { "FAIL" }
"COMPARE {0} faults in simulation, {1} on hardware, {2} identical (class and first detecting pattern), {3} different {4}" -f `
    $sim.Count, $hw.Count, $same, $diff, $verdict
