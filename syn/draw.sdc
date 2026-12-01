# draw.sdc -- timing constraints for draw_system (Agilex 5, Quartus Prime Pro).
#
# What Quartus needs to know to check the design runs fast enough:
#   * clk_50: the board oscillator. VIDEO_PLL turns it into the 100 MHz
#     system clock (and 20 MHz for the MIPI bridge). In Quartus Pro the PLL
#     IP writes the constraints for its own output clocks, so they are not
#     repeated here.
#   * mipi_pixel_clk: the D8M camera's pixel clock (~25 MHz). It is not
#     related to our PLL: video_store samples the camera signals in the
#     system clock domain, so paths between the two are not timed.
#   * Buttons and reset are asynchronous (synchronised in the design).
#
# After compiling, check the Timing Analyzer: setup and hold slack must be
# >= 0 for the 100 MHz PLL output clock.

create_clock -name clk_50         -period 20.000 [get_ports clk_50]
create_clock -name mipi_pixel_clk -period 40.000 [get_ports mipi_pixel_clk]

derive_clock_uncertainty

# The camera clock is unrelated to every other clock.
set_clock_groups -asynchronous -group [get_clocks mipi_pixel_clk]

# Push-buttons and reset: asynchronous inputs, synchronised in the design.
set_false_path -from [get_ports {keys_n[*] done_n reset_n}]

# Status LED: no timing requirement.
set_false_path -to [get_ports led_missed]
