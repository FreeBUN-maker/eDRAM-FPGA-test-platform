# Vivado Tcl Console:
#   source E:/Files/SEC-Lab/eDRAM/FPGA-code/bonding-1x32/vivado/build_dupont_5_10cm.tcl
# All paths are resolved from this script, independent of the current directory.
#
# INITIAL LAB ESTIMATE, not a measured or guaranteed hardware timing envelope:
#   AD9235 Rev.D Figure 2:               tPD 2.0 .. 6.0 ns
#   Clock jumper + data jumper:          ~0.5 .. 1.4 ns total
#       (each 5..10 cm, assumed propagation 5..7 ps/mm)
#   Combined clock/data PCB paths:       assumed <=1.0 ns (~14 cm total FR4)
#   Additional late-arrival allowance:   0.6 ns
#   Upper estimate:                      6.0 + 1.4 + 1.0 + 0.6 = 9.0 ns
#   Early bound:                         2.0 ns (ignore positive wiring delay)
# The allowances do not certify arbitrary jumper capacitance/reflections.
# Re-evaluate this budget if PCB paths exceed the assumption, the harness gets
# longer, or measurements show later settling / earlier transitions.

set ::EDRAM_ADC_DELAY_MIN 2.0
set ::EDRAM_ADC_DELAY_MAX 9.0
set ::EDRAM_ADC_DELAY_NOTE {INITIAL ESTIMATE: individual 5-10 cm Dupont jumpers; PCB clock+data flight <=1 ns assumed; hardware validation pending}

set ::EDRAM_VIVADO_STAGES {project sources constraints simulate synth impl bitstream}
# No project deletion and no automatic JTAG programming.
set ::EDRAM_VIVADO_RECREATE 0
# Override before sourcing this file if desired; otherwise the main flow uses 4.
# set ::EDRAM_VIVADO_JOBS 4

puts {Using provisional ADC external input delay range 2.0 .. 9.0 ns.}
puts {Functional simulation will exercise both endpoints; routed timing must also pass.}
source [file join [file dirname [file normalize [info script]]] run_project_mode.tcl]
