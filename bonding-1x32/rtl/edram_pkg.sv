`default_nettype none
package edram_pkg;
  // Keep the control-to-ADC clock ratio at 2:1 for aperture tags.
  `ifdef EDRAM_WRITE_1US
    localparam int CLK_HZ=16_000_000;
    localparam int DEFAULT_WRITE_CYCLES=16, DEFAULT_READ_CYCLES=5, MAX_WRITE_CYCLES=16;
  `else
    `ifdef EDRAM_SLOW_R2W
      localparam int CLK_HZ=20_000_000;
    `else
      localparam int CLK_HZ=100_000_000;
    `endif
    localparam int DEFAULT_WRITE_CYCLES=6, DEFAULT_READ_CYCLES=6, MAX_WRITE_CYCLES=7;
  `endif
  localparam int ADC_HZ=CLK_HZ/2, BAUD=1_000_000;
  localparam int MAX_PAYLOAD=120, CFG_BYTES=42;
  localparam logic [7:0] CMD=8'h10, ACK=8'h11, RESULT=8'h20, DONE=8'h21;
  localparam logic [7:0] PING=0, STATUS=1, CONFIG=2, ARM=3,
    WRITE_CELL=4, READ_ONCE=5, RUN=6, ABORT=7, DISARM=8;
  localparam logic [7:0] OK=0, BAD_LEN=1, BAD_CRC=2, BAD_OP=3,
    BAD_ARG=4, BUSY=5, NOT_ARMED=6, NOT_READY=7;
  // Packed order is also the little-endian wire order, lowest field first.
  typedef struct packed {
    logic [15:0] raw_every;
    logic [63:0] duration_ticks, period_ticks;
    logic [15:0] post_samples, pre_samples, recover_cycles, baseline_cycles;
    logic [15:0] zero_cycles, hold_cycles, setup_cycles, connect_cycles;
    logic [15:0] addr_cycles, isolate_cycles, read_cycles, write_cycles;
  } config_t;
  function automatic config_t defaults();
    config_t c;
    c.write_cycles=16'(DEFAULT_WRITE_CYCLES); c.read_cycles=16'(DEFAULT_READ_CYCLES); c.isolate_cycles=20;
    c.addr_cycles=20; c.connect_cycles=20; c.setup_cycles=50;
    c.hold_cycles=50; c.zero_cycles=50; c.baseline_cycles=40;
    c.recover_cycles=80; c.pre_samples=4; c.post_samples=12;
    c.period_ticks=64'(CLK_HZ)/1000; c.duration_ticks=64'(CLK_HZ)*120;
    c.raw_every=100; return c;
  endfunction
  function automatic logic valid_config(input config_t c);
    return c.write_cycles>=1 && c.write_cycles<=16'(MAX_WRITE_CYCLES) && c.read_cycles>=1 &&
      c.read_cycles<8 && c.isolate_cycles>0 && c.addr_cycles>0 &&
      c.connect_cycles>0 && c.setup_cycles>0 && c.hold_cycles>0 &&
      c.zero_cycles>0 && c.pre_samples>=2 && c.pre_samples<=8 &&
      c.post_samples>=4 && c.post_samples<=24 &&
      c.pre_samples+c.post_samples<=32 &&
      {16'd0,c.baseline_cycles}>=2*{16'd0,c.pre_samples}+20 &&
      {16'd0,c.recover_cycles}>=2*{16'd0,c.post_samples}+32 &&
      c.period_ticks>=64'd2000 &&
      c.period_ticks>64'(c.baseline_cycles)+64'(c.read_cycles)+64'(c.recover_cycles)+20 &&
      c.period_ticks<64'h8000000000000000 &&
      c.duration_ticks>=c.period_ticks && c.duration_ticks<64'h8000000000000000;
  endfunction
  function automatic logic [4:0] cell_to_addr(input logic [4:0] cell_id);
    return cell_id<12 ? 5'd11-cell_id : cell_id;
  endfunction
  function automatic logic [15:0] crc_byte(input logic [15:0] crc, input logic [7:0] b);
    logic [15:0] v;
    v=crc^{b,8'h00};
    for(int i=0;i<8;i++) v=v[15] ? (v<<1)^16'h1021 : v<<1;
    return v;
  endfunction
endpackage
`default_nettype wire
