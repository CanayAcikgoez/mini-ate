# PYNQ-Z1 constraints for the Mini-ATE DUT.
#
# The JTAG pins are the same PMOD pins the Didactic SoC uses on the Z1, so one
# FT4232H wiring serves both designs:
#   TCK  Y7   TDI  T14   TDO  U12   TMS  V13   TRST#  M19

## Clocks
create_clock -period 8.000   -name board_clk -waveform {0.000 4.000}  [get_ports clk_in]
# OpenOCD drives TCK at 1 MHz; constrain for 8 MHz to keep margin.
create_clock -period 125.000 -name jtag_clk  -waveform {0.000 62.500} [get_ports jtag_tck]
set_input_jitter jtag_clk 1.000
set_clock_groups -asynchronous -group [get_clocks board_clk] -group [get_clocks jtag_clk]

# TCK comes in on a general-purpose PMOD pin, not a clock-capable one.
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -of_objects [get_ports jtag_tck]]

## JTAG timing (TMS/TDI change on the falling edge of TCK at the adapter)
set_input_delay  -clock jtag_clk -clock_fall 5.000 [get_ports {jtag_tdi jtag_tms}]
set_output_delay -clock jtag_clk 5.000 [get_ports jtag_tdo]
set_max_delay -to   [get_ports jtag_tdo] 25.000
set_max_delay -from [get_ports {jtag_tdi jtag_tms}] 20.000
set_false_path -from [get_ports jtag_trst]
set_false_path -to   [get_ports {led[*]}]

## Pins
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33} [get_ports clk_in]

set_property -dict {PACKAGE_PIN Y7  IOSTANDARD LVCMOS33} [get_ports jtag_tck]
set_property -dict {PACKAGE_PIN T14 IOSTANDARD LVCMOS33} [get_ports jtag_tdi]
set_property -dict {PACKAGE_PIN U12 IOSTANDARD LVCMOS33} [get_ports jtag_tdo]
set_property -dict {PACKAGE_PIN V13 IOSTANDARD LVCMOS33} [get_ports jtag_tms]
set_property -dict {PACKAGE_PIN M19 IOSTANDARD LVCMOS33} [get_ports jtag_trst]
# TRST# is optional at the adapter: keep it deasserted if the wire is missing.
set_property PULLUP TRUE [get_ports jtag_trst]
set_property PULLUP TRUE [get_ports jtag_tms]

set_property -dict {PACKAGE_PIN R14 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN P14 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN N16 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {led[3]}]

## Bitstream
set_property CFGBVS VCCO        [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
