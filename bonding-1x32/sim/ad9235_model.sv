`timescale 1ns/1ps
`default_nettype none
// A unique monotonically increasing code at each aperture checks all 7 stages.
module ad9235_model #(parameter real TPD_NS=3.5)(
  input wire clk, rst_n,
  input wire [63:0] tick,
  output logic [11:0] data,
  output logic otr
);
  logic [12:0] pipeline[0:6];
  logic [12:0] aperture;
  always_comb aperture={tick[5],tick[11:0]};
  always @(posedge clk) begin
    if(!rst_n) begin
      for(int i=0;i<7;i++) pipeline[i]<=0;
      data<=0; otr<=0;
    end else begin
      pipeline[0]<=aperture;
      for(int i=1;i<7;i++) pipeline[i]<=pipeline[i-1];
      {otr,data}<=#(TPD_NS) pipeline[6];
    end
  end
endmodule
`default_nettype wire
