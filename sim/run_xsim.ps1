# run_xsim.ps1 - compile and run a testbench with Vivado XSim
#
#   .\run_xsim.ps1                         tb_ate_top, default plusargs
#   .\run_xsim.ps1 -PlusArgs "N_FPAT=128","SEED=7"
#
# Output: sim\build\ (compile), sim\logs\<tb>.log (full log)

param(
    [string]   $Tb = "tb_ate_top",
    [string[]] $PlusArgs = @(),
    [string]   $Vivado = "C:\AMDDesignTools\2026.1\Vivado\bin"
)
$ErrorActionPreference = "Stop"
$root  = Resolve-Path (Join-Path $PSScriptRoot "..")
$build = Join-Path $PSScriptRoot "build"
$logs  = Join-Path $PSScriptRoot "logs"
New-Item -ItemType Directory -Force $build, $logs | Out-Null

$files = @(
    "rtl\dut\fi_pkg.sv",
    "rtl\dut\mac8_core.sv",
    "rtl\dut\mac8_scan.sv",
    "rtl\jtag\jtag_tap.sv",
    "rtl\bist\mbist.sv",
    "rtl\bist\lbist.sv",
    "rtl\top\ate_dut_top.sv",
    "tb\$Tb.sv"
)
$prj = $files | ForEach-Object { "sv work `"$(Join-Path $root $_)`"" }
$prj | Set-Content -Encoding ascii (Join-Path $build "$Tb.prj")

Push-Location $build
try {
    $ErrorActionPreference = "Continue"
    & "$Vivado\xelab.bat" -prj "$Tb.prj" "work.$Tb" -s "${Tb}_snap" -timescale 1ns/1ps -nolog *> xelab.log
    if ($LASTEXITCODE -ne 0) {
        Get-Content xelab.log | Select-String "ERROR|WARNING: \[VRFC" | Select-Object -First 20
        throw "elaboration failed, see $build\xelab.log"
    }
    $xa = @("${Tb}_snap", "-R", "-nolog")
    foreach ($a in $PlusArgs) { $xa += @("-testplusarg", "`"$a`"") }
    & "$Vivado\xsim.bat" @xa *> xsim.log
    $ErrorActionPreference = "Stop"
    Copy-Item xsim.log (Join-Path $logs "$Tb.log") -Force
    Get-Content xsim.log | Select-String "^RESULT|^CURVE|TB_ATE_TOP|Error|Fatal|FATAL"
}
finally { Pop-Location }
