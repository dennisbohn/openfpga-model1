# The worst setup paths of the Pocket core in every slow corner (run with quartus_sta -t in the
# project directory after a build).
project_open ap_core
create_timing_netlist
read_sdc
foreach_in_collection oc [get_available_operating_conditions] {
    set_operating_conditions $oc
    update_timing_netlist
    foreach_in_collection p [get_timing_paths -setup -npaths 3] {
        post_message -type info [format "%s setup %7.3f ns  %s  ->  %s" [get_operating_conditions_info -display_name $oc] [get_path_info $p -slack] [get_node_info -name [get_path_info $p -from]] [get_node_info -name [get_path_info $p -to]]]
    }
}
delete_timing_netlist
project_close
