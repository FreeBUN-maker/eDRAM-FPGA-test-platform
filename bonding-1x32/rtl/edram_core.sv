`default_nettype none
module edram_core #(parameter int PG_STABLE_CYCLES=edram_pkg::CLK_HZ/100, FIFO_DEPTH=128)(
  input wire clk_ctrl, clk_adc, rst_ctrl_n, rst_adc_n,
  input wire uart_rx, power_good,
  output wire uart_tx,
  input wire [11:0] adc_d,
  input wire adc_otr,
  output wire [4:0] pcb_addr,
  output wire pcb_enw_n, pcb_write, pcb_data, pcb_enr_n, pcb_read_n
);
  import edram_pkg::*;
  wire [7:0] rx_byte,tx_byte;
  wire rx_valid,rx_error,tx_valid,tx_ready;
  uart_rx #(.CLK_HZ(CLK_HZ),.UART_BAUD(BAUD)) u_rx (
    .clk_i(clk_ctrl),.rst_ni(rst_ctrl_n),.rx_i(uart_rx),
    .byte_o(rx_byte),.byte_valid_o(rx_valid),.framing_error_o(rx_error));
  uart_tx #(.CLK_HZ(CLK_HZ),.UART_BAUD(BAUD)) u_tx (
    .clk_i(clk_ctrl),.rst_ni(rst_ctrl_n),.byte_i(tx_byte),
    .byte_valid_i(tx_valid),.byte_ready_o(tx_ready),.tx_o(uart_tx),.busy_o());
  wire cmd_ready,crc_error;
  wire [31:0] cmd_seq;
  wire [15:0] cmd_len;
  wire [959:0] cmd_payload;
  packet_rx #(.TIMEOUT(CLK_HZ/500)) u_parser(.clk(clk_ctrl),.rst_n(rst_ctrl_n),.valid(rx_valid),
    .framing_error(rx_error),.data(rx_byte),.ready(cmd_ready),.error(crc_error),
    .seq(cmd_seq),.length(cmd_len),.payload(cmd_payload));
  (* ASYNC_REG="TRUE" *) logic pg_meta,pg_sync;
  logic [31:0] pg_count;
  wire pg_ready=pg_sync && pg_count==PG_STABLE_CYCLES;
  always_ff @(posedge clk_ctrl or negedge rst_ctrl_n) begin
    if(!rst_ctrl_n) begin pg_meta<=0; pg_sync<=0; pg_count<=0; end
    else begin
      pg_meta<=power_good; pg_sync<=pg_meta;
      if(!pg_sync) pg_count<=0;
      else if(pg_count<PG_STABLE_CYCLES) pg_count<=pg_count+1;
    end
  end
  config_t cfg,active_cfg;
  logic armed,start,abort_cmd;
  logic [1:0] mode;
  logic [4:0] cell_id;
  logic write_bit;
  wire busy,done,capture_start,capture_cancel,write_known,active_bit;
  wire [7:0] reason;
  wire [4:0] active_cell;
  wire [63:0] tick,write_end,pulse_id,pulse_tick;
  wire [31:0] missed;
  wire fifo_full,result_valid;
  wire [15:0] result_len;
  wire [959:0] result_payload;
  wire overflow=result_valid && fifo_full;
  logic [31:0] overflow_count;
  edram_seq u_seq(.clk(clk_ctrl),.rst_n(rst_ctrl_n),.pg_ready(pg_ready),
    .start(start),.abort(abort_cmd),.mode(mode),.cell_id(cell_id),.write_bit(write_bit),
    .config_in(cfg),.overflow(overflow),.busy(busy),.done(done),.reason(reason),
    .tick(tick),.write_end(write_end),.pulse_id(pulse_id),.pulse_tick(pulse_tick),
    .missed_count(missed),.active_cell(active_cell),.active_bit(active_bit),
    .write_known(write_known),.capture_start(capture_start),.capture_cancel(capture_cancel),
    .active_config(active_cfg),.pcb_addr(pcb_addr),.pcb_enw_n(pcb_enw_n),
    .pcb_write(pcb_write),.pcb_data(pcb_data),.pcb_enr_n(pcb_enr_n),.pcb_read_n(pcb_read_n));
  wire sample_valid;
  wire [63:0] sample_tick;
  wire [12:0] sample;
  adc_rx u_adc(.clk_ctrl(clk_ctrl),.clk_adc(clk_adc),.rst_ctrl_n(rst_ctrl_n),
    .rst_adc_n(rst_adc_n),.tick(tick),.adc_d(adc_d),.adc_otr(adc_otr),
    .sample_valid(sample_valid),.sample_tick(sample_tick),.sample(sample));
  pulse_extract u_extract(.clk(clk_ctrl),.rst_n(rst_ctrl_n),.start(capture_start),
    .cancel(capture_cancel),.cfg(active_cfg),.cell_id(active_cell),.write_bit(active_bit),
    .write_known(write_known),.pulse_id(pulse_id),.pulse_tick(pulse_tick),.write_end(write_end),
    .overflow_count(overflow_count),.missed_count(missed),.sample_valid(sample_valid),
    .sample_tick(sample_tick),.sample(sample),.result_valid(result_valid),
    .result_len(result_len),.result_payload(result_payload));
  wire fifo_valid;
  wire [975:0] fifo_data;
  wire fifo_pop;
  result_fifo #(.DEPTH(FIFO_DEPTH)) u_fifo(.clk(clk_ctrl),.rst_n(rst_ctrl_n),
    .push(result_valid),.din({result_len,result_payload}),.full(fifo_full),
    .valid(fifo_valid),.dout(fifo_data),.pop(fifo_pop));
  logic ack_pending,done_pending;
  logic [31:0] ack_seq,event_seq;
  logic [7:0] ack_op,ack_status,done_reason;
  logic [63:0] done_tick,done_pulses;
  wire packet_ready;
  wire send_ack=ack_pending;
  wire send_result=!ack_pending && fifo_valid;
  wire send_done=!ack_pending && !fifo_valid && done_pending;
  logic [959:0] out_payload;
  logic [15:0] out_len;
  logic [7:0] out_kind;
  logic [31:0] out_seq;
  assign fifo_pop=packet_ready && send_result;
  always_comb begin
    out_payload=0; out_len=0; out_kind=ACK; out_seq=ack_seq;
    if(send_ack) begin
      out_payload[7:0]=ack_op; out_payload[15:8]=ack_status;
      out_payload[23:16]={7'd0,armed}; out_payload[31:24]={7'd0,busy};
      out_payload[39:32]={7'd0,pg_ready}; out_payload[47:40]=reason;
      out_payload[48+:32]=CLK_HZ; out_payload[80+:32]=ADC_HZ; out_payload[112+:32]=BAUD;
      out_payload[144+:32]=overflow_count; out_payload[176+:32]=missed;
      out_payload[208+:64]=tick; out_payload[272+:64]=write_end; out_payload[336+:64]=pulse_id;
      out_payload[400+:336]=cfg; out_len=92;
    end else if(send_result) begin
      out_kind=RESULT; out_seq=event_seq; out_payload=fifo_data[959:0]; out_len=fifo_data[975:960];
    end else if(send_done) begin
      out_kind=DONE; out_seq=event_seq; out_len=25;
      out_payload[7:0]=done_reason; out_payload[8+:64]=done_tick;
      out_payload[72+:64]=done_pulses; out_payload[136+:32]=overflow_count;
      out_payload[168+:32]=missed;
    end
  end
  packet_tx u_packet(.clk(clk_ctrl),.rst_n(rst_ctrl_n),
    .valid(send_ack || send_result || send_done),.ready(packet_ready),.kind(out_kind),
    .seq(out_seq),.length(out_len),.payload(out_payload),.data(tx_byte),
    .byte_valid(tx_valid),.byte_ready(tx_ready));
  wire [7:0] op=cmd_payload[7:0];
  always_ff @(posedge clk_ctrl or negedge rst_ctrl_n) begin
    if(!rst_ctrl_n) begin
      cfg<=defaults(); armed<=0; start<=0; abort_cmd<=0; mode<=0; cell_id<=0; write_bit<=0;
      ack_pending<=0; done_pending<=0; ack_seq<=0; event_seq<=0; ack_op<=0;
      ack_status<=0; done_reason<=0; done_tick<=0; done_pulses<=0; overflow_count<=0;
    end else begin
      start<=0; abort_cmd<=0;
      if(!pg_ready) armed<=0;
      if(overflow) overflow_count<=overflow_count+1;
      if(packet_ready && send_ack) ack_pending<=0;
      if(packet_ready && (send_result || send_done)) event_seq<=event_seq+1;
      if(packet_ready && send_done) done_pending<=0;
      if(done) begin done_pending<=1; done_reason<=reason; done_tick<=tick; done_pulses<=pulse_id; end
      // Stop-and-wait command protocol. ABORT remains effective during transmission.
      if(cmd_ready && cmd_len==1 && (op==ABORT || op==DISARM)) begin abort_cmd<=1; armed<=0; end
      if((cmd_ready || crc_error) && !ack_pending) begin
        ack_pending<=1; ack_seq<=cmd_seq; ack_op<=op; ack_status<=OK;
        if(crc_error) ack_status<=BAD_CRC;
        else case(op)
          PING,STATUS,ABORT,DISARM: if(cmd_len!=1) ack_status<=BAD_LEN;
          CONFIG: begin
            if(cmd_len!=43) ack_status<=BAD_LEN;
            else if(busy || start || done_pending) ack_status<=BUSY;
            else if(!valid_config(config_t'(cmd_payload[8+:336]))) ack_status<=BAD_ARG;
            else begin cfg<=config_t'(cmd_payload[8+:336]); armed<=0; end
          end
          ARM: begin
            if(cmd_len!=5) ack_status<=BAD_LEN;
            else if(cmd_payload[8+:32]!=32'h314d5241) ack_status<=BAD_ARG;
            else if(busy || start || done_pending) ack_status<=BUSY;
            else if(!pg_ready) ack_status<=NOT_READY;
            else armed<=1;
          end
          WRITE_CELL,READ_ONCE,RUN: begin
            if(cmd_len!=(op==READ_ONCE ? 2 : 3)) ack_status<=BAD_LEN;
            else if(cmd_payload[15:8]>31 || (op!=READ_ONCE && cmd_payload[23:16]>1)) ack_status<=BAD_ARG;
            else if(busy || start || done_pending || fifo_valid) ack_status<=BUSY;
            else if(!pg_ready) ack_status<=NOT_READY;
            else if(!armed) ack_status<=NOT_ARMED;
            else begin
              start<=1; cell_id<=cmd_payload[12:8]; write_bit<=cmd_payload[16];
              mode<=op==WRITE_CELL ? 0 : op==READ_ONCE ? 1 : 2;
            end
          end
          default: ack_status<=BAD_OP;
        endcase
      end
    end
  end
endmodule
`default_nettype wire
