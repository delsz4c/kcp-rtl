set root [file normalize [file join [file dirname [info script]] ..]]
set out_dir [file join $root build kcp_stack_sim_prj]
set project_name kcp_stack_sim
set part xc7vx690tffg1761-3
set run_sim [expr {$argc > 0 && [lindex $argv 0] eq "-run"}]
set dpi_dir [file join $out_dir dpi]

if {![file exists [file join $root reference kcp ikcp.c]]} {
    error "missing reference/kcp submodule; run: git submodule update --init --recursive"
}

create_project $project_name $out_dir -part $part -force
set_property target_language Verilog [current_project]
set_property simulator_language Mixed [current_project]
set_property target_simulator XSim [current_project]
set_property top kcp_stack [get_filesets sources_1]

set rtl_sources [list \
    [file join $root rtl common kcp_pkg.sv] \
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
    [file join $root rtl host kcp_payload_ram.sv] \
]
add_files -norecurse $rtl_sources
set_property file_type SystemVerilog [get_files *.sv]

set sim_sources [list \
    [file join $root rtl common kcp_axis_sva.sv] \
    [file join $root tb stack kcp_stack_demo_tb.sv] \
    [file join $root tb interop kcp_stack_interop_tb.sv] \
]
add_files -fileset sim_1 -norecurse $sim_sources
set_property file_type SystemVerilog [get_files -of_objects [get_filesets sim_1] *.sv]
set_property verilog_define KCP_ENABLE_SVA [get_filesets sim_1]
set_property top kcp_stack_interop_tb [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
set_property xsim.simulate.runtime {1 ms} [get_filesets sim_1]
set_property xsim.simulate.log_all_signals false [get_filesets sim_1]

update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

set dpi_sources [list \
    [file join $root model kcp_stack_dpi.c] \
    [file join $root model kcp_ref.c] \
    [file join $root reference kcp ikcp.c] \
]
add_files -fileset sim_1 -norecurse $dpi_sources
set_property used_in_simulation false [get_files -of_objects [get_filesets sim_1] *.c]

if {[info exists ::env(VIVADO_ROOT)]} {
    set vivado_root [file normalize $::env(VIVADO_ROOT)]
} else {
    set executable_dir [file dirname [info nameofexecutable]]
    set vivado_root ""
    foreach candidate [list \
        [file join $executable_dir ..] \
        [file join $executable_dir .. ..] \
        [file join $executable_dir .. .. ..]] {
        set candidate [file normalize $candidate]
        if {[file exists [file join $candidate data xsim include svdpi.h]]} {
            set vivado_root $candidate
            break
        }
    }
    if {$vivado_root eq ""} {
        error "could not locate the Vivado installation; set VIVADO_ROOT"
    }
}
set tool_suffix [expr {$::tcl_platform(platform) eq "windows" ? ".bat" : ""}]
set xsc_bin [file join $vivado_root bin xsc$tool_suffix]
if {![file exists $xsc_bin]} {
    error "missing $xsc_bin"
}

file mkdir $dpi_dir
set xsc_command [list]
if {$::tcl_platform(platform) eq "windows"} {
    lappend xsc_command cmd.exe /c
}
lappend xsc_command $xsc_bin \
    -gcc_compile_options "-std=c99 -O2 -Wall -Wextra -Werror -Wno-error=attributes -Wno-unused-parameter" \
    -gcc_compile_options "-I[file join $root model]" \
    -gcc_compile_options "-I[file join $root reference kcp]" \
    -gcc_compile_options "-I[file join $vivado_root data xsim include]" \
    {*}$dpi_sources
set previous_dir [pwd]
cd $dpi_dir
if {[catch {exec -ignorestderr {*}$xsc_command} xsc_output]} {
    cd $previous_dir
    error "xsc failed: $xsc_output"
}
cd $previous_dir
puts $xsc_output
set dpi_root [file join $dpi_dir xsim.dir work xsc]
if {![file exists [file join $dpi_root dpi.a]] &&
    ![file exists [file join $dpi_root dpi.so]]} {
    error "xsc did not create a DPI library in $dpi_root"
}
set_property xsim.elaborate.xelab.more_options \
    " --sv_lib dpi --sv_root $dpi_root" [get_filesets sim_1]

puts "KCP_STACK_PRJ_READY [file join $out_dir ${project_name}.xpr]"

if {$run_sim} {
    reset_simulation
    launch_simulation
    run all
    catch {close_sim}
    set simulate_log [file join $out_dir ${project_name}.sim sim_1 behav xsim simulate.log]
    if {![file exists $simulate_log]} {
        error "simulation did not create $simulate_log"
    }
    set channel [open $simulate_log r]
    set simulate_output [read $channel]
    close $channel
    if {![regexp {KCP_STACK_INTEROP_PASS sessions=4} $simulate_output]} {
        error "four-session golden C simulation failed; see $simulate_log"
    }
}
