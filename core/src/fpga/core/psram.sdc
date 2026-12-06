#
# The two PSRAM chips of the Model 1 core (rtl/m1/m1_pocket.sv, rtl/psram/psram_burst.sv).
# Normal build only: the PSRAM test build (tools/build_psramtest.sh) leaves this file out and
# brings core/psram_test.sdc.
#
# Each chip clock (cram0_clk, cram1_clk) is an output of the SDRAM PLL (pll_sdram, instance
# pll_sd: counter 1 and 2, 11111 ps) forwarded through a DDIO register. All other cram pins are
# IO registers on clk_74a, and A/DQ come back into DDIO input registers on clk_74a. clk_74a, the
# PLL outputs and the forwarded clocks are one synchronous domain: never put them into separate
# asynchronous clock groups, or the checks below disappear.
#
create_generated_clock -name cram0_clk_pin \
    -source [get_pins {ic|pll_sd|altera_pll_i|cyclonev_pll|counter[1].output_counter|divclk}] \
    [get_ports {cram0_clk}]
create_generated_clock -name cram1_clk_pin \
    -source [get_pins {ic|pll_sd|altera_pll_i|cyclonev_pll|counter[2].output_counter|divclk}] \
    [get_ports {cram1_clk}]

# chip timing (AS1C8M16PL, burst: setup tSP 3.0 / hold tHD 2.0 ns; CLK to output tACLK 7.0 ns
# of the 108 MHz grade (the PlayStation core runs these chips at 101.6 MHz), output hold tKOH
# 2.0 ns), plus 0.3 ns of board delay each way. The phase is the middle of the window the PSRAM
# test build measured on the Pocket (55 of 80 phase steps passed on both chips with capture 2).
set cram0_out [get_ports {cram0_a[*] cram0_dq[*] cram0_adv_n cram0_cre cram0_ce0_n cram0_ce1_n cram0_oe_n cram0_we_n cram0_ub_n cram0_lb_n}]
set cram1_out [get_ports {cram1_a[*] cram1_dq[*] cram1_adv_n cram1_cre cram1_ce0_n cram1_ce1_n cram1_oe_n cram1_we_n cram1_ub_n cram1_lb_n}]
set_output_delay -clock cram0_clk_pin -max 3.3 $cram0_out
set_output_delay -clock cram0_clk_pin -min -2.3 $cram0_out
set_output_delay -clock cram1_clk_pin -max 3.3 $cram1_out
set_output_delay -clock cram1_clk_pin -min -2.3 $cram1_out
set_input_delay -clock cram0_clk_pin -max 7.6 [get_ports {cram0_dq[*]}]
set_input_delay -clock cram0_clk_pin -min 2.6 [get_ports {cram0_dq[*]}]
set_input_delay -clock cram1_clk_pin -max 7.6 [get_ports {cram1_dq[*]}]
set_input_delay -clock cram1_clk_pin -min 2.6 [get_ports {cram1_dq[*]}]

# psram_burst uses capture setting 2: the rising-edge DDIO register (dataout_h) takes the
# halfword the chip launched with the edge that took the pins of slot k at the clk_74a edge of
# slot k+2: multicycle 2, the hold check staying at the edge before. The falling-edge registers
# are not used.
set_multicycle_path -setup -end 2 -from [get_clocks {cram0_clk_pin cram1_clk_pin}] -to [get_registers {*cram*_dq_ddio*dataout_h*}]
set_false_path -from [get_clocks {cram0_clk_pin cram1_clk_pin}] -to [get_registers {*cram*_dq_ddio*ddio_ina*}]

# PLL output jitter on a regular IO (Cyclone V tOUTPJ_IO) beyond what Quartus derives, as for
# the SDRAM
set_clock_uncertainty -add -from [get_clocks clk_74a] -to [get_clocks {cram0_clk_pin cram1_clk_pin}] 0.3
set_clock_uncertainty -add -from [get_clocks {cram0_clk_pin cram1_clk_pin}] -to [get_clocks clk_74a] 0.3
