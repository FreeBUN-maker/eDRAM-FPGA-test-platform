"""Cross-check supplied pin/address CSVs; optionally elaborate RTL with pyslang."""
import argparse
import csv
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--lint', action='store_true', help='requires pip install pyslang')
    args = parser.parse_args()
    xdc = (ROOT / 'constraints/board.xdc').read_text()
    pins = dict((port, pin) for pin, port in re.findall(r'PACKAGE_PIN (\S+) \[get_ports \{([^}]+)\}\]', xdc))
    with (ROOT / 'FPGA-instruction/fpga_pin_plan.csv').open(encoding='utf-8-sig', newline='') as f:
        rows = [r for r in csv.DictReader(f) if r['fpga_package_pin'] != 'NA']
    assert len(pins) == len(rows) == 31
    assert len(set(pins.values())) == len(pins), 'duplicate FPGA pins'
    for row in rows:
        assert pins[row['rtl_port']] == row['fpga_package_pin'], f"Pin mismatch: {row['rtl_port']}"
    with (ROOT / 'FPGA-instruction/cell_address_map.csv').open(encoding='utf-8-sig', newline='') as f:
        rows = list(csv.DictReader(f))
    assert len(rows) == 32
    for r in rows:
        cell = int(r['cell_id'])
        assert int(r['addr_decimal']) == (11 - cell if cell < 12 else cell)
    print('PASS: 31 pins and 32 addresses match supplied CSVs')
    if args.lint:
        import pyslang
        compilation = pyslang.ast.Compilation()
        order = ['edram_pkg'] + [p.stem for p in (ROOT / 'rtl').glob('*.sv') if p.stem not in ('edram_pkg', 'clock_reset', 'top_edram')]
        for stem in order:
            compilation.addSyntaxTree(pyslang.syntax.SyntaxTree.fromFile(str(ROOT / 'rtl' / f'{stem}.sv')))
        diagnostics = compilation.getAllDiagnostics()
        errors = [d for d in diagnostics if d.isError()]
        print(pyslang.DiagnosticEngine.reportAll(compilation.sourceManager, diagnostics))
        assert not errors, f'{len(errors)} RTL errors'
        print('PASS: portable RTL elaboration (device primitives still require Vivado)')


if __name__ == '__main__':
    main()
