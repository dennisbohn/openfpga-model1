#
# PSRAM test build only (tools/build_psramtest.sh adds this file): the two PSRAM chips.
#
# Each chip clock (cram0_clk, cram1_clk) is an output of the clk_74a PLL (pll_cram, instance
# pll_sd: counter 1 and 2) forwarded through a DDIO register. All other cram pins are IO
# registers on clk_74a, and A/DQ come back into DDIO input registers on clk_74a. clk_74a, the
# PLL outputs and the forwarded clocks are one synchronous domain: never put them into separate
# asynchronous clock groups, or the checks below disappear.
#
# The phase of the chip clocks is moved at run time by the test (dynamic phase shift, 168 ps a
# step), so these checks hold for the phase compiled into the PLL only.
#
create_generated_clock -name cram0_clk_pin \
    -source [get_pins {ic|pll_sd|altera_pll_i|cyclonev_pll|counter[1].output_counter|divclk}] \
    [get_ports {cram0_clk}]
create_generated_clock -name cram1_clk_pin \
    -source [get_pins {ic|pll_sd|altera_pll_i|cyclonev_pll|counter[2].output_counter|divclk}] \
    [get_ports {cram1_clk}]

# chip timing (AS1C8M16PL, burst: setup tSP 3.0 / hold tHD 2.0 ns; CLK to output tACLK 9.0 ns
# (83 MHz grade; 7.0 for 108 MHz), output hold tKOH 2.0 ns), plus 0.3 ns of board delay each way
set cram0_out [get_ports {cram0_a[*] cram0_dq[*] cram0_adv_n cram0_cre cram0_ce0_n cram0_ce1_n cram0_oe_n cram0_we_n cram0_ub_n cram0_lb_n}]
set cram1_out [get_ports {cram1_a[*] cram1_dq[*] cram1_adv_n cram1_cre cram1_ce0_n cram1_ce1_n cram1_oe_n cram1_we_n cram1_ub_n cram1_lb_n}]
set_output_delay -clock cram0_clk_pin -max 3.3 $cram0_out
set_output_delay -clock cram0_clk_pin -min -2.3 $cram0_out
set_output_delay -clock cram1_clk_pin -max 3.3 $cram1_out
set_output_delay -clock cram1_clk_pin -min -2.3 $cram1_out
set_input_delay -clock cram0_clk_pin -max 9.6 [get_ports {cram0_dq[*]}]
set_input_delay -clock cram0_clk_pin -min 2.6 [get_ports {cram0_dq[*]}]
set_input_delay -clock cram1_clk_pin -max 9.6 [get_ports {cram1_dq[*]}]
set_input_delay -clock cram1_clk_pin -min 2.6 [get_ports {cram1_dq[*]}]

# The read capture is chosen at run time (psram_burst's cap; the test sweeps it with the phase).
# At the compiled phase (9932 ps) the halfword the chip launches with the edge that takes the
# pins of slot k reaches the DDIO input register around the clk_74a edge of slot k+2 (slow
# corner: the chip clock leaves the FPGA 17.0 ns after the edge of slot k, the data is at the
# register 3.0 ns after tACLK); that is capture setting 2 (the rising-edge register,
# dataout_h, one clock after the halfword's data slot): multicycle 2, the hold check staying
# at the edge before. The falling-edge registers (capture settings 1 and 3) are not analysed:
# at this phase their edges lie outside the data window, and the test only uses them where its
# sweep found them to work.
set_multicycle_path -setup -end 2 -from [get_clocks {cram0_clk_pin cram1_clk_pin}] -to [get_registers {*cram*_dq_ddio*dataout_h*}]
set_false_path -from [get_clocks {cram0_clk_pin cram1_clk_pin}] -to [get_registers {*cram*_dq_ddio*ddio_ina*}]

# PLL output jitter on a regular IO (Cyclone V tOUTPJ_IO) beyond what Quartus derives, as for
# the SDRAM
set_clock_uncertainty -add -from [get_clocks clk_74a] -to [get_clocks {cram0_clk_pin cram1_clk_pin}] 0.3
set_clock_uncertainty -add -from [get_clocks {cram0_clk_pin cram1_clk_pin}] -to [get_clocks clk_74a] 0.3
