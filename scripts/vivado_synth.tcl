if {$argc != 4} {
    error "usage: vivado_synth.tcl PART TOP OUT_DIR CLOCK_PERIOD_NS"
}

set part [lindex $argv 0]
set top [lindex $argv 1]
set out_dir [file normalize [lindex $argv 2]]
set clock_period [lindex $argv 3]
set root [file normalize [file join [file dirname [info script]] ..]]
file mkdir $out_dir

set sources [list]
if {$top eq "kcp_rto_estimator" || $top eq "kcp_rx_parser" || $top eq "kcp_rx_reorder" || $top eq "kcp_rx_core" || $top eq "kcp_session" || $top eq "kcp_stack"} {
    lappend sources [file join $root rtl common kcp_pkg.sv]
}
switch -- $top {
    kcp_rto_estimator {
        lappend sources [file join $root rtl common kcp_rto_estimator.sv]
    }
    kcp_rx_parser {
        lappend sources [file join $root rtl rx kcp_rx_parser.sv]
    }
    kcp_rx_reorder {
        lappend sources [file join $root rtl rx kcp_rx_reorder.sv]
    }
    kcp_rx_core {
        lappend sources \
            [file join $root rtl rx kcp_rx_parser.sv] \
            [file join $root rtl rx kcp_rx_dispatch.sv] \
            [file join $root rtl rx kcp_rx_reorder.sv] \
            [file join $root rtl rx kcp_rx_message.sv] \
            [file join $root rtl rx kcp_rx_stream.sv] \
            [file join $root rtl rx kcp_rx_core.sv]
    }
    kcp_rx_message {
        lappend sources [file join $root rtl rx kcp_rx_message.sv]
    }
    kcp_rx_stream {
        lappend sources [file join $root rtl rx kcp_rx_stream.sv]
    }
    kcp_tx_message {
        lappend sources [file join $root rtl tx kcp_tx_message.sv]
    }
    kcp_tx_stream {
        lappend sources [file join $root rtl tx kcp_tx_stream.sv]
    }
    kcp_tx_segment {
        lappend sources [file join $root rtl tx kcp_tx_segment.sv]
    }
    kcp_session {
        lappend sources \
            [file join $root rtl common kcp_rto_estimator.sv] \
            [file join $root rtl rx kcp_rx_parser.sv] \
            [file join $root rtl rx kcp_rx_dispatch.sv] \
            [file join $root rtl rx kcp_rx_reorder.sv] \
            [file join $root rtl rx kcp_rx_message.sv] \
            [file join $root rtl rx kcp_rx_stream.sv] \
            [file join $root rtl rx kcp_rx_core.sv] \
            [file join $root rtl tx kcp_tx_message.sv] \
            [file join $root rtl tx kcp_tx_stream.sv] \
            [file join $root rtl tx kcp_tx_window.sv] \
            [file join $root rtl tx kcp_tx_payload.sv] \
            [file join $root rtl tx kcp_tx_segment.sv] \
            [file join $root rtl tx kcp_tx_ack_aggregate.sv] \
            [file join $root rtl tx kcp_tx_probe.sv] \
            [file join $root rtl tx kcp_tx_arbiter.sv] \
            [file join $root rtl tx kcp_tx_core.sv] \
            [file join $root rtl kcp_session.sv]
    }
    kcp_stack {
        lappend sources \
            [file join $root rtl common kcp_stack_rr_arbiter.sv] \
            [file join $root rtl common kcp_stack_ram_pool.sv] \
            [file join $root rtl common kcp_rto_estimator.sv] \
            [file join $root rtl rx kcp_rx_parser.sv] \
            [file join $root rtl rx kcp_rx_dispatch.sv] \
            [file join $root rtl rx kcp_rx_reorder.sv] \
            [file join $root rtl rx kcp_rx_message.sv] \
            [file join $root rtl rx kcp_rx_stream.sv] \
            [file join $root rtl rx kcp_rx_core.sv] \
            [file join $root rtl tx kcp_tx_message.sv] \
            [file join $root rtl tx kcp_tx_stream.sv] \
            [file join $root rtl tx kcp_tx_window.sv] \
            [file join $root rtl tx kcp_tx_payload.sv] \
            [file join $root rtl tx kcp_tx_segment.sv] \
            [file join $root rtl tx kcp_tx_ack_aggregate.sv] \
            [file join $root rtl tx kcp_tx_probe.sv] \
            [file join $root rtl tx kcp_tx_arbiter.sv] \
            [file join $root rtl tx kcp_tx_core.sv] \
            [file join $root rtl kcp_session.sv] \
            [file join $root rtl kcp_stack.sv] \
            [file join $root rtl host kcp_payload_ram.sv]
    }
    default {
        error "unsupported top: $top"
    }
}

read_verilog -sv $sources

set constraint_file [file join $out_dir clock.xdc]
set constraint_channel [open $constraint_file w]
puts $constraint_channel "create_clock -name core_clk -period $clock_period \[get_ports clk\]"
close $constraint_channel
read_xdc $constraint_file

set synth_options [list]
set synth_directive "Default"
if {[info exists ::env(KCP_SYNTH_DIRECTIVE)]} {
    set synth_directive $::env(KCP_SYNTH_DIRECTIVE)
}
if {$synth_directive ne "Default"} {
    lappend synth_options -directive $synth_directive
}
if {[info exists ::env(KCP_SYNTH_RETIMING)] && $::env(KCP_SYNTH_RETIMING)} {
    lappend synth_options -retiming
}
if {[info exists ::env(KCP_FLATTEN_HIERARCHY)]} {
    lappend synth_options -flatten_hierarchy $::env(KCP_FLATTEN_HIERARCHY)
}
if {$top eq "kcp_rx_core" && [info exists ::env(KCP_RCV_SLOTS)]} {
    lappend synth_options -generic "RCV_SLOTS=$::env(KCP_RCV_SLOTS)"
}
if {$top eq "kcp_session" || $top eq "kcp_stack"} {
    if {[info exists ::env(KCP_MTU)]} {
        lappend synth_options -generic "MTU=$::env(KCP_MTU)"
    }
    if {[info exists ::env(KCP_RCV_SLOTS)]} {
        lappend synth_options -generic "RCV_SLOTS=$::env(KCP_RCV_SLOTS)"
    }
    if {[info exists ::env(KCP_SND_SLOTS)]} {
        lappend synth_options -generic "SND_SLOTS=$::env(KCP_SND_SLOTS)"
    }
}
if {$top eq "kcp_stack"} {
    if {[info exists ::env(KCP_NUM_BANKS)]} {
        lappend synth_options -generic "NUM_BANKS=$::env(KCP_NUM_BANKS)"
    }
    if {[info exists ::env(KCP_RX_POOL_SLOTS)]} {
        lappend synth_options -generic "RX_POOL_SLOTS=$::env(KCP_RX_POOL_SLOTS)"
    }
    if {[info exists ::env(KCP_TX_POOL_SLOTS)]} {
        lappend synth_options -generic "TX_POOL_SLOTS=$::env(KCP_TX_POOL_SLOTS)"
    }
}
synth_design -top $top -part $part -mode out_of_context {*}$synth_options

check_timing -verbose -file [file join $out_dir check_timing.rpt]
report_utilization -file [file join $out_dir utilization.rpt]
report_timing_summary -delay_type max -max_paths 20 -file [file join $out_dir timing_summary.rpt]
report_methodology -file [file join $out_dir methodology.rpt]
write_checkpoint -force [file join $out_dir "${top}_synth.dcp"]

set timing_check_channel [open [file join $out_dir check_timing.rpt] r]
set timing_check_report [read $timing_check_channel]
close $timing_check_channel
if {![regexp {checking loops \(([0-9]+)\)} $timing_check_report unused loop_count]} {
    error "could not determine combinational loop count for $top"
}
if {$loop_count != 0} {
    error "combinational loop check failed for $top: loops=$loop_count"
}
set timing_paths [get_timing_paths -delay_type max -max_paths 1]
if {[llength $timing_paths] == 0} {
    error "no register timing paths found for $top"
}
set worst_slack [get_property SLACK [lindex $timing_paths 0]]
set minimum_slack 2.000
if {[info exists ::env(KCP_MIN_WNS)]} {
    set minimum_slack $::env(KCP_MIN_WNS)
}
if {$worst_slack < $minimum_slack} {
    error "timing target failed for $top: WNS=$worst_slack ns, target>=$minimum_slack ns"
}

puts "VIVADO_PASS top=$top part=$part period=$clock_period WNS=$worst_slack target=$minimum_slack"
