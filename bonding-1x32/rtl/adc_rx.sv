`default_nettype none
// Related MMCM clocks: positive ADC edges tag apertures. On the NEXT positive
// edge, capture the output from the preceding ADC update (7-cycle ADC pipeline).
// Both always_ff blocks read the old tags[7], so the extra receive cycle does
// not change aperture timestamps. STA times external arrival and hold paths.
module adc_rx (
  input wire clk_ctrl, clk_adc, rst_ctrl_n, rst_adc_n,
  input wire [63:0] tick,
  input wire [11:0] adc_d,
  input wire adc_otr,
  output logic sample_valid,
  output logic [63:0] sample_tick,
  output logic [12:0] sample
);
  logic [63:0] tags[0:7];
  logic [7:0] tags_valid;
  (* IOB="TRUE" *) logic [12:0] captured;
  logic [63:0] captured_tick;
  logic toggle, seen;
  always_ff @(posedge clk_adc or negedge rst_adc_n) begin
    if(!rst_adc_n) begin tags_valid<=0; for(int i=0;i<8;i++) tags[i]<=0; end
    else begin
      tags[0]<=tick; tags_valid<={tags_valid[6:0],1'b1};
      for(int i=1;i<8;i++) tags[i]<=tags[i-1];
    end
  end
  always_ff @(posedge clk_adc or negedge rst_adc_n) begin
    if(!rst_adc_n) begin captured<=0; captured_tick<=0; toggle<=0; end
    else if(tags_valid[7]) begin captured<={adc_otr,adc_d}; captured_tick<=tags[7]; toggle<=~toggle; end
  end
  // One synchronous transfer, NOT a bitwise asynchronous bus synchronizer.
  always_ff @(posedge clk_ctrl or negedge rst_ctrl_n) begin
    if(!rst_ctrl_n) begin seen<=0; sample_valid<=0; sample<=0; sample_tick<=0; end
    else begin
      seen<=toggle; sample_valid<=toggle!=seen;
      if(toggle!=seen) begin sample<=captured; sample_tick<=captured_tick; end
    end
  end
endmodule
`default_nettype wire
