# The PSRAM test build's timing in detail (quartus_sta -t, run by tools/psram_sta.sh in
# build/psram/fpga): the worst setup paths into clk_74a, and per chip the IO checks (outputs
# against the chip clock, A/DQ inputs into the DDIO registers), slow and fast corner.
project_open ap_core
foreach model {slow fast} {
    create_timing_netlist -model $model
    read_sdc
    update_timing_netlist
    post_message -type info "=== $model corner"
    foreach_in_collection p [get_timing_paths -setup -to_clock clk_74a -npaths 8] {
        post_message -type info [format "setup %7.3f ns  %s  ->  %s  (launch %s)" [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]] [get_clock_info -name [get_path_info $p -from_clock]]]
    }
    foreach c {0 1} {
        foreach chk {setup hold} {
            set ps [get_timing_paths -$chk -to [get_ports "cram${c}_*"] -npaths 1]
            foreach_in_collection p $ps {
                post_message -type info [format "cram%s out %s %7.3f ns  %s -> %s" $c $chk [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]]]
            }
            set ps [get_timing_paths -$chk -from [get_ports "cram${c}_dq*"] -npaths 1]
            foreach_in_collection p $ps {
                post_message -type info [format "cram%s in  %s %7.3f ns  %s -> %s" $c $chk [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]]]
            }
        }
    }
    delete_timing_netlist
}
project_close
