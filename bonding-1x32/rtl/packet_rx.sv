`default_nettype none
module packet_rx # (parameter int TIMEOUT=200_000) (
  input wire clk, rst_n, valid, framing_error,
  input wire [7:0] data,
  output logic ready, error,
  output logic [31:0] seq,
  output logic [15:0] length,
  output logic [959:0] payload
);
  import edram_pkg::*;
  logic [2:0] state;
  logic [7:0] index;
  logic [15:0] crc, received_crc;
  integer timeout_count;
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      state<=0; index<=0; crc<=16'hffff; seq<=0; length<=0;
      payload<=0; ready<=0; error<=0; timeout_count<=0; received_crc<=0;
    end else begin
      ready<=0; error<=0;
      if(state!=0) timeout_count<=timeout_count+1;
      if(framing_error || (state!=0 && timeout_count==TIMEOUT-1)) begin
        state<=0; timeout_count<=0;
      end else if(valid) begin
        timeout_count<=0;
        case(state)
          0: if(data==8'ha5) state<=1;
          1: if(data==8'h5a) begin state<=2; index<=0; crc<=16'hffff; payload<=0; end
             else if(data!=8'ha5) state<=0;
          2: begin
            crc<=crc_byte(crc,data); index<=index+1;
            case(index)
              0: if(data!=1) state<=0;
              1: if(data!=CMD) state<=0;
              2: length[7:0]<=data;
              3: begin
                length[15:8]<=data;
                if(data!=0 || length[7:0]<1 || length[7:0]>MAX_PAYLOAD) state<=0;
              end
              4,5,6,7: seq[(index-4)*8+:8]<=data;
              default: payload[(index-8)*8+:8]<=data;
            endcase
            if(index==7+length) state<=3;
          end
          3: begin received_crc[7:0]<=data; state<=4; end
          4: begin
            if({data,received_crc[7:0]}==crc) ready<=1; else error<=1;
            state<=0;
          end
          default: state<=0;
        endcase
      end
    end
  end
endmodule
`default_nettype wire
