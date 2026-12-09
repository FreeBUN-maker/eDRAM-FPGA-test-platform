"""Windows/Linux serial CLI. Run python pc/edram_uart.py --help."""
import argparse
from collections import deque
import csv
from dataclasses import asdict
from datetime import datetime, timezone
import json
from pathlib import Path
import struct
import time

from protocol import (ACK, RESULT, DONE, CMD, PING, STATUS, CONFIG, ARM, WRITE,
                      READ, RUN, ABORT, DISARM, CLK_HZ, STATUS_NAMES, Config,
                      Decoder, frame, decode_ack, decode_result, decode_done)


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
        self.files = []
        self.summary = self.writer('results.csv', ('cell_id', 'write_bit', 'pulse_id',
            't_since_write_s', 'pulse_tick', 'baseline_code', 'pulse_code', 'delta_code',
            'current_uA', 'decision', 'otr', 'valid', 'overflow_count', 'missed_pulse_count'))
        self.wave = self.writer('waveforms.csv', ('cell_id', 'pulse_id', 'sample_index',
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
        self.summary.writerow(dict(cell_id=r['cell_id'], write_bit=r['write_bit'] if flags & 8 else '',
            pulse_id=r['pulse_id'], t_since_write_s=(r['pulse_tick'] - r['write_end']) / CLK_HZ if flags & 8 else '',
            pulse_tick=r['pulse_tick'], baseline_code=r['baseline_code'], pulse_code=r['pulse_code'],
            delta_code=delta, current_uA=delta * self.ua_per_code if valid and self.ua_per_code is not None else '',
            decision=int(self.polarity * delta >= self.threshold) if valid and self.threshold is not None else '',
            otr=int(bool(flags & 1)), valid=int(valid), overflow_count=r['overflow_count'],
            missed_pulse_count=r['missed_pulse_count']))
        for i, sample in enumerate(r['samples']):
            self.wave.writerow(dict(cell_id=r['cell_id'], pulse_id=r['pulse_id'], sample_index=i,
                aperture_tick=r['first_aperture_tick'] + i * 2, adc_code=sample & 4095, otr=(sample >> 12) & 1))
        self.rows += 1
        if self.rows % 1000 == 0:
            for handle in self.files:
                handle.flush()
            print(f'{self.rows} pulses, t={(r["pulse_tick"]-r["write_end"])/CLK_HZ:.3f}s')

    def close(self):
        for handle in self.files:
            handle.close()


def parser():
    p = argparse.ArgumentParser(description='1x32 eDRAM PL UART, 1 Mbaud 8N1')
    p.add_argument('--port', help='e.g. COM7 or /dev/ttyUSB0')
    p.add_argument('--baud', type=int, default=1_000_000, help='must match bitstream')
    sub = p.add_subparsers(dest='command', required=True)
    sub.add_parser('ports')
    for name in ('ping', 'status', 'abort', 'disarm'):
        sub.add_parser(name)
    arm = sub.add_parser('arm')
    arm.add_argument('--hardware-confirmed', action='store_true', required=True)
    for name in ('write', 'read', 'run', 'configure'):
        s = sub.add_parser(name)
        if name != 'configure':
            s.add_argument('cell', type=int, choices=range(32))
            if name != 'read':
                s.add_argument('bit', type=int, choices=(0, 1))
            s.add_argument('--hardware-confirmed', action='store_true', required=True,
                           help='acknowledge that analog pad timing and wiring were measured')
            s.add_argument('--out', type=Path, help='new capture directory (must not exist)')
            s.add_argument('--ua-per-code', type=float, help='calibrated signed scale; nominal = 0.0651041667')
            s.add_argument('--threshold', type=float, help='threshold in delta-code units')
            s.add_argument('--polarity', type=int, choices=(-1, 1), default=1)
        s.add_argument('--config', type=Path, help='JSON timing overrides')
        s.add_argument('--seconds', type=float, default=None)
        s.add_argument('--period-us', type=float, default=None)
        s.add_argument('--raw-every', type=int, default=None, help='0 disables raw windows')
    return p


def main(argv=None):
    p = parser()
    a = p.parse_args(argv)
    import serial
    if a.command == 'ports':
        from serial.tools.list_ports import comports
        for port in comports():
            print(f'{port.device}: {port.description}')
        return 0
    if not a.port:
        p.error('--port is required')
    cfg = Config()
    if hasattr(a, 'config'):
        overrides = json.loads(a.config.read_text(encoding='utf-8')) if a.config else {}
        cfg = Config(**(asdict(cfg) | overrides))
        if a.seconds is not None:
            cfg.duration_ticks = round(a.seconds * CLK_HZ)
        if a.period_us is not None:
            cfg.period_ticks = round(a.period_us * CLK_HZ / 1e6)
        if a.raw_every is not None:
            cfg.raw_every = a.raw_every
        cfg.validate()
    experiment = a.command in ('write', 'read', 'run')
    capture = raw = None
    metadata = {'started_utc': datetime.now(timezone.utc).isoformat(), 'command': vars(a).copy()}
    out = None
    if experiment:
        out = a.out or Path('captures') / datetime.now().strftime('%Y%m%d_%H%M%S_%f')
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
                metadata['configured_status'] = link.command(CONFIG, cfg.pack())
            if experiment or a.command == 'arm':
                metadata['armed_status'] = link.command(ARM, b'ARM1')
            if experiment:
                link.on_event = capture.event
                op = {'write': WRITE, 'read': READ, 'run': RUN}[a.command]
                args = bytes([a.cell]) + (bytes([a.bit]) if a.command != 'read' else b'')
                metadata['operation_ack'] = link.command(op, args)
                deadline = time.monotonic() + (cfg.duration_ticks / CLK_HZ if op == RUN else 0) + 15
                try:
                    while capture.done is None:
                        capture.event(link.receive(deadline))
                except (KeyboardInterrupt, TimeoutError) as exc:
                    metadata['interruption'] = type(exc).__name__
                    link.command(ABORT)
                    deadline = time.monotonic() + 5
                    while capture.done is None:
                        capture.event(link.receive(deadline))
                metadata['final_status'] = link.command(STATUS)
                metadata['done'] = capture.done
                metadata['rows'] = capture.rows
                metadata['event_gaps'] = capture.event_gaps
                metadata['pulse_gaps'] = capture.pulse_gaps
                metadata['crc_errors'] = link.decoder.crc_errors
                print(json.dumps(metadata['done'], indent=2))
                print(f'Saved {capture.rows} results to {out}')
                d = capture.done
                return int(bool(d['reason'] or d['overflow_count'] or d['missed_pulse_count'] or
                                capture.event_gaps or capture.pulse_gaps or link.decoder.crc_errors or
                                (a.command != 'write' and d['pulse_count'] != capture.rows)))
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
