# The worst setup paths of the Pocket core, slow corner (copied next to the project and run
# with quartus_sta -t by tools/pocket_paths.sh).
project_open ap_core
create_timing_netlist -model slow
read_sdc
update_timing_netlist
foreach_in_collection p [get_timing_paths -setup -npaths 14] {
    post_message -type info [format "path %7.3f ns  %s  ->  %s" [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]]]
}
delete_timing_netlist
project_close
