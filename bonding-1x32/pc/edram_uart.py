"""Windows/Linux serial CLI. Run python pc/edram_uart.py --help."""
import argparse
from collections import deque
import csv
from dataclasses import asdict
from datetime import datetime, timezone
import json
from pathlib import Path
import struct
import sys
import time

from protocol import (ACK, RESULT, DONE, CMD, PING, STATUS, CONFIG, ARM, WRITE,
                      READ, RUN, ABORT, DISARM, CLK_HZ, STATUS_NAMES, Config,
                      Decoder, frame, decode_ack, decode_result, decode_done)

# Inverse of cell_to_addr in rtl/edram_pkg.sv, in ascending hardware address order.
CELLS_BY_ADDRESS = (*range(11, -1, -1), *range(12, 32))
CELL_PHYSICAL_ADDRESSES = {cell: address for address, cell in enumerate(CELLS_BY_ADDRESS)}


class Link:
    def __init__(self, serial_port, raw_file=None):
        self.serial = serial_port
        self.raw_file = raw_file
        self.decoder = Decoder()
        self.queue = deque()
        self.sequence = 0
        self.on_event = lambda packet: None

    def receive(self, deadline):
        while time.monotonic() < deadline:
            if self.queue:
                return self.queue.popleft()
            data = self.serial.read(max(1, min(self.serial.in_waiting, 4096)))
            if data:
                if self.raw_file:
                    self.raw_file.write(data)
                self.queue.extend(self.decoder.feed(data))
        raise TimeoutError('UART response timeout')

    def command(self, op, args=b'', timeout=3):
        self.sequence = (self.sequence + 1) & 0xffffffff
        self.serial.write(frame(CMD, self.sequence, bytes([op]) + args))
        deadline = time.monotonic() + timeout
        while True:
            packet = self.receive(deadline)
            if packet.kind == ACK and packet.sequence == self.sequence:
                ack = decode_ack(packet.payload)
                if ack['op'] != op:
                    raise ValueError('ACK opcode mismatch')
                if ack['status']:
                    code = ack['status']
                    raise RuntimeError(f'FPGA NACK: {STATUS_NAMES[code] if code < len(STATUS_NAMES) else code}')
                return ack
            self.on_event(packet)


class Capture:
    def __init__(self, directory, ua_per_code=None, threshold=None, polarity=1):
        self.directory = directory
        self.ctrl_hz = CLK_HZ
        self.files = []
        self.summary = self.writer('results.csv', ('cell_pa', 'cell_id', 'write_bit', 'pulse_id',
            't_since_write_s', 'pulse_tick', 'baseline_code', 'pulse_code', 'delta_code',
            'current_uA', 'decision', 'otr', 'valid', 'overflow_count', 'missed_pulse_count'))
        self.wave = self.writer('waveforms.csv', ('cell_pa', 'cell_id', 'pulse_id', 'sample_index',
            'aperture_tick', 'adc_code', 'otr'))
        self.ua_per_code, self.threshold, self.polarity = ua_per_code, threshold, polarity
        self.last_seq = None
        self.last_pulse = None
        self.event_gaps = self.pulse_gaps = self.rows = 0
        self.done = None

    def writer(self, name, fields):
        handle = (self.directory / name).open('w', newline='', encoding='utf-8')
        self.files.append(handle)
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        return writer

    def event(self, packet):
        if packet.kind not in (RESULT, DONE):
            return
        if self.last_seq is not None:
            self.event_gaps += (packet.sequence - self.last_seq - 1) & 0xffffffff
        self.last_seq = packet.sequence
        if packet.kind == DONE:
            self.done = decode_done(packet.payload)
            return
        r = decode_result(packet.payload)
        if self.last_pulse is not None:
            self.pulse_gaps += max(0, r['pulse_id'] - self.last_pulse - 1)
        else:
            self.pulse_gaps += r['pulse_id']
        self.last_pulse = r['pulse_id']
        flags = r['flags']
        valid = (flags & 7) == 6  # baseline + pulse present, OTR absent
        delta = r['pulse_code'] - r['baseline_code']
        cell_id = r['cell_id']
        cell_pa = CELL_PHYSICAL_ADDRESSES.get(cell_id, '')
        self.summary.writerow(dict(cell_pa=cell_pa, cell_id=cell_id, write_bit=r['write_bit'] if flags & 8 else '',
            pulse_id=r['pulse_id'], t_since_write_s=(r['pulse_tick'] - r['write_end']) / self.ctrl_hz if flags & 8 else '',
            pulse_tick=r['pulse_tick'], baseline_code=r['baseline_code'], pulse_code=r['pulse_code'],
            delta_code=delta, current_uA=delta * self.ua_per_code if valid and self.ua_per_code is not None else '',
            decision=int(self.polarity * delta >= self.threshold) if valid and self.threshold is not None else '',
            otr=int(bool(flags & 1)), valid=int(valid), overflow_count=r['overflow_count'],
            missed_pulse_count=r['missed_pulse_count']))
        for i, sample in enumerate(r['samples']):
            self.wave.writerow(dict(cell_pa=cell_pa, cell_id=cell_id, pulse_id=r['pulse_id'], sample_index=i,
                aperture_tick=r['first_aperture_tick'] + i * 2, adc_code=sample & 4095, otr=(sample >> 12) & 1))
        self.rows += 1
        if self.rows % 1000 == 0:
            for handle in self.files:
                handle.flush()
            print(f'{self.rows} pulses, t={(r["pulse_tick"]-r["write_end"])/self.ctrl_hz:.3f}s')

    def close(self):
        for handle in self.files:
            handle.close()


def parse_args(argv=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    global_options = argparse.ArgumentParser(add_help=False)
    global_options.add_argument('--port', help='e.g. COM7 or /dev/ttyUSB0')
    global_options.add_argument('--baud', type=int, default=1_000_000, help='must match bitstream')
    p = argparse.ArgumentParser(
        parents=[global_options],
        description='1x32 eDRAM PL UART, 1 Mbaud 8N1',
        usage='%(prog)s [options] [cell] [bit] operation',
        epilog='Use "%(prog)s --help operation" for operation-specific options.',
    )
    sub = p.add_subparsers(dest='command', required=True, title='operations', prog=p.prog)
    sub.add_parser('ports')
    for name in ('ping', 'status', 'abort', 'disarm'):
        sub.add_parser(name)
    arm = sub.add_parser('arm')
    arm.add_argument('--hardware-confirmed', action='store_true', required=True)

    batch_options = argparse.ArgumentParser(add_help=False)
    batch_options.add_argument('--all', action='store_true',
                               help='omit the cell index and operate on all 32 cells '
                                    'in hardware address order, one second apart')
    # Select the positional arguments before parsing, so options can still appear between cell and bit.
    batch, _ = batch_options.parse_known_args(argv)
    batch_commands = ('read', 'write')
    operands = {'write': ('cell', 'bit'), 'read': ('cell',), 'run': ('cell', 'bit')}
    for name in (*operands, 'configure'):
        s = sub.add_parser(name, parents=[batch_options] if name in batch_commands else [])
        if name in operands:
            if name in batch_commands and batch.all:
                s.set_defaults(cell=None)
            else:
                s.add_argument('cell', type=int, choices=range(32), metavar='cell', help='cell index (0-31)')
            if 'bit' in operands[name]:
                s.add_argument('bit', type=int, choices=(0, 1), metavar='bit', help='bit to write (0 or 1)')
            s.add_argument('--hardware-confirmed', action='store_true', required=True,
                           help='acknowledge that analog pad timing and wiring were measured')
            output = s.add_mutually_exclusive_group()
            output.add_argument('--out', type=Path, help='new capture directory (must not exist)')
            output.add_argument('--capture-root', type=Path,
                                help='parent directory for timestamped captures (default: captures)')
            s.add_argument('--ua-per-code', type=float, help='calibrated signed scale; nominal = 0.0651041667')
            s.add_argument('--threshold', type=float, help='threshold in delta-code units')
            s.add_argument('--polarity', type=int, choices=(-1, 1), default=1)
        s.add_argument('--config', type=Path, help='JSON timing overrides')
        s.add_argument('--seconds', type=float, default=None)
        s.add_argument('--period-us', type=float, default=None)
        s.add_argument('--raw-every', type=int, default=None, help='0 disables raw windows')

    args = None
    if argv and argv[-1] in sub.choices:
        _, remaining = global_options.parse_known_args(argv)
        # In the original layout a leading operation may have a path value named like an operation.
        if (remaining and remaining[-1] == argv[-1]
                and (len(remaining) == 1 or remaining[0] not in sub.choices)):
            command = argv[-1]
            operation = sub.choices[command]
            positions = operands.get(command, ())
            usage_prefix = ('%(prog)s', '[options]')
            usage = ' '.join((*usage_prefix, *positions, command))
            if command in batch_commands:
                usage += '\n       ' + ' '.join((*usage_prefix, '--all', *positions[1:], command))
            trailing = argparse.ArgumentParser(prog=p.prog, usage=usage, add_help=False,
                                               parents=[global_options, operation])
            args = trailing.parse_args(argv[:-1], namespace=argparse.Namespace(command=command))
    if args is None:
        args = p.parse_args(argv)
    if args.command != 'ports' and not args.port:
        p.error('--port is required')
    return args


def capture_operation(link, capture, op, payload, timeout, log):
    capture.done = None
    # The FPGA restarts pulse IDs per operation and keeps event sequence numbers continuous.
    capture.last_pulse = None
    rows_before = capture.rows
    try:
        log['operation_ack'] = link.command(op, payload)
        deadline = time.monotonic() + timeout
        while capture.done is None:
            capture.event(link.receive(deadline))
    except (KeyboardInterrupt, TimeoutError) as exc:
        log['interruption'] = type(exc).__name__
        link.command(ABORT)
        deadline = time.monotonic() + 5
        while capture.done is None:
            capture.event(link.receive(deadline))
    finally:
        log['done'] = capture.done
        log['rows'] = capture.rows - rows_before


def run_capture(link, capture, args, cfg, metadata):
    link.on_event = capture.event
    op = {'write': WRITE, 'read': READ, 'run': RUN}[args.command]
    write_bit = b'' if op == READ else bytes([args.bit])
    timeout = (cfg.duration_ticks / capture.ctrl_hz if op == RUN else 0) + 15
    batch = getattr(args, 'all', False)
    cells = CELLS_BY_ADDRESS if batch else (args.cell,)
    if batch:
        metadata['operations'] = []
    next_start = None
    failed = False
    try:
        for address, cell in enumerate(cells):
            if next_start is not None:
                try:
                    time.sleep(max(0, next_start - time.monotonic()))
                except KeyboardInterrupt:
                    metadata['interruption'] = 'KeyboardInterrupt'
                    link.command(ABORT)
                    failed = True
                    break

            log = metadata
            if batch:
                log = {'address': address, 'cell_id': cell}
                metadata['operations'].append(log)
                action = 'reading' if op == READ else 'writing'
                print(f'{action} cell {cell} (address {address})', flush=True)
                next_start = time.monotonic() + 1
            capture_operation(link, capture, op, bytes([cell]) + write_bit, timeout, log)
            done = log['done']
            failed = bool(log.get('interruption') or done['reason'] or done['overflow_count']
                          or done['missed_pulse_count'] or capture.event_gaps or capture.pulse_gaps
                          or link.decoder.crc_errors or (op != WRITE and done['pulse_count'] != log['rows'])
                          or (batch and op == READ and log['rows'] != 1))
            if failed:
                break
        metadata['final_status'] = link.command(STATUS)
    except (ValueError, RuntimeError, TimeoutError, OSError) as exc:
        metadata['error'] = str(exc)
        raise
    finally:
        metadata.update(rows=capture.rows, event_gaps=capture.event_gaps,
                        pulse_gaps=capture.pulse_gaps, crc_errors=link.decoder.crc_errors)
    if not batch:
        print(json.dumps(metadata['done'], indent=2))
    print(f'Saved {capture.rows} results to {capture.directory}')
    return int(bool(failed or capture.event_gaps or capture.pulse_gaps or link.decoder.crc_errors))


def main(argv=None):
    a = parse_args(argv)
    import serial
    if a.command == 'ports':
        from serial.tools.list_ports import comports
        for port in comports():
            print(f'{port.device}: {port.description}')
        return 0
    overrides = json.loads(a.config.read_text(encoding='utf-8')) if getattr(a, 'config', None) else {}
    experiment = a.command in ('write', 'read', 'run')
    capture = raw = None
    metadata = {'started_utc': datetime.now(timezone.utc).isoformat(), 'command': vars(a).copy()}
    out = None
    if experiment:
        capture_root = a.capture_root or Path('captures')
        out = a.out or capture_root / datetime.now().strftime('%Y%m%d_%H%M%S_%f')
        out.mkdir(parents=True, exist_ok=False)
        capture = Capture(out, a.ua_per_code, a.threshold, a.polarity)
        raw = (out / 'uart_rx.bin').open('wb')
    try:
        with serial.Serial(a.port, a.baud, timeout=0.05, write_timeout=2) as ser:
            link = Link(ser, raw)
            metadata['initial_status'] = link.command(STATUS)
            if metadata['initial_status']['baud'] != a.baud:
                raise ValueError('bitstream baud mismatch')
            if experiment or a.command == 'configure':
                ctrl_hz = metadata['initial_status']['ctrl_hz']
                adc_hz = metadata['initial_status']['adc_hz']
                if adc_hz <= 0 or ctrl_hz != 2 * adc_hz:
                    raise ValueError('expected a 2:1 FPGA control-to-ADC clock ratio')
                if capture:
                    capture.ctrl_hz = ctrl_hz
                defaults = Config(period_ticks=round(ctrl_hz / 1000), duration_ticks=ctrl_hz * 120)
                cfg = Config(**(asdict(defaults) | overrides))
                if a.seconds is not None:
                    cfg.duration_ticks = round(a.seconds * ctrl_hz)
                if a.period_us is not None:
                    cfg.period_ticks = round(a.period_us * ctrl_hz / 1e6)
                if a.raw_every is not None:
                    cfg.raw_every = a.raw_every
                metadata['configured_status'] = link.command(CONFIG, cfg.pack())
            if experiment or a.command == 'arm':
                metadata['armed_status'] = link.command(ARM, b'ARM1')
            if experiment:
                return run_capture(link, capture, a, cfg, metadata)
            if a.command not in ('arm', 'configure'):
                result = link.command({'ping': PING, 'status': STATUS, 'abort': ABORT, 'disarm': DISARM}[a.command])
                print(json.dumps(result, indent=2))
            else:
                print(json.dumps(link.command(STATUS), indent=2))
            return 0
    finally:
        if capture:
            capture.close()
        if raw:
            raw.close()
        if out:
            (out / 'metadata.json').write_text(json.dumps(metadata, indent=2, default=str), encoding='utf-8')


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (ValueError, RuntimeError, TimeoutError, OSError) as e:
        raise SystemExit(str(e))
