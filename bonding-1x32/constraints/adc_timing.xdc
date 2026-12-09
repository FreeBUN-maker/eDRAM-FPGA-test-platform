# run_project_mode.tcl sets these from measured/budgeted round-trip delays.
# Reference edge is the RISING launch edge, despite falling-edge capture.
create_generated_clock -name adc_forwarded -source [get_pins u_clocks/u_adc_buf/O] -divide_by 1 [get_ports adc_clk_out]
if {[info exists ::EDRAM_ADC_DELAY_MIN] && [info exists ::EDRAM_ADC_DELAY_MAX]} {
  set_input_delay -clock adc_forwarded -min $::EDRAM_ADC_DELAY_MIN [get_ports {adc_d[*] adc_otr}]
  set_input_delay -clock adc_forwarded -max $::EDRAM_ADC_DELAY_MAX [get_ports {adc_d[*] adc_otr}]
} else {
  puts {WARNING: ADC input delays absent; this project is for simulation/exploratory synthesis only.}
}
