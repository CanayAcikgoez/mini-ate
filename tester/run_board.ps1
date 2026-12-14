# run_board.ps1 - program the PYNQ-Z1 and run the hardware tests
#
#   .\run_board.ps1                       program + tests, 200 patterns, SEED 1
#   .\run_board.ps1 -NoProgram -NPat 2000 -Seed 7 -Khz 5000
#   .\run_board.ps1 -NoProgram -NFpat 0        skip the fault campaign
#   .\run_board.ps1 -NoProgram -NoBist         skip MBIST (T8) and LBIST (T9)
#
# Needs Vivado (programming over the board's USB-JTAG) and OpenOCD with an
# FT4232H on the PMOD JTAG pins (see ft4232h.cfg). Log: tester\logs\.

param(
    [int]    $NPat = 200,
    [int]    $NFpat = 64,
    [int]    $Seed = 1,
    [int]    $Khz  = 1000,
    [switch] $NoProgram,
    [switch] $NoBist,
    [string] $Bit     = (Join-Path $PSScriptRoot "..\fpga\bitstream\mini_ate_z1.bit"),
    [string] $Vivado  = "C:\AMDDesignTools\2026.1\Vivado\bin\vivado.bat",
    [string] $OpenOcd = ""
)
$ErrorActionPreference = "Stop"
$logs = Join-Path $PSScriptRoot "logs"
New-Item -ItemType Directory -Force $logs | Out-Null
$stamp = Get-Date -Format "yyyyMMdd_HHmmss"

if (-not $OpenOcd) {
    $cmd = Get-Command openocd.exe -ErrorAction SilentlyContinue
    if ($cmd) { $OpenOcd = $cmd.Source }
    else {
        $OpenOcd = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter openocd.exe -ErrorAction SilentlyContinue |
                   Select-Object -First 1 -ExpandProperty FullName
    }
    if (-not $OpenOcd) { throw "openocd.exe not found, pass -OpenOcd" }
}

if (-not $NoProgram) {
    $tcl = Join-Path $PSScriptRoot "..\fpga\program.tcl"
    $plog = Join-Path $logs "program_$stamp.log"
    $ErrorActionPreference = "Continue"
    & $Vivado -mode batch -nojournal -nolog -source $tcl -tclargs (Resolve-Path $Bit) *> $plog
    $ErrorActionPreference = "Stop"
    if (-not (Select-String -Path $plog -Pattern "MINI_ATE_PROGRAM PASS" -Quiet)) {
        Get-Content $plog | Select-String "ERROR" | Select-Object -First 10
        throw "programming failed, see $plog"
    }
    Write-Host "bitstream loaded"
}

$log = Join-Path $logs "hw_tests_$stamp.log"
Push-Location $PSScriptRoot
try {
    # OpenOCD logs to stderr; cmd merges both streams into a plain text log.
    cmd /c "`"$OpenOcd`" -f ft4232h.cfg -c `"set N_PAT $NPat; set N_FPAT $NFpat; set SEED $Seed; set KHZ $Khz; set BIST $(if ($NoBist) { 0 } else { 1 })`" -f mini_ate_tests.tcl > `"$log`" 2>&1"
}
finally { Pop-Location }
Get-Content $log | Select-String "tap/device found|RESULT|CURVE|INFO T|mismatch|MINI_ATE_HW|Error"
Write-Host "log: $log"
