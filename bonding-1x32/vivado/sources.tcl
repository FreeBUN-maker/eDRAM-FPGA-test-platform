namespace eval edram_vivado {
  variable root [file normalize [file join [file dirname [info script]] ..]]
  variable sources {edram_pkg uart_baud_gen uart_rx uart_tx packet_rx packet_tx
    adc_rx edram_seq pulse_extract result_fifo edram_core clock_reset top_edram}
  proc resolve_sources {} {
    variable root
    variable sources
    set paths {}
    foreach name $sources {
      set path [file join $root rtl ${name}.sv]
      if {![file exists $path]} {error "Missing source: $path"}
      lappend paths $path
    }
    return $paths
  }
}
