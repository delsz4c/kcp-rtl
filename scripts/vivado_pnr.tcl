if {$argc != 2} {
    error "usage: vivado_pnr.tcl INPUT_DCP OUT_DIR"
}

set input_dcp [file normalize [lindex $argv 0]]
set out_dir [file normalize [lindex $argv 1]]
file mkdir $out_dir
cd $out_dir

open_checkpoint $input_dcp
set original_clock_period [get_property PERIOD [get_clocks core_clk]]
set report_clock_period $original_clock_period
if {[info exists ::env(KCP_PNR_REPORT_PERIOD_NS)]} {
    set report_clock_period $::env(KCP_PNR_REPORT_PERIOD_NS)
    if {$report_clock_period < $original_clock_period} {
        error "report period must not be shorter than the checkpoint period: $report_clock_period ns vs $original_clock_period ns"
    }
}
set implementation_period 0.0
if {[info exists ::env(KCP_PNR_IMPLEMENTATION_PERIOD_NS)]} {
    set implementation_period $::env(KCP_PNR_IMPLEMENTATION_PERIOD_NS)
    if {$implementation_period <= 0.0 || $implementation_period >= $report_clock_period} {
        error "implementation period must be positive and tighter than the report clock: $implementation_period ns vs $report_clock_period ns"
    }
    puts "PNR_IMPLEMENTATION_CLOCK period=$implementation_period report_period=$report_clock_period"
    create_clock -name core_clk -period $implementation_period [get_ports clk]
}
if {[info exists ::env(KCP_PNR_FLOORPLAN_XDC)]} {
    read_xdc $::env(KCP_PNR_FLOORPLAN_XDC)
}
opt_design
place_design
if {[info exists ::env(KCP_PNR_PHYSOPT_DIRECTIVE)]} {
    phys_opt_design -directive $::env(KCP_PNR_PHYSOPT_DIRECTIVE)
} else {
    phys_opt_design
}
route_design

if {$implementation_period > 0.0 || $report_clock_period != $original_clock_period} {
    puts "PNR_REPORT_CLOCK period=$report_clock_period original_period=$original_clock_period"
    create_clock -name core_clk -period $report_clock_period [get_ports clk]
}

check_timing -verbose -file [file join $out_dir check_timing.rpt]
report_utilization -file [file join $out_dir utilization.rpt]
report_timing_summary -delay_type min_max -max_paths 20 -file [file join $out_dir timing_summary.rpt]
report_methodology -file [file join $out_dir methodology.rpt]
report_route_status -file [file join $out_dir route_status.rpt]
set design_name [get_property NAME [current_design]]
write_checkpoint -force [file join $out_dir "${design_name}_routed.dcp"]

set route_channel [open [file join $out_dir route_status.rpt] r]
set route_report [read $route_channel]
close $route_channel
if {![regexp {# of routable nets\.+ :\s*([0-9]+)} $route_report unused routable_nets] ||
    ![regexp {# of fully routed nets\.+ :\s*([0-9]+)} $route_report unused fully_routed_nets] ||
    ![regexp {# of nets with routing errors\.+ :\s*([0-9]+)} $route_report unused routing_errors]} {
    error "could not determine complete routing status"
}
if {$routable_nets != $fully_routed_nets || $routing_errors != 0} {
    error "incomplete routing: routable=$routable_nets fully_routed=$fully_routed_nets errors=$routing_errors"
}
set timing_check_channel [open [file join $out_dir check_timing.rpt] r]
set timing_check_report [read $timing_check_channel]
close $timing_check_channel
if {![regexp {checking loops \(([0-9]+)\)} $timing_check_report unused loop_count]} {
    error "could not determine combinational loop count"
}
if {$loop_count != 0} {
    error "combinational loop check failed: loops=$loop_count"
}
set setup_paths [get_timing_paths -delay_type max -max_paths 1]
set hold_paths [get_timing_paths -delay_type min -max_paths 1]
if {[llength $setup_paths] == 0 || [llength $hold_paths] == 0} {
    error "missing routed register timing paths"
}
set worst_setup [get_property SLACK [lindex $setup_paths 0]]
set worst_hold [get_property SLACK [lindex $hold_paths 0]]
set minimum_setup 2.000
set minimum_hold 0.000
if {[info exists ::env(KCP_PNR_MIN_WNS)]} {
    set minimum_setup $::env(KCP_PNR_MIN_WNS)
}
if {[info exists ::env(KCP_PNR_MIN_WHS)]} {
    set minimum_hold $::env(KCP_PNR_MIN_WHS)
}
if {$worst_setup < $minimum_setup} {
    error "routed setup timing target failed: WNS=$worst_setup ns, target>=$minimum_setup ns"
}
if {$worst_hold < $minimum_hold} {
    error "routed hold timing target failed: WHS=$worst_hold ns, target>=$minimum_hold ns"
}

puts "VIVADO_PNR_PASS WNS=$worst_setup WHS=$worst_hold setup_target=$minimum_setup hold_target=$minimum_hold"
