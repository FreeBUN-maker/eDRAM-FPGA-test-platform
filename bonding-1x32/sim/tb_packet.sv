`timescale 1ns/1ps
`default_nettype none
module tb_packet;
  import edram_pkg::*;
  logic clk=0,rst_n=0,valid=0,framing_error=0;
  always #5 clk=~clk;
  logic [7:0] data=0;
  wire ready,error;
  wire [31:0] seq;
  wire [15:0] length;
  wire [959:0] payload;
  packet_rx #(.TIMEOUT(12)) dut(.*);
  integer commands=0,errors=0;
  always @(negedge clk) begin
    if(ready) begin
      if(seq!=32'h12345678 || length!=1 || payload[7:0]!=STATUS) $fatal(1,"wrong recovered packet");
      commands=commands+1;
    end
    if(error) errors=errors+1;
  end
  task automatic send(input logic [7:0] b);
    @(negedge clk); data=b; valid=1;
    @(negedge clk); valid=0;
  endtask
  task automatic packet(input logic corrupt);
    logic [15:0] crc;
    logic [63:0] header;
    header=64'h1234567800011001; crc=16'hffff;
    send(8'ha5); send(8'h5a);
    for(int i=0;i<8;i++) begin send(header[i*8+:8]); crc=crc_byte(crc,header[i*8+:8]); end
    send(STATUS); crc=crc_byte(crc,STATUS);
    send(crc[7:0]^{7'd0,corrupt}); send(crc[15:8]);
    repeat(3) @(negedge clk);
  endtask
  initial begin
    #40; rst_n=1;
    send(8'ha5); send(8'h5a); send(1); // truncated
    repeat(15) @(negedge clk);
    packet(0);
    send(8'ha5); send(8'h5a); send(1); send(CMD); send(8'hff); send(0); // invalid length
    packet(0);
    send(8'ha5); send(8'h5a);
    @(negedge clk); framing_error=1;
    @(negedge clk); framing_error=0;
    packet(0); packet(1); packet(0);
    if(commands!=4 || errors!=1) $fatal(1,"parser recovery commands=%0d crc=%0d",commands,errors);
    $display("PASS tb_packet: truncated frame timeout, bad length, framing error, CRC and resync"); $finish;
  end
endmodule
`default_nettype wire
