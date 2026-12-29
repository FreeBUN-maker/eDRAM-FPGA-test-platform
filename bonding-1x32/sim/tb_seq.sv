`timescale 1ns/1ps
`default_nettype none
module tb_seq;
  import edram_pkg::*;
  logic clk=0,rst_n=0,pg_ready=1,start=0,abort=0,overflow=0;
  always #5 clk=~clk;
  logic [1:0] mode=0;
  logic [4:0] cell_id=0;
  logic write_bit=0;
  config_t config_in,active_config;
  wire busy,done,capture_start,capture_cancel,active_bit,write_known;
  wire [7:0] reason;
  wire [63:0] tick,write_end,pulse_id,pulse_tick;
  wire [31:0] missed_count;
  wire [4:0] active_cell,pcb_addr;
  wire pcb_enw_n,pcb_write,pcb_data,pcb_enr_n,pcb_read_n;
  edram_seq dut(.*);
  task automatic reset();
    @(negedge clk); rst_n=0; start=0; abort=0; overflow=0; pg_ready=1;
    repeat(3) @(negedge clk); rst_n=1;
  endtask
  task automatic launch(input logic [1:0] m);
    @(negedge clk); mode=m; start=1;
    @(negedge clk); start=0;
  endtask
  task automatic check_idle();
    if(pcb_write || !pcb_enw_n || !pcb_enr_n || !pcb_read_n || pcb_data || busy)
      $fatal(1,"unsafe idle");
  endtask
  task automatic await_state(input logic [4:0] expected);
    // Clocked polling avoids XSim 2018 wait() sensitivity issues with a
    // hierarchical enum compared to a for-loop variable.
    while(dut.state!=expected) @(negedge clk);
  endtask
  integer high_cycles;
  logic [63:0] previous_tick;
  always @(negedge clk) begin
    if(pcb_write && (!pcb_enr_n || !pcb_read_n || pcb_enw_n)) $fatal(1,"write interlock");
    if(!pcb_read_n && (pcb_write || !pcb_enw_n || pcb_data || pcb_enr_n)) $fatal(1,"read interlock");
  end
  initial begin
    config_in=defaults(); reset();
    if(!valid_config(config_in)) $fatal(1,"invalid defaults");
    for(int cell_index=0;cell_index<32;cell_index++) begin
      cell_id=5'(cell_index); write_bit=1'(cell_index%2); launch(0);
      wait(pcb_write); high_cycles=0;
      while(pcb_write) begin
        @(negedge clk);
        if(pcb_write) high_cycles=high_cycles+1;
        if(pcb_addr!==cell_to_addr(5'(cell_index)) || pcb_data!==1'(cell_index%2)) $fatal(1,"mapping/data");
      end
      if(high_cycles!=DEFAULT_WRITE_CYCLES) $fatal(1,"off-by-one write %0d",high_cycles);
      wait(done); @(negedge clk); check_idle();
    end
    // Abort at every active sequencer state, preserving data during exit hold.
    for(int s=1;s<=15;s++) begin
      reset(); cell_id=0; write_bit=1; launch(2);
      await_state(5'(s));
      @(negedge clk); abort=1;
      @(negedge clk); abort=0;
      if(pcb_write || !pcb_read_n) $fatal(1,"abort did not remove pulse");
      wait(done); @(negedge clk); check_idle();
      if(reason!=1) $fatal(1,"abort reason");
    end
    reset(); launch(2); wait(pcb_write);
    @(negedge clk); pg_ready=0;
    @(negedge clk); if(pcb_write) $fatal(1,"PG write shutdown");
    wait(done); @(negedge clk); check_idle(); if(reason!=2) $fatal(1,"PG reason");
    reset(); launch(2); wait(!pcb_read_n);
    @(negedge clk); overflow=1;
    @(negedge clk); overflow=0;
    wait(done); @(negedge clk); check_idle(); if(reason!=3) $fatal(1,"overflow reason");
    // Cross 2^32 and reach the 120s end using direct tick jumps.
    reset(); config_in=defaults(); config_in.period_ticks=64'(CLK_HZ)*40;
    dut.tick=64'hffff_ff80;
    launch(2); await_state(dut.RWAIT);
    if(dut.end_tick-write_end!=64'(CLK_HZ)*120) $fatal(1,"120s truncation");
    previous_tick=pulse_tick;
    for(int i=0;i<2;i++) begin
      @(negedge clk); dut.tick=dut.next_tick-64'(config_in.baseline_cycles);
      wait(capture_start); @(negedge clk);
      if(pulse_tick-previous_tick!=config_in.period_ticks) $fatal(1,"absolute schedule");
      previous_tick=pulse_tick;
      await_state(dut.RWAIT);
    end
    @(negedge clk); dut.tick=dut.end_tick;
    wait(done); @(negedge clk); check_idle();
    if(pulse_id!=3 || reason!=0) $fatal(1,"long run completion");
    // Missing a deadline stops safely without compressed catch-up pulses.
    reset(); config_in=defaults(); launch(2); await_state(dut.RWAIT);
    @(negedge clk); dut.tick=dut.next_tick;
    wait(done); @(negedge clk); check_idle();
    if(reason!=4 || missed_count!=1) $fatal(1,"missed schedule detection");
    reset(); check_idle();
    $display("PASS tb_seq: 32 cells, widths, abort states, PG, overflow, 120s/64bit, missed pulse"); $finish;
  end
  initial begin #5_000_000; $fatal(1,"seq timeout state=%0d tick=%0d next=%0d end=%0d",dut.state,tick,dut.next_tick,dut.end_tick); end
endmodule
`default_nettype wire
