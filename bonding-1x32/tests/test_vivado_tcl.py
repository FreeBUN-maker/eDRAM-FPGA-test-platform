"""Tcl control-flow tests; Vivado commands are mocked, not FPGA implementation."""
from pathlib import Path
import tempfile
import unittest

try:
    import tkinter
except ImportError:
    tkinter = None

ROOT = Path(__file__).resolve().parents[1]


@unittest.skipIf(tkinter is None, 'Python Tcl/Tk runtime not installed')
class VivadoTclTests(unittest.TestCase):
    def setUp(self):
        self.tcl = tkinter.Tcl()
        for key in ('EDRAM_VIVADO_PROJECT_DIR', 'EDRAM_VIVADO_VALIDATE_ONLY',
                    'EDRAM_VIVADO_JOBS', 'EDRAM_ADC_DELAY_MIN', 'EDRAM_ADC_DELAY_MAX'):
            # Establish local globals to avoid depending on developer shell settings.
            if key == 'EDRAM_VIVADO_JOBS':
                self.tcl.setvar(key, 4)
            elif key == 'EDRAM_VIVADO_VALIDATE_ONLY':
                self.tcl.setvar(key, 1)

    def source(self, file):
        self.tcl.call('source', str(ROOT / 'vivado' / file))

    def test_profile_static_values_and_stages(self):
        self.source('build_dupont_5_10cm.tcl')
        self.assertEqual(float(self.tcl.getvar('EDRAM_ADC_DELAY_MIN')), 2)
        self.assertEqual(float(self.tcl.getvar('EDRAM_ADC_DELAY_MAX')), 9)
        self.assertEqual(self.tcl.splitlist(self.tcl.getvar('EDRAM_VIVADO_STAGES')),
                         ('project', 'sources', 'constraints', 'simulate', 'synth', 'impl', 'bitstream'))

    def test_invalid_delay_rejected(self):
        for value in ('NaN', 'Inf', '-1', 'garbage'):
            with self.subTest(value=value):
                self.tcl.setvar('EDRAM_VIVADO_STAGES', 'impl')
                self.tcl.setvar('EDRAM_ADC_DELAY_MIN', '2.0')
                self.tcl.setvar('EDRAM_ADC_DELAY_MAX', value)
                with self.assertRaises(tkinter.TclError):
                    self.source('run_project_mode.tcl')

    def mock_vivado(self, directory):
        self.tcl.setvar('EDRAM_VIVADO_VALIDATE_ONLY', 0)
        self.tcl.setvar('EDRAM_VIVADO_PROJECT_DIR', str(directory))
        self.tcl.eval(r'''
            set stub_sim_delays {}
            set stub_skip_marker -1
            set stub_bad_adc 0
            set stub_bitstream_written 0
            proc create_project {name dir args} {set ::stub_dir $dir; set ::stub_name $name; file mkdir $dir}
            proc get_parts {args} {return [lindex $args end]}
            proc close_project {} {}
            proc get_filesets {name} {return $name}
            proc get_files {files} {return $files}
            proc current_project {args} {return project}
            proc set_property {key value obj} {
                if {$key eq "generic"} {
                    regexp {ADC_DELAY_PS=([0-9]+)} $value -> ::stub_adc_delay
                }
            }
            proc add_files {args} {}
            proc update_compile_order {args} {}
            proc launch_simulation {args} {
                lappend ::stub_sim_delays $::stub_adc_delay
                if {$::stub_adc_delay==$::stub_skip_marker} {return}
                set path [file join $::stub_dir "$::stub_name.sim" sim_1 behav xsim]
                file mkdir $path
                set f [open [file join $path system.pass] w]; puts $f PASS; close $f
                set f [open [file join $path uart_output.hex] w]; puts $f a5; close $f
            }
            proc close_sim {} {}
            proc get_runs {name} {return $name}
            proc reset_run {args} {}
            proc launch_runs {args} {}
            proc wait_on_run {args} {}
            proc open_run {args} {}
            proc get_property {key obj} {
                switch -- $key {
                    PROGRESS {return 100%}
                    STATUS {return Complete}
                    verilog_define {return {}}
                    SLACK {
                        if {$::stub_bad_adc && $obj eq {adc_d[3]}} {return -0.1}
                        return 0.5
                    }
                    default {error "Unexpected property: $key"}
                }
            }
            proc report_timing_summary {args} {}
            proc report_clocks {args} {}
            proc report_clock_interaction {args} {}
            proc report_cdc {args} {}
            proc report_drc {args} {}
            proc report_timing {args} {}
            proc get_ports {args} {
                set result {adc_otr}
                for {set i 0} {$i<12} {incr i} {lappend result [format {adc_d[%d]} $i]}
                return $result
            }
            proc get_timing_paths {args} {
                set idx [lsearch -exact $args -from]
                if {$idx>=0} {return [lindex $args [expr {$idx+1}]]}
                return global_path
            }
            proc write_bitstream {args} {
                set ::stub_bitstream_written 1
                set f [open [lindex $args end] w]; puts $f {MOCK ONLY}; close $f
            }
        ''')

    def workspace(self):
        build = (ROOT / 'build').resolve()
        build.mkdir(exist_ok=True)
        temp = tempfile.TemporaryDirectory(prefix='tcl_test_', dir=build)
        # TemporaryDirectory cleanup is restricted to a known child of build/.
        assert build in Path(temp.name).resolve().parents
        self.addCleanup(temp.cleanup)
        return Path(temp.name)

    def test_complete_profile_orchestration(self):
        directory = self.workspace()
        self.mock_vivado(directory)
        self.source('build_dupont_5_10cm.tcl')
        self.assertEqual(tuple(map(int, self.tcl.splitlist(self.tcl.getvar('stub_sim_delays')))), (2000, 9000))
        self.assertEqual(int(self.tcl.getvar('stub_bitstream_written')), 1)
        budget = (directory / 'adc_budget.xdc').read_text()
        self.assertIn('INITIAL ESTIMATE', budget)
        self.assertIn('EDRAM_ADC_DELAY_MAX 9.0', budget)
        self.assertIn('set_input_delay -clock adc_forwarded -min 2.0', budget)
        self.assertIn('set_input_delay -clock adc_forwarded -max 9.0', budget)
        self.assertTrue((directory / 'reports/simulation_adc_2000ps.pass').exists())
        self.assertTrue((directory / 'reports/simulation_adc_9000ps.pass').exists())

    def test_failed_second_simulation_blocks_build(self):
        self.mock_vivado(self.workspace())
        self.tcl.setvar('stub_skip_marker', 9000)
        with self.assertRaisesRegex(tkinter.TclError, 'did not finish self-checks at 9.0'):
            self.source('build_dupont_5_10cm.tcl')
        self.assertEqual(int(self.tcl.getvar('stub_bitstream_written')), 0)

    def test_missing_production_device_blocks_project(self):
        self.mock_vivado(self.workspace())
        self.tcl.eval('proc get_parts {args} {return {}}')
        with self.assertRaisesRegex(tkinter.TclError, 'production device support'):
            self.source('build_dupont_5_10cm.tcl')
        self.assertEqual(int(self.tcl.getvar('stub_bitstream_written')), 0)

    def test_adc_slack_failure_blocks_bitstream(self):
        self.mock_vivado(self.workspace())
        self.tcl.setvar('stub_bad_adc', 1)
        with self.assertRaisesRegex(tkinter.TclError, 'ADC timing failed'):
            self.source('build_dupont_5_10cm.tcl')
        self.assertEqual(int(self.tcl.getvar('stub_bitstream_written')), 0)


if __name__ == '__main__':
    unittest.main()
