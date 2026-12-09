`timescale 1ns/1ps
`default_nettype none
module tb_adc;
  logic clk_ctrl=0,clk_adc=0,rst_ctrl_n=0,rst_adc_n=0;
  always #5 clk_ctrl=~clk_ctrl;
  initial begin #5; forever begin clk_adc=1; #10; clk_adc=0; #10; end end
  logic [63:0] tick=0;
  always @(posedge clk_ctrl) if(rst_ctrl_n) tick<=tick+1;
  wire [11:0] data_a,data_b;
  wire otr_a,otr_b,va,vb;
  wire [63:0] ta,tb;
  wire [12:0] sa,sb;
  ad9235_model #(.TPD_NS(1.0)) a(.clk(clk_adc),.rst_n(rst_adc_n),.tick(tick),.data(data_a),.otr(otr_a));
  ad9235_model #(.TPD_NS(8.0)) b(.clk(clk_adc),.rst_n(rst_adc_n),.tick(tick),.data(data_b),.otr(otr_b));
  adc_rx ra(.clk_ctrl(clk_ctrl),.clk_adc(clk_adc),.rst_ctrl_n(rst_ctrl_n),.rst_adc_n(rst_adc_n),
    .tick(tick),.adc_d(data_a),.adc_otr(otr_a),.sample_valid(va),.sample_tick(ta),.sample(sa));
  adc_rx rb(.clk_ctrl(clk_ctrl),.clk_adc(clk_adc),.rst_ctrl_n(rst_ctrl_n),.rst_adc_n(rst_adc_n),
    .tick(tick),.adc_d(data_b),.adc_otr(otr_b),.sample_valid(vb),.sample_tick(tb),.sample(sb));
  integer checked=0;
  always @(negedge clk_ctrl) if(va && vb) begin
    if(sa!==sb || ta!==tb || sa[11:0]!==ta[11:0] || sa[12]!==ta[5]) $fatal(1,"ADC latency mismatch");
    checked=checked+1;
  end
  initial begin
    #100; rst_ctrl_n=1; rst_adc_n=1;
    repeat(1000) @(negedge clk_ctrl);
    if(checked<450) $fatal(1,"insufficient samples");
    $display("PASS tb_adc: %0d apertures at tPD=1ns/8ns",checked); $finish;
  end
endmodule
`default_nettype wire
