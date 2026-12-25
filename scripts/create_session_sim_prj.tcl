set root [file normalize [file join [file dirname [info script]] ..]]
set out_dir [file join $root build kcp_session_sim_prj]
set project_name kcp_session_sim
set part xc7vx690tffg1761-3
set run_sim [expr {$argc > 0 && [lindex $argv 0] eq "-run"}]

create_project $project_name $out_dir -part $part -force
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
set_property target_simulator XSim [current_project]
set_property top kcp_session [get_filesets sources_1]

set rtl_sources [list \
    [file join $root rtl common kcp_pkg.sv] \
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
    [file join $root rtl host kcp_payload_ram.sv] \
]
add_files -norecurse $rtl_sources
set_property file_type SystemVerilog [get_files *.sv]

set sim_sources [list \
    [file join $root rtl common kcp_axis_sva.sv] \
    [file join $root tb stream kcp_stream_demo_tb.sv] \
]
add_files -fileset sim_1 -norecurse $sim_sources
set_property file_type SystemVerilog [get_files -of_objects [get_filesets sim_1] *.sv]
set_property verilog_define KCP_ENABLE_SVA [get_filesets sim_1]
set_property top kcp_stream_demo_tb [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
set_property xsim.simulate.runtime {500 us} [get_filesets sim_1]
set_property xsim.simulate.log_all_signals true [get_filesets sim_1]

update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

puts "KCP_SESSION_PRJ_READY [file join $out_dir ${project_name}.xpr]"

if {$run_sim} {
    launch_simulation
    run all
    catch {close_sim}
}
