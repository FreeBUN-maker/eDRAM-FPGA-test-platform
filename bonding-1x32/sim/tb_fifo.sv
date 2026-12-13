`timescale 1ns/1ps
`default_nettype none
module tb_fifo;
  logic clk=0,rst_n=0,push=0,pop=0;
  always #5 clk=~clk;
  logic [31:0] din=0;
  wire [31:0] dout;
  wire full,valid;
  result_fifo #(.DEPTH(4),.WIDTH(32)) dut(.*);
  logic [31:0] expected[0:1023];
  integer head=0,tail=0,queued=0,checked=0;
  // Compare at the consumption boundary, including stalled output words.
  always @(posedge clk) begin
    if(!rst_n) begin head=0; tail=0; queued=0; end
    else begin
      if(valid) begin
        if(queued==0 || dout!==expected[head]) $fatal(1,"FIFO order/stall mismatch");
        if(pop) begin head=head+1; queued=queued-1; checked=checked+1; end
      end
      if(push && !full) begin expected[tail]=din; tail=tail+1; queued=queued+1; end
      if(queued>5) $fatal(1,"FIFO capacity exceeded");
    end
  end
  initial begin
    #20; rst_n=1;
    // Fill beyond capacity while stalled. Rejected pushes must not corrupt data.
    for(int i=0;i<12;i++) begin @(negedge clk); push=1; din=32'(i); end
    @(negedge clk); push=0;
    if(!full || !valid) $fatal(1,"FIFO did not fill");
    repeat(5) @(negedge clk);
    // Reset a nonempty queue: stale BRAM contents must never become valid.
    rst_n=0;
    repeat(3) @(negedge clk);
    if(valid || full) $fatal(1,"FIFO reset validity");
    rst_n=1;
    repeat(3) @(negedge clk);
    if(valid) $fatal(1,"FIFO exposed stale memory after reset");
    for(int i=0;i<400;i++) begin
      @(negedge clk); push=(i%7)<5; pop=(i%11)>3; din=32'h12340000+32'(i);
    end
    @(negedge clk); push=0; pop=1;
    while(queued!=0 || valid) @(negedge clk);
    repeat(3) @(negedge clk);
    if(checked<150) $fatal(1,"insufficient FIFO coverage");
    $display("PASS tb_fifo: %0d words, full rejection, stalls, wrap, simultaneous push/pop and reset",checked);
    $finish;
  end
  initial begin #50_000; $fatal(1,"FIFO test timeout"); end
endmodule
`default_nettype wire
