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
    set dir [file normalize [file join $root [option PROJECT_DIR build/vivado/$project(name)]]]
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
      if {[info exists ::env($name)]} {set ::$name $::env($name)}
      if {[info exists ::$name] && ![string is double -strict [set ::$name]]} {error "$name must be numeric ns"}
    }
    set signed_off [expr {[info exists ::EDRAM_ADC_DELAY_MIN] && [info exists ::EDRAM_ADC_DELAY_MAX]}]
    if {$signed_off && ($::EDRAM_ADC_DELAY_MIN<0 || $::EDRAM_ADC_DELAY_MAX<$::EDRAM_ADC_DELAY_MIN)} {
      error "Require 0 <= ADC delay min <= max"
    }
    if {("impl" in $stages || "bitstream" in $stages) && !$signed_off} {
      error "Set EDRAM_ADC_DELAY_MIN/MAX in ns from ADC + clock/data wiring budgets before implementation"
    }
    foreach file {constraints/board.xdc constraints/adc_timing.xdc sim/tb_system.sv sim/ad9235_model.sv} {
      if {![file exists [file join $root $file]]} {error "Missing $file"}
    }
    puts "eDRAM project=$project(name) part=$project(part) top=$project(top) stages=$stages dir=$dir"
    if {[option VALIDATE_ONLY 0]} {puts {Static validation PASS}; return}
    if {[llength [info commands create_project]]==0} {error "Run inside Vivado; or set EDRAM_VIVADO_VALIDATE_ONLY=1"}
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
    if {"sources" in $stages} {
      add_files -norecurse $sources
      set_property file_type SystemVerilog [get_files $sources]
      set_property top $project(top) [get_filesets sources_1]
      update_compile_order -fileset sources_1
    }
    if {"constraints" in $stages} {
      add_files -fileset constrs_1 -norecurse [list [file join $root constraints board.xdc] [file join $root constraints adc_timing.xdc]]
    }
    # Persist measured values into a generated XDC: reopening the .xpr also works.
    if {$signed_off} {
      set budget_file [file join $dir adc_budget.xdc]
      set f [open $budget_file w]
      puts $f [list set ::EDRAM_ADC_DELAY_MIN $::EDRAM_ADC_DELAY_MIN]
      puts $f [list set ::EDRAM_ADC_DELAY_MAX $::EDRAM_ADC_DELAY_MAX]
      close $f
      add_files -fileset constrs_1 -norecurse $budget_file
      set_property PROCESSING_ORDER EARLY [get_files $budget_file]
    }
    if {"simulate" in $stages} {
      add_files -fileset sim_1 -norecurse [list [file join $root sim tb_system.sv] [file join $root sim ad9235_model.sv]]
      set_property top tb_system [get_filesets sim_1]
      set_property xsim.simulate.runtime all [get_filesets sim_1]
      set marker [file join $dir "$project(name).sim" sim_1 behav xsim system.pass]
      if {[file exists $marker]} {file delete $marker}
      set failed [catch {launch_simulation -simset sim_1 -mode behavioral} message]
      catch {close_sim}
      if {$failed} {error "Simulation launch/run failed: $message"}
      if {![file exists $marker]} {error "Simulation did not finish self-checks; inspect xsim log ($marker absent)"}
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
      foreach delay {max min} {
        set path [get_timing_paths -delay_type $delay -max_paths 1]
        if {[llength $path]==0 || [get_property SLACK $path]<0} {error "Timing failed ($delay); inspect reports"}
      }
      if {"bitstream" in $stages} {
        write_bitstream -force [file join $dir $project(top).bit]
      }
    }
    puts {eDRAM flow complete}
  }
}
edram_project::run
