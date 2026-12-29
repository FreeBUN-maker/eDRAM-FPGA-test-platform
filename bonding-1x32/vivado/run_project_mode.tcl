# Project-mode stages and environment overrides follow ../no-bonding.
# Default is project+sources+constraints+simulate. No automatic programming.
namespace eval edram_project {
  variable root [file normalize [file join [file dirname [info script]] ..]]
  proc option {key fallback} {
    set name EDRAM_VIVADO_$key
    if {[info exists ::$name]} {return [set ::$name]}
    if {[info exists ::env($name)]} {return $::env($name)}
    return $fallback
  }
  proc complete {name} {
    set status [get_property STATUS [get_runs $name]]
    if {[get_property PROGRESS [get_runs $name]] ne "100%" || [regexp -nocase {error|fail|cancel} $status]} {
      error "$name failed: $status"
    }
  }
  proc run {} {
    variable root
    source [file join $root vivado sources.tcl]
    set f [open [file join $root vivado config.json] r]
    set config [read $f]
    close $f
    foreach key {name part top default_library target_language} {
      if {![regexp [format {"%s"\s*:\s*"([^"]+)"} $key] $config -> value]} {error "Missing project.$key"}
      set project($key) $value
    }
    set sources [edram_vivado::resolve_sources]
    set stages [string map {, " "} [option STAGES {project sources constraints simulate}]]
    if {$stages eq "all"} {set stages {project sources constraints simulate synth impl bitstream}}
    foreach stage $stages {
      if {$stage ni {project sources constraints simulate synth impl bitstream}} {error "Unknown stage: $stage"}
    }
    set profile [option CLOCK_PROFILE standard]
    set default_dir build/vivado/$project(name)
    switch -- $profile {
      standard {set clock_defines {}}
      slow {
        set clock_defines {EDRAM_SLOW_R2W}
        append default_dir _20mhz_10mhz
      }
      write_1us {
        set clock_defines {EDRAM_WRITE_1US}
        append default_dir _16mhz_8mhz_write_1us
      }
      default {error "Unknown CLOCK_PROFILE: $profile (expected standard, slow, or write_1us)"}
    }
    set dir [file normalize [file join $root [option PROJECT_DIR $default_dir]]]
    # Recreate is restricted to descendants of this repository's build/ directory.
    set recreate [option RECREATE 0]
    if {$recreate} {
      set build_root [file normalize [file join $root build]]
      set prefix "[string tolower $build_root]/"
      if {[string first $prefix "[string tolower $dir]/"]!=0 || $dir eq $build_root} {
        error "Refusing recreate outside a child of $build_root: $dir"
      }
    }
    foreach key {MIN MAX} {
      set name EDRAM_ADC_DELAY_$key
      # Explicit Tcl values take priority, consistent with EDRAM_VIVADO_*.
      if {![info exists ::$name] && [info exists ::env($name)]} {set ::$name $::env($name)}
      if {[info exists ::$name]} {
        set value [set ::$name]
        # Exclude NaN/Inf, which Tcl may accept as doubles but are not delays.
        if {![regexp {^[+]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$} $value]} {
          error "$name must be finite nonnegative numeric ns"
        }
      }
    }
    set delay_budget_present [expr {[info exists ::EDRAM_ADC_DELAY_MIN] && [info exists ::EDRAM_ADC_DELAY_MAX]}]
    if {$delay_budget_present && ($::EDRAM_ADC_DELAY_MIN<0 || $::EDRAM_ADC_DELAY_MAX<$::EDRAM_ADC_DELAY_MIN)} {
      error "Require 0 <= ADC delay min <= max"
    }
    if {("impl" in $stages || "bitstream" in $stages) && !$delay_budget_present} {
      error "Set EDRAM_ADC_DELAY_MIN/MAX in ns from ADC + clock/data wiring budgets before implementation"
    }
    foreach file {constraints/board.xdc constraints/adc_timing.xdc sim/tb_system.sv sim/ad9235_model.sv} {
      if {![file exists [file join $root $file]]} {error "Missing $file"}
    }
    puts "eDRAM project=$project(name) part=$project(part) top=$project(top) clock_profile=$profile stages=$stages dir=$dir"
    if {$delay_budget_present} {
      puts "ADC external budget: $::EDRAM_ADC_DELAY_MIN .. $::EDRAM_ADC_DELAY_MAX ns (input assumptions, not hardware certification)"
    }
    if {[option VALIDATE_ONLY 0]} {puts {Static validation PASS}; return}
    if {[llength [info commands create_project]]==0} {error "Run inside Vivado; or set EDRAM_VIVADO_VALIDATE_ONLY=1"}
    if {[llength [get_parts -quiet $project(part)]]!=1} {
      error "Target part $project(part) is not installed. Add Zynq UltraScale+ MPSoC production device support using the Vivado installer; ES-only support is insufficient."
    }
    set jobs [option JOBS 4]
    if {![string is integer -strict $jobs] || $jobs<1} {error "JOBS must be positive integer"}
    if {"project" in $stages} {
      catch {close_project}
      if {$recreate && [file exists $dir]} {file delete -force $dir}
      if {[file exists [file join $dir $project(name).xpr]]} {open_project [file join $dir $project(name).xpr]} else {
        create_project $project(name) $dir -part $project(part)
      }
      set_property target_language $project(target_language) [current_project]
      set_property part $project(part) [current_project]
      set_property default_lib $project(default_library) [current_project]
    } elseif {[current_project -quiet] eq ""} {open_project [file join $dir $project(name).xpr]}
    foreach fileset {sources_1 sim_1} {
      set fs [get_filesets $fileset]
      set defines [get_property verilog_define $fs]
      set defines [lsearch -all -inline -not -regexp $defines {^(EDRAM_SLOW_R2W|EDRAM_WRITE_1US)(=.*)?$}]
      set_property verilog_define [concat $defines $clock_defines] $fs
    }
    if {"sources" in $stages} {
      add_files -norecurse $sources
      set_property file_type SystemVerilog [get_files $sources]
      set_property top $project(top) [get_filesets sources_1]
      update_compile_order -fileset sources_1
    }
    if {"constraints" in $stages} {
      add_files -fileset constrs_1 -norecurse [list [file join $root constraints board.xdc] [file join $root constraints adc_timing.xdc]]
    }
    # Persist supplied estimates/budgets into XDC; reopening .xpr also works.
    if {$delay_budget_present} {
      set budget_file [file join $dir adc_budget.xdc]
      set f [open $budget_file w]
      puts $f {# External delay budget supplied by the operator/build profile.}
      if {[info exists ::EDRAM_ADC_DELAY_NOTE]} {
        puts $f "# [string map {\n { } \r { }} $::EDRAM_ADC_DELAY_NOTE]"
      }
      puts $f [list set ::EDRAM_ADC_DELAY_MIN $::EDRAM_ADC_DELAY_MIN]
      puts $f [list set ::EDRAM_ADC_DELAY_MAX $::EDRAM_ADC_DELAY_MAX]
      puts $f [format {set_input_delay -clock adc_forwarded -min %s [get_ports {adc_d[*] adc_otr}]} $::EDRAM_ADC_DELAY_MIN]
      puts $f [format {set_input_delay -clock adc_forwarded -max %s [get_ports {adc_d[*] adc_otr}]} $::EDRAM_ADC_DELAY_MAX]
      close $f
      add_files -fileset constrs_1 -norecurse $budget_file
      set_property PROCESSING_ORDER LATE [get_files $budget_file]
    }
    if {"simulate" in $stages} {
      add_files -fileset sim_1 -norecurse [list [file join $root sim tb_system.sv] [file join $root sim ad9235_model.sv]]
      set_property top tb_system [get_filesets sim_1]
      update_compile_order -fileset sim_1
      # XSim 2018 requires a default for synthesizable modules without `timescale.
      set_property -dict [list xsim.elaborate.xelab.more_options {-timescale 1ns/1ps}] [get_filesets sim_1]
      set_property xsim.simulate.runtime all [get_filesets sim_1]
      set marker [file join $dir "$project(name).sim" sim_1 behav xsim system.pass]
      set delays {4.2}
      if {$delay_budget_present} {set delays [lsort -real -unique [list $::EDRAM_ADC_DELAY_MIN $::EDRAM_ADC_DELAY_MAX]]}
      set reports [file join $dir reports]
      file mkdir $reports
      foreach delay $delays {
        set delay_ps [expr {round(1000.0*$delay)}]
        # Model total external arrival delay against ideal forwarded-clock edges.
        # FPGA I/O and routing delays are checked later by STA, not this model.
        set_property generic [list ADC_DELAY_PS=$delay_ps] [get_filesets sim_1]
        if {[file exists $marker]} {file delete $marker}
        puts "Running behavioral system simulation: ADC external delay=$delay ns"
        set failed [catch {launch_simulation -simset sim_1 -mode behavioral} message]
        catch {close_sim}
        if {$failed} {error "Simulation launch/run failed at $delay ns: $message"}
        if {![file exists $marker]} {error "Simulation did not finish self-checks at $delay ns; inspect xsim log ($marker absent)"}
        set f [open $marker r]
        set pass [string trim [read $f]]
        close $f
        if {$pass ne "PASS"} {error "Invalid simulation pass marker at $delay ns"}
        file copy -force $marker [file join $reports simulation_adc_${delay_ps}ps.pass]
        set uart_log [file join [file dirname $marker] uart_output.hex]
        if {[file exists $uart_log]} {
          file copy -force $uart_log [file join $reports uart_adc_${delay_ps}ps.hex]
        }
      }
    }
    if {"synth" in $stages} {
      reset_run synth_1
      launch_runs synth_1 -jobs $jobs
      wait_on_run synth_1
      complete synth_1
    }
    if {"impl" in $stages || "bitstream" in $stages} {
      reset_run impl_1
      launch_runs impl_1 -to_step route_design -jobs $jobs
      wait_on_run impl_1
      complete impl_1
      open_run impl_1
      set reports [file join $dir reports]
      file mkdir $reports
      report_timing_summary -report_unconstrained -file [file join $reports timing.rpt]
      report_clocks -file [file join $reports clocks.rpt]
      report_clock_interaction -file [file join $reports clock_interaction.rpt]
      report_cdc -file [file join $reports cdc.rpt]
      report_drc -file [file join $reports drc.rpt]
      set adc_ports [get_ports {adc_d[*] adc_otr}]
      if {[llength $adc_ports]!=13} {error "Expected 12 ADC data inputs plus OTR"}
      foreach delay {max min} {
        set path [get_timing_paths -delay_type $delay -max_paths 1]
        if {[llength $path]==0 || [get_property SLACK $path]<0} {error "Timing failed ($delay); inspect reports"}
        report_timing -from $adc_ports -delay_type $delay -max_paths 13 -path_type full_clock_expanded -file [file join $reports adc_${delay}.rpt]
        foreach port $adc_ports {
          set path [get_timing_paths -from $port -delay_type $delay -max_paths 1]
          if {[llength $path]==0} {error "No timed ADC path from $port ($delay); check input constraints"}
          set slack [get_property SLACK $path]
          if {![string is double -strict $slack] || $slack<0} {error "ADC timing failed: $port ($delay), slack=$slack ns"}
        }
      }
      if {"bitstream" in $stages} {
        write_bitstream -force [file join $dir $project(top).bit]
        puts "Bitstream: [file join $dir $project(top).bit]"
      }
    }
    puts {eDRAM flow complete}
  }
}
edram_project::run
