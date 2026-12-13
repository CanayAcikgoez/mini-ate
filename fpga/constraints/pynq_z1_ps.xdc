# PYNQ-Z1 constraints for the phase 2c overlay (ARM cores as tester).
#
# TCK is a GPIO register output (AXI clock domain) that goes through a BUFG.
# Python toggles it at most every few microseconds, and TMS/TDI/TDO are written
# and read in separate AXI transfers, microseconds apart from any TCK edge.
# So the two domains are asynchronous to each other.

create_clock -period 125.000 -name jtag_tck [get_pins u_tck_bufg/O]
set_clock_groups -asynchronous \
  -group [get_clocks -include_generated_clocks clk_fpga_0] \
  -group [get_clocks jtag_tck]

set_property -dict {PACKAGE_PIN R14 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN P14 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN N16 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {led[3]}]
set_false_path -to [get_ports {led[*]}]

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
