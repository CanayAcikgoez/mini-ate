# build_ps.tcl -- PYNQ overlay for phase 2c: the ARM cores are the tester
#
#   cd fpga
#   vivado -mode batch -source build_ps.tcl
#
# Block design: Zynq PS7 + AXI GPIO. GPIO channel 1 (4 outputs) drives
# {TRST#, TDI, TMS, TCK} of the DUT, channel 2 (1 input) reads TDO. The DUT
# itself is the unchanged ate_dut_top, instantiated in mini_ate_ps_top.sv.
# There is no external JTAG wiring in this design.
#
# Output: fpga/overlay/mini_ate_ps.bit + mini_ate_ps.hwh (same basename, as
# PYNQ expects) plus timing and utilization reports.
#
# The PS7 uses its default configuration. That is enough for a PYNQ overlay:
# loading it only programs the PL, the PS is already set up by the boot
# loader of the PYNQ image.

set here [file normalize [file dirname [info script]]]
set root [file normalize [file join $here ..]]
set proj [file join $here build_ps]
set out  [file join $here overlay]
file delete -force $proj
file mkdir $out

create_project mini_ate_ps $proj -part xc7z020clg400-1
set_property target_language Verilog [current_project]

# ---- block design --------------------------------------------------------------
create_bd_design "ps_gpio"
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]
set_property -dict [list \
  CONFIG.PCW_USE_M_AXI_GP0 {1} \
  CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
  CONFIG.PCW_EN_CLK0_PORT {1} \
  CONFIG.PCW_EN_RST0_PORT {1} ] $ps
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
  -config {make_external "FIXED_IO, DDR" Master "Disable" Slave "Disable"} $ps

set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio jtag_gpio]
set_property -dict [list \
  CONFIG.C_GPIO_WIDTH {4} CONFIG.C_ALL_OUTPUTS {1} CONFIG.C_DOUT_DEFAULT {0x00000008} \
  CONFIG.C_IS_DUAL {1} \
  CONFIG.C_GPIO2_WIDTH {1} CONFIG.C_ALL_INPUTS_2 {1} ] $gpio
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
  -config {Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
           Master {/ps7/M_AXI_GP0} Slave {/jtag_gpio/S_AXI} intc_ip {New AXI Interconnect} \
           master_apm {0}} [get_bd_intf_pins jtag_gpio/S_AXI]

create_bd_port -dir O -from 3 -to 0 jtag_out
create_bd_port -dir I -from 0 -to 0 jtag_tdo
create_bd_port -dir O -type clk fclk0
connect_bd_net [get_bd_pins jtag_gpio/gpio_io_o]  [get_bd_ports jtag_out]
connect_bd_net [get_bd_pins jtag_gpio/gpio2_io_i] [get_bd_ports jtag_tdo]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0]        [get_bd_ports fclk0]

validate_bd_design
save_bd_design
set bd_file [get_files ps_gpio.bd]
generate_target all $bd_file
set wrapper [make_wrapper -files $bd_file -top]
add_files -norecurse $wrapper

# ---- RTL ---------------------------------------------------------------------------
add_files -norecurse [list \
  [file join $root rtl dut mac8_core.sv] \
  [file join $root rtl dut mac8_scan.sv] \
  [file join $root rtl jtag jtag_tap.sv] \
  [file join $root rtl bist mbist.sv] \
  [file join $root rtl bist lbist.sv] \
  [file join $root rtl top ate_dut_top.sv] \
  [file join $here rtl mini_ate_ps_top.sv] ]
add_files -fileset constrs_1 -norecurse [file join $here constraints pynq_z1_ps.xdc]
set_property top mini_ate_ps_top [current_fileset]
update_compile_order -fileset sources_1

# ---- implementation ----------------------------------------------------------------
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation failed" }

open_run impl_1
report_timing_summary -file [file join $out timing_summary.rpt]
report_utilization    -file [file join $out utilization.rpt]
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]

set bit [glob [file join $proj mini_ate_ps.runs impl_1 *.bit]]
file copy -force $bit [file join $out mini_ate_ps.bit]
set hwh [glob [file join $proj mini_ate_ps.gen sources_1 bd ps_gpio hw_handoff ps_gpio.hwh]]
file copy -force $hwh [file join $out mini_ate_ps.hwh]
puts "MINI_ATE_PS_BUILD WNS $wns WHS $whs"
