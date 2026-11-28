# Vivado non-project build. Run from an empty output directory.
# A single in-process run keeps synthesis, place and route sequential.
if {[file exists cmod_s7_canfd.bit]} {
    error "Select a fresh output directory to preserve the existing bitstream."
}
set board_dir [file dirname [file normalize [info script]]]
set rtl_dir [file join $board_dir .. rtl]
set_param general.maxThreads 1
read_verilog -sv [lsort [glob [file join $rtl_dir *.sv]]]
read_verilog -sv [list [file join $board_dir uart_8n1.sv] [file join $board_dir bench_bridge.sv] [file join $board_dir cmod_s7_canfd.sv]]
read_xdc [file join $board_dir cmod_s7.xdc]
synth_design -part xc7s25csga225-1 -top cmod_s7_canfd
# These sources have no phase relationship to board_clk. Verify every endpoint
# has ASYNC_REG=TRUE before excluding its pad-to-first-stage path. Stage-to-
# stage paths remain timed for metastability resolution.
foreach async_input {reset_button uart_rx can_rx} {
    set origin [get_ports $async_input]
    set endpoints [all_fanout -flat -endpoints_only -from $origin]
    if {![llength $endpoints]} {error "Missing synchronizer endpoint for $async_input"}
    foreach pin $endpoints {
        set sink [get_cells -quiet -of_objects $pin]
        if {![llength $sink] || ![string is true -strict [get_property ASYNC_REG $sink]]} {
            error "Unexpected non-synchronizer endpoint on $async_input: $pin"
        }
    }
    set_false_path -from $origin -to $endpoints
}
opt_design
place_design
route_design
report_route_status -file route.rpt
report_timing_summary -report_unconstrained -file timing.rpt
report_utilization -file utilization.rpt
report_drc -file drc.rpt
check_timing -verbose -file check_timing.rpt
foreach delay_type {max min} {
    set path [get_timing_paths -delay_type $delay_type -max_paths 1]
    if {![llength $path] || [get_property SLACK $path] < 0} {
        error "Routed $delay_type timing failed or has no constrained paths. See timing.rpt."
    }
}
write_bitstream cmod_s7_canfd.bit
puts "Inspect timing.rpt, check_timing.rpt, utilization.rpt, route.rpt, and drc.rpt before bench use."
