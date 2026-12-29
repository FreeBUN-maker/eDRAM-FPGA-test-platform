"""Protocol v1. All integers are little-endian; CRC covers header after sync."""
from dataclasses import dataclass, asdict
import struct

SYNC = b'\xa5\x5a'
CMD, ACK, RESULT, DONE = 0x10, 0x11, 0x20, 0x21
PING, STATUS, CONFIG, ARM, WRITE, READ, RUN, ABORT, DISARM = range(9)
CLK_HZ = 100_000_000
LONG_WRITE_CLK_HZ = 16_000_000
MAX_PAYLOAD = 120
STATUS_NAMES = ('OK', 'BAD_LEN', 'BAD_CRC', 'BAD_OP', 'BAD_ARG', 'BUSY', 'NOT_ARMED', 'NOT_READY')


def crc16(data: bytes) -> int:
    crc = 0xffff
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ (0x1021 if crc & 0x8000 else 0)) & 0xffff
    return crc


def frame(kind: int, sequence: int, payload: bytes) -> bytes:
    if len(payload) > MAX_PAYLOAD:
        raise ValueError('payload too long')
    body = struct.pack('<BBHI', 1, kind, len(payload), sequence) + payload
    return SYNC + body + struct.pack('<H', crc16(body))


@dataclass(frozen=True)
class Packet:
    kind: int
    sequence: int
    payload: bytes


class Decoder:
    def __init__(self):
        self.buffer = bytearray()
        self.crc_errors = 0
        self.discarded_bytes = 0

    def feed(self, data: bytes) -> list[Packet]:
        self.buffer.extend(data)
        packets = []
        while True:
            pos = self.buffer.find(SYNC)
            if pos < 0:
                keep = 1 if self.buffer.endswith(SYNC[:1]) else 0
                self.discarded_bytes += len(self.buffer) - keep
                del self.buffer[:len(self.buffer) - keep]
                break
            self.discarded_bytes += pos
            del self.buffer[:pos]
            if len(self.buffer) < 10:
                break
            version, kind, length, seq = struct.unpack_from('<BBHI', self.buffer, 2)
            if version != 1 or kind not in (CMD, ACK, RESULT, DONE) or length > MAX_PAYLOAD:
                self.discarded_bytes += 1
                del self.buffer[0]
                continue
            size = 12 + length
            if len(self.buffer) < size:
                break
            expected = struct.unpack_from('<H', self.buffer, size - 2)[0]
            if crc16(self.buffer[2:size - 2]) != expected:
                self.crc_errors += 1
                del self.buffer[0]
                continue
            packets.append(Packet(kind, seq, bytes(self.buffer[10:size - 2])))
            del self.buffer[:size]
        return packets


@dataclass
class Config:
    write_cycles: int = 6
    read_cycles: int = 6
    isolate_cycles: int = 20
    addr_cycles: int = 20
    connect_cycles: int = 20
    setup_cycles: int = 50
    hold_cycles: int = 50
    zero_cycles: int = 50
    baseline_cycles: int = 40
    recover_cycles: int = 80
    pre_samples: int = 4
    post_samples: int = 12
    period_ticks: int = 100_000
    duration_ticks: int = 12_000_000_000
    raw_every: int = 100

    FORMAT = '<12HQQH'

    @classmethod
    def for_clock(cls, ctrl_hz: int):
        cfg = cls(period_ticks=round(ctrl_hz / 1000), duration_ticks=ctrl_hz * 120)
        if ctrl_hz == LONG_WRITE_CLK_HZ:
            cfg.write_cycles, cfg.read_cycles = 16, 5
        return cfg

    def validate(self, *, ctrl_hz: int = CLK_HZ):
        vals = list(asdict(self).values())
        if any(not isinstance(x, int) for x in vals):
            raise ValueError('all timing values must be integers')
        if any(not 0 <= x <= 65535 for x in vals[:12] + vals[14:]):
            raise ValueError('cycle/sample counts must fit uint16')
        max_write = 16 if ctrl_hz == LONG_WRITE_CLK_HZ else 7
        if not (1 <= self.write_cycles <= max_write and 1 <= self.read_cycles <= 7):
            raise ValueError(f'WRITE width must be 1..{max_write} cycles and READ width 1..7 cycles')
        if any(x == 0 for x in vals[2:10]):
            raise ValueError('state durations must be nonzero')
        if not (2 <= self.pre_samples <= 8 and 4 <= self.post_samples <= 24 and self.pre_samples + self.post_samples <= 32):
            raise ValueError('invalid sample window')
        if self.baseline_cycles < 2 * self.pre_samples + 20 or self.recover_cycles < 2 * self.post_samples + 32:
            raise ValueError('baseline/recovery too short for capture and pipeline')
        if not (2000 <= self.period_ticks < 2**63 and self.period_ticks > self.baseline_cycles + self.read_cycles + self.recover_cycles + 20):
            raise ValueError('period too short or out of range')
        if not self.period_ticks <= self.duration_ticks < 2**63:
            raise ValueError('duration must be >= period and <2**63 ticks')

    def pack(self, *, ctrl_hz: int = CLK_HZ) -> bytes:
        self.validate(ctrl_hz=ctrl_hz)
        return struct.pack(self.FORMAT, *asdict(self).values())

    @classmethod
    def unpack(cls, data: bytes):
        return cls(*struct.unpack(cls.FORMAT, data))


def decode_ack(data: bytes) -> dict:
    if len(data) != 92:
        raise ValueError('invalid ACK size')
    keys = ('op', 'status', 'armed', 'busy', 'power_good', 'reason', 'ctrl_hz',
            'adc_hz', 'baud', 'overflow_count', 'missed_pulse_count', 'tick', 'write_end', 'pulse_count')
    result = dict(zip(keys, struct.unpack_from('<6B5I3Q', data)))
    result['config'] = asdict(Config.unpack(data[50:]))
    return result


def decode_result(data: bytes) -> dict:
    if len(data) < 52:
        raise ValueError('short result')
    keys = ('cell_id', 'write_bit', 'flags', 'pulse_id', 'write_end', 'pulse_tick',
            'first_aperture_tick', 'sample_count', 'read_cycles', 'overflow_count',
            'missed_pulse_count', 'baseline_code', 'pulse_code')
    result = dict(zip(keys, struct.unpack_from('<BBH4QHHIIHH', data)))
    n = result['sample_count']
    if n > 32 or len(data) != 52 + 2 * n:
        raise ValueError('invalid raw sample count')
    result['samples'] = struct.unpack_from(f'<{n}H', data, 52)
    return result


def decode_done(data: bytes) -> dict:
    if len(data) != 25:
        raise ValueError('invalid DONE size')
    return dict(zip(('reason', 'tick', 'pulse_count', 'overflow_count', 'missed_pulse_count'),
                    struct.unpack('<BQQII', data)))
