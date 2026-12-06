# The worst hold paths of the Pocket core in the fast corner (run with quartus_sta -t in the
# project directory after a build).
project_open ap_core
create_timing_netlist -model fast
read_sdc
update_timing_netlist
foreach_in_collection p [get_timing_paths -hold -npaths 8] {
    post_message -type info [format "hold %7.3f ns  %s  ->  %s  (%s -> %s)" [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]] [get_clock_info -name [get_path_info $p -from_clock]] [get_clock_info -name [get_path_info $p -to_clock]]]
}
delete_timing_netlist
project_close
