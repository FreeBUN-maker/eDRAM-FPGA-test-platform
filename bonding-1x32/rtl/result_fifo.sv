`default_nettype none
// Synchronous BRAM read into a one-entry output register; stalls never feed FSM.
module result_fifo #(parameter int DEPTH=128, WIDTH=976)(
  input wire clk, rst_n, push,
  input wire [WIDTH-1:0] din,
  output wire full,
  output logic valid,
  output logic [WIDTH-1:0] dout,
  input wire pop
);
  localparam int AW=$clog2(DEPTH);
  (* ram_style="block" *) logic [WIDTH-1:0] mem[0:DEPTH-1];
  logic [AW-1:0] wp,rp;
  logic [AW:0] count;
  wire load=(count!=0) && (!valid || pop);
  wire store=push && !full;
  assign full=count==DEPTH;
  // BRAM data ports have no asynchronous reset. Queue validity/pointers below
  // discard old contents on reset; dout is meaningful only while valid is high.
  always_ff @(posedge clk) begin
    if(rst_n && store) mem[wp]<=din;
    if(rst_n && load) dout<=mem[rp];
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin wp<=0; rp<=0; count<=0; valid<=0; end
    else begin
      if(store) wp<=wp+1'b1;
      if(load) begin rp<=rp+1'b1; valid<=1; end
      else if(pop) valid<=0;
      case({store,load})
        2'b10: count<=count+1'b1;
        2'b01: count<=count-1'b1;
        default: ;
      endcase
    end
  end
endmodule
`default_nettype wire
