read_liberty ../../eda/cells.lib
read_verilog sta_net.v
link_design vector_top
create_clock -name clk -period 5.0 [get_ports clk_i]
set_clock_transition 0.05 [get_clocks clk]
set ins {}
foreach p [all_inputs] {
    set n [get_full_name $p]
    if {$n != "clk_i" && $n != "rst_ni" && $n != "testmode_i"} {lappend ins $p}
}
set_case_analysis 1 [get_ports rst_ni]
set_case_analysis 0 [get_ports testmode_i]
set_input_delay -clock clk 0.25 $ins
set_input_transition 0.05 $ins
set_output_delay -clock clk 0.25 [all_outputs]
set_load 5.0 [all_outputs]
check_setup -verbose -no_clock -unconstrained_endpoints -loops > setup2.txt
puts "CONSTRAINTS input_count [llength $ins] register_count [llength [all_registers -cells]]"
report_worst_slack -digits 5
report_tns -digits 3
report_checks -path_delay max -group_count 3 -digits 5 -fields {slew capacitance} > paths2.txt
report_checks -from [all_registers -clock_pins] -to [all_registers -data_pins] -group_count 1 -path_delay max -digits 5 -fields {slew capacitance} > regpath2.txt
report_checks -path_delay min -group_count 1 -digits 5 > hold2.txt
report_checks -sort_by_slack -group_count 1 -digits 7 -fields {slew capacitance} -path_delay max > critical.txt
report_checks -sort_by_slack -group_count 1 -digits 7 -path_delay min > fastest.txt
exit
