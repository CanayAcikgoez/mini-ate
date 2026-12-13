# program.tcl -- load the Mini-ATE bitstream into the PYNQ-Z1 (volatile, over
# the board's own USB-JTAG). Usage:
#   vivado -mode batch -source program.tcl -tclargs <bitstream.bit>

set bit [file normalize [lindex $argv 0]]
if {![file isfile $bit]} { error "bitstream not found: $bit" }

open_hw_manager
connect_hw_server -allow_non_jtag
set targets [get_hw_targets -quiet]
if {[llength $targets] != 1} { error "expected one hardware target, found [llength $targets]" }
open_hw_target [lindex $targets 0]
set dev [get_hw_devices -quiet *xc7z020*]
if {[llength $dev] != 1} { error "expected one xc7z020, found [llength $dev]" }
current_hw_device $dev
set_property PROGRAM.FILE $bit $dev
program_hw_devices $dev
refresh_hw_device $dev
puts "MINI_ATE_PROGRAM PASS: $bit"
close_hw_manager
