`default_nettype none
module packet_tx (
  input wire clk, rst_n, valid,
  output wire ready,
  input wire [7:0] kind,
  input wire [31:0] seq,
  input wire [15:0] length,
  input wire [959:0] payload,
  output logic [7:0] data,
  output wire byte_valid,
  input wire byte_ready
);
  import edram_pkg::*;
  logic sending;
  logic [7:0] idx, kind_q;
  logic [31:0] seq_q;
  logic [15:0] len_q, crc;
  logic [959:0] buf_q;
  assign ready=!sending;
  assign byte_valid=sending;
  always_comb begin
    case(idx)
      0: data=8'ha5; 1: data=8'h5a; 2: data=1; 3: data=kind_q;
      4: data=len_q[7:0]; 5: data=len_q[15:8];
      6,7,8,9: data=seq_q[(idx-6)*8+:8];
      default: if(idx==10+len_q) data=crc[7:0];
               else if(idx==11+len_q) data=crc[15:8];
               else data=buf_q[(idx-10)*8+:8];
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin sending<=0; idx<=0; crc<=16'hffff; len_q<=0; seq_q<=0; kind_q<=0; buf_q<=0; end
    else if(!sending) begin
      if(valid) begin sending<=1; idx<=0; crc<=16'hffff;
        len_q<=length; seq_q<=seq; kind_q<=kind; buf_q<=payload; end
    end else if(byte_ready) begin
      if(idx>=2 && idx<10+len_q) crc<=crc_byte(crc,data);
      if(idx==11+len_q) sending<=0; else idx<=idx+1;
    end
  end
endmodule
`default_nettype wire
