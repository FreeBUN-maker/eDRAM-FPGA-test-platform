import csv
from dataclasses import asdict
import io
from pathlib import Path
import random
import struct
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'pc'))
from protocol import *
from edram_uart import Capture, Link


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
