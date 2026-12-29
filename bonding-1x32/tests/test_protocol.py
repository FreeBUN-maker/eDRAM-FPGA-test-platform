from contextlib import nullcontext, redirect_stderr, redirect_stdout
import csv
from dataclasses import asdict
import io
import json
from pathlib import Path
import random
import struct
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'pc'))
from protocol import *
from edram_uart import Capture, Link, main, parse_args


class CliTests(unittest.TestCase):
    def test_operation_last_matches_original_argument_order(self):
        cases = (
            ('ports', [], []),
            ('ping', [], []),
            ('status', [], []),
            ('abort', [], []),
            ('disarm', [], []),
            ('arm', [], ['--hardware-confirmed']),
            ('write', ['11', '0'], ['--hardware-confirmed', '--out', 'run']),
            ('read', ['11'], ['--hardware-confirmed', '--threshold', '20']),
            ('run', ['11', '1'], ['--hardware-confirmed', '--seconds', '120',
                                '--capture-root', 'read', '--polarity', '-1']),
            ('configure', [], ['--config', 'status', '--raw-every', '5']),
        )
        for command, operands, options in cases:
            with self.subTest(command=command):
                shared = [] if command == 'ports' else ['--port', 'COM7', '--baud', '1000000']
                original = parse_args([*shared, command, *operands, *options])
                trailing = parse_args([*shared, *options, *operands, command])
                self.assertEqual(trailing.command, command)
                self.assertEqual(trailing, original)

    def test_operation_last_requires_hardware_confirmation(self):
        with redirect_stderr(io.StringIO()) as stderr, self.assertRaises(SystemExit) as error:
            parse_args(['--port', 'COM7', '11', '1', 'run'])
        self.assertEqual(error.exception.code, 2)
        self.assertIn('--hardware-confirmed', stderr.getvalue())

    def test_all_selects_cells_only_for_read_and_write(self):
        shared = ['--port', 'COM7']
        for argv, bit in ((['--hardware-confirmed', '--all', 'read'], None),
                          (['write', '--all', '--hardware-confirmed', '1'], 1)):
            args = parse_args([*shared, *argv])
            self.assertTrue(args.all)
            self.assertIsNone(args.cell)
            self.assertEqual(getattr(args, 'bit', None), bit)
        args = parse_args([*shared, 'write', '11', '--hardware-confirmed', '0'])
        self.assertEqual((args.cell, args.bit, args.all), (11, 0, False))

        for argv in (['--all', '11', 'read'], ['--all', '11', '1', 'write'],
                     ['--all', 'write'], ['--all', '11', '1', 'run']):
            with self.subTest(argv=argv), redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                parse_args([*shared, '--hardware-confirmed', *argv])

    def test_all_runs_in_address_order_with_one_second_between_commands(self):
        address_map = Path(__file__).resolve().parents[1] / 'FPGA-instruction' / 'cell_address_map.csv'
        with address_map.open(encoding='utf-8-sig', newline='') as file:
            mapping = sorted(csv.DictReader(file), key=lambda row: int(row['addr_decimal']))
        cells = [int(row['cell_id']) for row in mapping]

        for operation, op, bit, fail_at, ctrl_hz in (
            ('read', READ, [], None, CLK_HZ), ('write', WRITE, ['1'], None, CLK_HZ),
            ('read', READ, [], 2, 20_000_000),
            ('read', READ, [], 2, LONG_WRITE_CLK_HZ),
        ):
            with self.subTest(operation=operation, fail_at=fail_at), tempfile.TemporaryDirectory() as folder:
                clock = SimpleNamespace(now=0.0)

                def advance(seconds):
                    clock.now += seconds

                class FakeSerial:
                    def __init__(self):
                        self.pending = bytearray()
                        self.sequence = 0
                        self.commands = []
                        self.operations = []

                    @property
                    def in_waiting(self):
                        return len(self.pending)

                    def read(self, size):
                        advance(0.01)
                        data = bytes(self.pending[:size])
                        del self.pending[:size]
                        return data

                    def write(self, data):
                        packet, = Decoder().feed(data)
                        command = packet.payload[0]
                        self.commands.append(command)
                        ack = struct.pack('<6B5I3Q', command, 0, 1, 0, 1, 0, ctrl_hz, ctrl_hz // 2,
                                          1_000_000, 0, 0, 0, 0, 0) + Config().pack()
                        self.pending.extend(frame(ACK, packet.sequence, ack))
                        if command == CONFIG:
                            self.config = Config.unpack(packet.payload[1:])
                        if command not in (READ, WRITE):
                            return
                        reason = 2 if len(self.operations) == fail_at else 0
                        self.operations.append((packet.payload[1:], clock.now))
                        count = int(command == READ and reason == 0)
                        if count:
                            result = struct.pack('<BBH4QHHIIHHH', packet.payload[1], 0, 14,
                                                 0, 0, ctrl_hz // 10, ctrl_hz // 10 - 4,
                                                 1, 6, 0, 0, 2048, 2100, 2100)
                            self.pending.extend(frame(RESULT, self.sequence, result))
                            self.sequence += 1
                        self.pending.extend(frame(DONE, self.sequence, struct.pack('<BQQII', reason, 200, count, 0, 0)))
                        self.sequence += 1

                port = FakeSerial()
                serial = SimpleNamespace(Serial=lambda *args, **kwargs: nullcontext(port))
                time_mock = SimpleNamespace(monotonic=lambda: clock.now, sleep=Mock(side_effect=advance))
                output = io.StringIO()
                with (patch.dict(sys.modules, {'serial': serial}), patch('edram_uart.time', time_mock),
                      redirect_stdout(output)):
                    code = main(['--port', 'SIM', '--hardware-confirmed', '--capture-root', folder,
                                 '--all', *bit, operation])
                expected = cells if fail_at is None else cells[:fail_at + 1]
                self.assertEqual(code, int(fail_at is not None))
                self.assertEqual(port.commands, [STATUS, CONFIG, ARM, *([op] * len(expected)), STATUS])
                self.assertEqual(port.config.period_ticks, ctrl_hz // 1000)
                self.assertEqual(port.config.duration_ticks, ctrl_hz * 120)
                expected_widths = (16, 5) if ctrl_hz == LONG_WRITE_CLK_HZ else (6, 6)
                self.assertEqual((port.config.write_cycles, port.config.read_cycles), expected_widths)
                write_data = bytes(map(int, bit))
                self.assertEqual([payload for payload, _ in port.operations],
                                 [bytes([cell]) + write_data for cell in expected])
                starts = [start for _, start in port.operations]
                for previous, current in zip(starts, starts[1:]):
                    self.assertAlmostEqual(current - previous, 1)
                self.assertEqual(time_mock.sleep.call_count, len(expected) - 1)
                action = 'reading' if op == READ else 'writing'
                lines = output.getvalue().splitlines()
                self.assertEqual(lines[:-1], [f'{action} cell {cell} (address {address})'
                                              for address, cell in enumerate(expected)])
                self.assertTrue(lines[-1].startswith('Saved '))

                capture, = Path(folder).iterdir()
                metadata = json.loads((capture / 'metadata.json').read_text(encoding='utf-8'))
                self.assertEqual([(entry['address'], entry['cell_id']) for entry in metadata['operations']],
                                 list(enumerate(expected)))
                self.assertEqual(metadata['operations'][-1]['done']['reason'], 2 if fail_at is not None else 0)
                result_cells = cells[:fail_at] if op == READ else []
                self.assertEqual((metadata['rows'], metadata['event_gaps'], metadata['pulse_gaps']),
                                 (len(result_cells), 0, 0))
                for name in ('results.csv', 'waveforms.csv'):
                    with (capture / name).open(encoding='utf-8', newline='') as file:
                        reader = csv.DictReader(file)
                        self.assertEqual(reader.fieldnames[:2], ['cell_pa', 'cell_id'])
                        rows = list(reader)
                        self.assertEqual([(int(row['cell_pa']), int(row['cell_id'])) for row in rows],
                                         list(enumerate(result_cells)))
                        if name == 'results.csv':
                            self.assertEqual([float(row['t_since_write_s']) for row in rows],
                                             [0.1] * len(result_cells))


class ProtocolTests(unittest.TestCase):
    def test_crc_reference_vector(self):
        self.assertEqual(crc16(b'123456789'), 0x29b1)

    def test_config_wire_order_and_limits(self):
        cfg = Config()
        self.assertEqual(len(cfg.pack()), 42)
        self.assertEqual(struct.unpack_from('<H', cfg.pack())[0], 6)
        self.assertEqual(Config.unpack(cfg.pack()), cfg)
        for key, value in (('write_cycles', 8), ('read_cycles', 0), ('period_ticks', 0),
                           ('duration_ticks', 0), ('pre_samples', 0), ('raw_every', 65536),
                           ('duration_ticks', 2**63), ('post_samples', 30)):
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                Config(**(asdict(cfg) | {key: value})).pack()

    def test_one_microsecond_write_width_is_profile_specific(self):
        cfg = Config.for_clock(LONG_WRITE_CLK_HZ)
        self.assertEqual(Config.unpack(cfg.pack(ctrl_hz=LONG_WRITE_CLK_HZ)), cfg)
        with self.assertRaises(ValueError):
            cfg.pack(ctrl_hz=20_000_000)
        cfg.write_cycles = 17
        with self.assertRaises(ValueError):
            cfg.pack(ctrl_hz=LONG_WRITE_CLK_HZ)

    def test_stream_crc_noise_resync(self):
        good = frame(RESULT, 52, b'\xa5\x5ahello')
        bad = bytearray(frame(ACK, 51, b'broken'))
        bad[-1] ^= 1
        data = b'noise\xa5' + bad + good + frame(DONE, 53, b'')
        decoder = Decoder()
        packets = []
        rng = random.Random(42)
        while data:
            n = rng.randrange(1, 8)
            packets.extend(decoder.feed(data[:n]))
            data = data[n:]
        self.assertEqual([p.sequence for p in packets], [52, 53])
        self.assertEqual(decoder.crc_errors, 1)

    def test_decoder_bounds_and_split_sync(self):
        d = Decoder()
        self.assertFalse(d.feed(b'junk\xa5'))
        self.assertEqual(d.feed(frame(CMD, 1, b'\x00')[1:])[0].payload, b'\x00')
        self.assertFalse(d.feed(b'\xa5\x5a\x01\x10\xff\xff' + bytes(4)))
        self.assertEqual(d.feed(frame(CMD, 2, b'\x00'))[0].sequence, 2)

    def test_capture_unknown_write_and_otr(self):
        with tempfile.TemporaryDirectory() as tmp:
            c = Capture(Path(tmp), ua_per_code=.065, threshold=10)
            samples = (2048, 2100)
            payload = struct.pack('<BBH4QHHIIHH2H', 0, 1, 7, 0, 10, 100, 96, 2, 6, 0, 0, 2048, 2100, *samples)
            c.event(Packet(RESULT, 0, payload))
            c.event(Packet(DONE, 1, struct.pack('<BQQII', 0, 200, 1, 0, 0)))
            c.close()
            with (Path(tmp) / 'results.csv').open() as f:
                row = next(csv.DictReader(f))
            self.assertEqual(row['cell_pa'], '11')
            self.assertEqual(row['valid'], '0')
            self.assertEqual(row['decision'], '')
            self.assertEqual(row['current_uA'], '')
            self.assertEqual(row['t_since_write_s'], '')
            self.assertEqual(c.event_gaps, 0)

    def test_stop_wait_handles_interleaved_event(self):
        ack_data = struct.pack('<6B5I3Q', STATUS, 0, 0, 0, 1, 0,
                               CLK_HZ, 50_000_000, 1_000_000, 0, 0, 0, 0, 0) + Config().pack()
        class FakeSerial:
            def __init__(self):
                self.data = bytearray(frame(DONE, 0, bytes(25)) + frame(ACK, 1, ack_data))
                self.written = b''
            @property
            def in_waiting(self): return len(self.data)
            def read(self, n):
                b = bytes(self.data[:n]); del self.data[:n]; return b
            def write(self, b): self.written += b
        ser = FakeSerial()
        link = Link(ser)
        events = []
        link.on_event = events.append
        self.assertEqual(link.command(STATUS)['adc_hz'], 50_000_000)
        self.assertEqual(events[0].kind, DONE)
        self.assertEqual(Decoder().feed(ser.written)[0].payload, bytes([STATUS]))


if __name__ == '__main__':
    unittest.main()
