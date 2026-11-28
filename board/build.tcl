# Vivado non-project build. Run from an empty output directory.
# A single in-process run keeps synthesis, place and route sequential.
if {[file exists cmod_s7_canfd.bit]} {
    error "Select a fresh output directory to preserve the existing bitstream."
}
set board_dir [file dirname [file normalize [info script]]]
set rtl_dir [file join $board_dir .. rtl]
set revision unknown
set source_state unknown
if {![catch {exec git -C $board_dir rev-parse HEAD} current_revision]} {
    set revision $current_revision
    set modified [exec git -C [file join $board_dir ..] status --porcelain -- rtl board]
    set source_state [expr {$modified eq "" ? "clean" : "modified"}]
}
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
    set endpoints [all_fanout -flat -endpoints_only $origin]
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
    set path [get_timing_paths -delay_type $delay_type -max_paths 1 -no_report_unconstrained]
    if {![llength $path]} {error "No constrained $delay_type timing path"}
    set slack($delay_type) [get_property SLACK $path]
    if {![string is double -strict $slack($delay_type)] ||
        !($slack($delay_type) >= 0 && $slack($delay_type) < Inf)} {
        error "Routed $delay_type timing failed or has no constrained paths. See timing.rpt."
    }
}
# USR_ACCESSE2.DATA exposes this per-image value to the STATUS command.
# Zero is reserved for legacy or untagged bitstreams.
set random_source [open /dev/urandom r]
fconfigure $random_source -translation binary
set image_id 00000000
while {$image_id eq "00000000"} {
    if {[binary scan [read $random_source 4] H8 image_id] != 1} {
        close $random_source
        error "Could not read a 32-bit bitstream identifier from /dev/urandom"
    }
}
close $random_source
set_property BITSTREAM.CONFIG.USR_ACCESS 0x${image_id} [current_design]
write_bitstream cmod_s7_canfd.bit
# Emit a compact record alongside the reports so the Ubuntu team can match
# the physical test to the exact file selected for programming.
set bit_sha [lindex [exec sha256sum cmod_s7_canfd.bit] 0]
set stamp [clock format [clock seconds] -gmt 1 -format "%Y-%m-%dT%H:%M:%SZ"]
set record [open routed.json w]
puts $record [format {{"schema":"canfd-route-v1","finished_utc":"%s","part":"xc7s25csga225-1","vivado":"%s","checkout":"%s","source_state":"%s","setup_slack_ns":%.3f,"hold_slack_ns":%.3f,"image_id":"%s","bitstream_sha256":"%s"}} \
    $stamp [version -short] $revision $source_state $slack(max) $slack(min) $image_id $bit_sha]
close $record
puts "Inspect timing.rpt, check_timing.rpt, utilization.rpt, route.rpt, and drc.rpt before bench use."
