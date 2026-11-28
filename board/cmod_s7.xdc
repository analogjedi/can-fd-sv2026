# Digilent Cmod-S7-25-Master.xdc, Rev B pin mapping
set_property -dict {PACKAGE_PIN M9 IOSTANDARD LVCMOS33} [get_ports clk12]
create_clock -name board_clk -period 83.333 [get_ports clk12]
set_property -dict {PACKAGE_PIN D2 IOSTANDARD LVCMOS33} [get_ports reset_button]
set_property -dict {PACKAGE_PIN J2 IOSTANDARD LVCMOS33 SLEW SLOW DRIVE 8} [get_ports can_tx]
set_property -dict {PACKAGE_PIN H2 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports can_rx]
set_property -dict {PACKAGE_PIN L12 IOSTANDARD LVCMOS33} [get_ports uart_tx]
set_property -dict {PACKAGE_PIN K15 IOSTANDARD LVCMOS33} [get_ports uart_rx]
set_property -dict {PACKAGE_PIN E2 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN K1 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN J1 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN E1 IOSTANDARD LVCMOS33} [get_ports {led[3]}]
# build.tcl verifies the three asynchronous inputs terminate at synchronizers
# in the synthesized netlist before applying endpoint-specific timing exceptions.
