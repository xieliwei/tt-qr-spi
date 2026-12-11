# Sign-off timing constraints. Place and route still use the flow's default
# constraints, so this file does not change the layout.
#
# The first part repeats those defaults. The second part gives the latches a
# clock, which the defaults do not, so their write and read paths are timed.

set period $::env(CLOCK_PERIOD)
create_clock -name clk -period $period [get_ports clk]
set_clock_transition 0.15 [get_clocks clk]
set_clock_uncertainty 0.25 [get_clocks clk]
set_propagated_clock [get_clocks clk]

set io_delay [expr {$period * 0.2}]
set ins [get_ports {rst_n ena ui_in[*] uio_in[*]}]
set_input_delay $io_delay -clock [get_clocks clk] $ins
set_output_delay $io_delay -clock [get_clocks clk] [all_outputs]
set_driving_cell -lib_cell gf180mcu_fd_sc_mcu7t5v0__inv_1 -pin ZN $ins
set_driving_cell -lib_cell gf180mcu_fd_sc_mcu7t5v0__inv_4 -pin ZN [get_ports clk]
set_load 0.0729 [all_outputs]
set_timing_derate -early 0.95
set_timing_derate -late 1.05
set_max_transition 3.0 [current_design]
set_max_capacitance 0.2 [current_design]
set_max_fanout 10 [current_design]

# Latches: text RAM, colour registers, voice periods. Each enable is a write
# strobe made by flip-flops. It is set on one clk edge and cleared on the next,
# at most once per SPI byte. Declared here as a clock that is high for one clk
# period in every two, which is more often than it can happen.
set lat [get_cells -filter "ref_name =~ *latq_1" *]
create_generated_clock -name lat_en -source [get_ports clk] -master_clock [get_clocks clk] \
    -edges {1 3 5} -add [get_pins -of_objects $lat -filter "name == E"]
set_propagated_clock [get_clocks lat_en]

# Write. The byte is captured by clk one edge before its latch opens, and the
# data does not change again until at least one edge after the latch closes:
# SCK is at most clk/4, and at reset the enable is released one edge before
# the data. Setup is checked against the opening edge with no time borrowing.
# Hold is checked against data launched one clk edge after the closing edge.
set_max_time_borrow 0 $lat
set_multicycle_path 2 -setup -start -from [get_clocks clk] -to [get_clocks lat_en]
set_multicycle_path 2 -hold -start -from [get_clocks clk] -to [get_clocks lat_en]
