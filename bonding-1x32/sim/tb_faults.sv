`timescale 1ns/1ps
`default_nettype none
module tb_faults;
  import edram_pkg::*;
  logic clk_ctrl=0,clk_adc=0,rst_ctrl_n=0,rst_adc_n=0;
  always #5 clk_ctrl=~clk_ctrl;
  initial begin #5; forever begin clk_adc=1; #10; clk_adc=0; #10; end end
  logic uart_rx=1,power_good=1;
  wire uart_tx;
  logic [11:0] adc_d=2048;
  logic adc_otr=0;
  wire [4:0] pcb_addr;
  wire pcb_enw_n,pcb_write,pcb_data,pcb_enr_n,pcb_read_n;
  edram_core #(.PG_STABLE_CYCLES(8),.FIFO_DEPTH(4)) dut(.*);
  config_t c;
  logic [959:0] test_payload;
  task inject(input logic [15:0] n,input logic [959:0] p,input logic [7:0] expected);
    // This bench targets dispatcher/FIFO faults; tb_system covers real UART RX.
    wait(!dut.ack_pending);
    @(negedge clk_ctrl); test_payload=p;
    force dut.cmd_payload=test_payload;
    force dut.cmd_len=n;
    force dut.cmd_ready=1;
    @(negedge clk_ctrl);
    release dut.cmd_ready; release dut.cmd_payload; release dut.cmd_len;
    if(dut.ack_status!=expected) $fatal(1,"unexpected NACK %0d expected%0d",dut.ack_status,expected);
  endtask
  initial begin
    #100; rst_ctrl_n=1; rst_adc_n=1;
    repeat(100) @(negedge clk_ctrl);
    c=defaults(); c.period_ticks=2000; c.duration_ticks=200_000; c.raw_every=0;
    test_payload=0; test_payload[7:0]=CONFIG; test_payload[8+:336]=c;
    inject(43,test_payload,OK);
    test_payload=0; test_payload[7:0]=ARM; test_payload[8+:32]=32'h314d5241;
    inject(5,test_payload,OK);
    wait(dut.packet_ready && !dut.ack_pending);
    inject(3,960'h010006,OK);
    wait(dut.busy);
    inject(3,960'h010104,BUSY);
    wait(dut.done);
    @(negedge clk_ctrl);
    if(dut.reason!=3 || dut.overflow_count!=1) $fatal(1,"FIFO full not reported");
    if(pcb_write || !pcb_read_n || !pcb_enw_n || !pcb_enr_n || pcb_data) $fatal(1,"FIFO shutdown unsafe");
    // A malformed ABORT must not actuate or disarm.
    wait(dut.done_pending); wait(!dut.done_pending);
    test_payload=0; test_payload[7:0]=ARM; test_payload[8+:32]=32'h314d5241;
    inject(5,test_payload,OK);
    inject(2,960'(ABORT),BAD_LEN);
    if(!dut.armed) $fatal(1,"malformed ABORT disarmed");
    $display("PASS tb_faults: busy NACK, real FIFO overflow, safe stop, malformed abort"); $finish;
  end
  initial begin #20_000_000; $fatal(1,"fault timeout"); end
endmodule
`default_nettype wire
