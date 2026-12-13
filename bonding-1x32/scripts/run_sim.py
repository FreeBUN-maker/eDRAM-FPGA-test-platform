"""Compile/run self-checking RTL with Icarus; Windows may use WSL Ubuntu."""
import argparse
import math
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'pc'))
from protocol import ACK, RESULT, DONE, Decoder, decode_ack, decode_result, decode_done


def run(command, cwd):
    if shutil.which(command[0]):
        actual = command
    elif sys.platform == 'win32' and shutil.which('wsl'):
        actual = ['wsl', '-d', 'Ubuntu', '--cd', str(cwd), '--'] + command
    else:
        raise RuntimeError('Install iverilog + vvp, or WSL Ubuntu with iverilog')
    subprocess.run(actual, cwd=cwd, check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--test', choices=('all', 'system', 'seq', 'adc', 'faults', 'packet'), default='all')
    parser.add_argument('--adc-delay-ns', type=float, default=4.2, help='total external arrival delay for system model')
    args = parser.parse_args()
    if not math.isfinite(args.adc_delay_ns) or args.adc_delay_ns<0:
        parser.error('--adc-delay-ns must be finite and nonnegative')
    work = ROOT / 'build/sim'
    work.mkdir(parents=True, exist_ok=True)
    rtl = ['edram_pkg'] + [p.stem for p in (ROOT / 'rtl').glob('*.sv') if p.stem not in ('edram_pkg', 'clock_reset', 'top_edram')]
    tests = ('seq', 'adc', 'packet', 'faults', 'system') if args.test == 'all' else (args.test,)
    for test in tests:
        output = f'build/sim/{test}'
        generics = [f'-Ptb_system.ADC_DELAY_PS={round(args.adc_delay_ns*1000)}'] if test == 'system' else []
        run(['iverilog', '-g2012', '-s', f'tb_{test}', '-o', output] + generics +
            [f'rtl/{name}.sv' for name in rtl] + ['sim/ad9235_model.sv', f'sim/tb_{test}.sv'], ROOT)
        run(['vvp', test], work)
        if test == 'system':
            d = Decoder()
            packets = d.feed(bytes.fromhex((work / 'uart_output.hex').read_text()))
            assert not d.crc_errors, 'RTL TX CRC mismatch'
            acks = [decode_ack(p.payload) for p in packets if p.kind == ACK]
            assert [a['status'] for a in acks] == [0, 6, 4, 2, 0, 4, 0, 0, 0, 0, 0, 0], acks
            results = [decode_result(p.payload) for p in packets if p.kind == RESULT]
            assert len(results) == 5, f'result count {len(results)}'
            assert [r['cell_id'] for r in results] == [0, 11, 12, 12, 12]
            assert [r['write_bit'] for r in results] == [1, 0, 1, 1, 1]
            assert results[-1]['pulse_tick'] - results[-2]['pulse_tick'] == 200_000
            for r in results:
                assert len(r['samples']) == 16
                assert r['flags'] & 14 == 14
                for i, sample in enumerate(r['samples']):
                    tick = r['first_aperture_tick'] + 2 * i
                    assert sample & 4095 == tick & 4095
                    assert (sample >> 12) & 1 == (tick >> 5) & 1
                last_baseline = r['pulse_tick'] - 2 + ((r['pulse_tick'] - r['first_aperture_tick']) % 2)
                assert r['baseline_code'] == (last_baseline & 4095)
            dones = [decode_done(p.payload) for p in packets if p.kind == DONE]
            assert len(dones) == 5 and all(d['reason'] == 0 for d in dones)
            print('PASS: real UART frames, CRC, ACK/NACK, windows, OTR, timestamps and 64-bit config decoded by PC')


if __name__ == '__main__':
    main()
