# build.tcl -- non-project Vivado build of the Mini-ATE bitstream for the PYNQ-Z1
#
#   cd fpga
#   vivado -mode batch -source build.tcl
#
# Output: fpga/build/mini_ate_z1.bit plus timing and utilization reports.

set here  [file normalize [file dirname [info script]]]
set root  [file normalize [file join $here ..]]
set out   [file join $here build]
file mkdir $out

set_part xc7z020clg400-1

# Synthesis defines SYNTHESIS, so mac8_core uses plain nets without the
# simulation fault injector (fi_pkg is not needed).
read_verilog -sv [list \
  [file join $root rtl dut mac8_core.sv] \
  [file join $root rtl dut mac8_scan.sv] \
  [file join $root rtl jtag jtag_tap.sv] \
  [file join $root rtl bist mbist.sv] \
  [file join $root rtl bist lbist.sv] \
  [file join $root rtl top ate_dut_top.sv] \
  [file join $here rtl mini_ate_z1_top.sv] ]
read_xdc [file join $here constraints pynq_z1.xdc]

synth_design -top mini_ate_z1_top -part xc7z020clg400-1
opt_design
place_design
route_design

report_timing_summary -file [file join $out timing_summary.rpt]
report_utilization    -file [file join $out utilization.rpt]
write_bitstream -force      [file join $out mini_ate_z1.bit]

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "MINI_ATE_BUILD WNS $wns WHS $whs"
