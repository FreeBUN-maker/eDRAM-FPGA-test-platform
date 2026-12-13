# Reference edge is the RISING ADC output-update edge.
# Input delays are literal commands in generated adc_budget.xdc (LATE).
# Vivado 2018 does not support control-flow commands such as if inside XDC.
create_generated_clock -name adc_forwarded -source [get_pins u_clocks/u_adc_buf/O] -divide_by 1 [get_ports adc_clk_out]
