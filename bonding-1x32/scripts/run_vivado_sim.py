"""Windows XSim regressions without a project, device package, or attached board."""
import argparse
import math
import os
from pathlib import Path
import re
import shutil
import subprocess

from run_sim import ROOT, validate_uart_output


def invoke(bin_dir, tool, args, work, log_name):
    executable = bin_dir / (tool + '.bat')
    if not executable.is_file():
        raise FileNotFoundError(executable)
    log = work / log_name
    log.unlink(missing_ok=True)
    # Quote every argument in the batch file, including NAME=VALUE. cmd.exe can
    # split unquoted '=' before xelab receives --generic_top (Vivado 2018.3).
    command = 'call ' + ' '.join('"' + str(x) + '"' for x in (executable, *args))
    batch = work / f'run_{tool}.cmd'
    batch.write_text('@echo off\n' + command + '\nexit /b %errorlevel%\n', encoding='mbcs')
    subprocess.run([os.environ.get('COMSPEC', 'cmd.exe'), '/d', '/c', str(batch)], cwd=work, check=True)
    # Some 2018 batch launchers return zero even when the underlying tool fails.
    if not log.is_file():
        raise RuntimeError(f'{tool} did not create {log}')
    content = log.read_text(encoding='utf-8', errors='replace')
    if re.search(r'^\s*(?:ERROR|FATAL)\s*:', content, re.MULTILINE | re.IGNORECASE):
        raise RuntimeError(f'{tool} reported errors; inspect {log}')
    return content


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vivado-bin', type=Path, required=True, help='Vivado/<version>/bin directory')
    parser.add_argument('--test', choices=('all', 'system', 'seq', 'adc', 'packet', 'faults', 'fifo'), default='all')
    parser.add_argument('--adc-delay-ns', type=float, default=9.0)
    args = parser.parse_args()
    if os.name != 'nt':
        parser.error('This launcher uses Windows Vivado batch files')
    if not math.isfinite(args.adc_delay_ns) or args.adc_delay_ns<0:
        parser.error('--adc-delay-ns must be finite and nonnegative')
    bin_dir = args.vivado_bin.resolve()
    delay_ps = round(args.adc_delay_ns*1000)
    work = ROOT / 'build' / 'xsim_native' / f'adc_{delay_ps}ps'
    work.mkdir(parents=True, exist_ok=True)
    tests = ('seq', 'adc', 'packet', 'fifo', 'faults', 'system') if args.test == 'all' else (args.test,)
    rtl = [ROOT / 'rtl/edram_pkg.sv'] + sorted(p for p in (ROOT / 'rtl').glob('*.sv') if p.stem!='edram_pkg')
    sources = rtl + [ROOT / 'sim/ad9235_model.sv'] + [ROOT / f'sim/tb_{test}.sv' for test in tests]
    invoke(bin_dir, 'xvlog', ['-sv', *sources, '-log', 'compile.log'], work, 'compile.log')
    for test in tests:
        snapshot = f'edram_{test}_{delay_ps}ps'
        generics = ['-generic_top', f'ADC_DELAY_PS={delay_ps}'] if test=='system' else []
        invoke(bin_dir, 'xelab', ['-debug', 'typical', '-mt', '4', '-timescale', '1ns/1ps',
               *generics, f'work.tb_{test}', '-s', snapshot, '-log', f'elaborate_{test}.log'],
               work, f'elaborate_{test}.log')
        if test=='system':
            (work / 'system.pass').unlink(missing_ok=True)
        content = invoke(bin_dir, 'xsim', [snapshot, '-runall', '-log', f'simulate_{test}.log'],
                         work, f'simulate_{test}.log')
        if f'PASS tb_{test}' not in content:
            raise RuntimeError(f'{test} did not reach its self-check PASS; inspect {work}')
        if test=='system':
            if not (work / 'system.pass').is_file():
                raise RuntimeError('System simulation PASS marker missing')
            validate_uart_output(work / 'uart_output.hex')
            shutil.copyfile(work / 'uart_output.hex', work / f'uart_adc_{delay_ps}ps.hex')
        print(f'PASS Vivado XSim {test}: {work}', flush=True)


if __name__ == '__main__':
    main()
