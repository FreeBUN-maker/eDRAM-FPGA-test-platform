`timescale 1ns/1ps
`default_nettype none
module tb_system #(parameter int ADC_DELAY_PS=4200);
  import edram_pkg::*;
  logic clk_ctrl=0,clk_adc=0,rst_ctrl_n=0,rst_adc_n=0;
  localparam realtime CTRL_HALF_NS=500_000_000.0/CLK_HZ;
  localparam realtime ADC_HALF_NS=500_000_000.0/ADC_HZ;
  localparam int UART_BIT_CYCLES=CLK_HZ/BAUD;
  always #(CTRL_HALF_NS) clk_ctrl=~clk_ctrl;
  // Align positive ADC and control edges, as in the MMCM configuration.
  initial begin
    #(CTRL_HALF_NS);
    forever begin clk_adc=1; #(ADC_HALF_NS); clk_adc=0; #(ADC_HALF_NS); end
  end
  logic uart_rx=1,power_good=0;
  wire uart_tx;
  wire [11:0] adc_d;
  wire adc_otr;
  wire [4:0] pcb_addr;
  wire pcb_enw_n,pcb_write,pcb_data,pcb_enr_n,pcb_read_n;
  edram_core #(.PG_STABLE_CYCLES(8),.FIFO_DEPTH(4)) dut(.*);
  // Total external clock/data delay, with ideal FPGA I/O in behavioral sim.
  ad9235_model #(.TPD_NS(ADC_DELAY_PS/1000.0)) adc(.clk(clk_adc),.rst_n(rst_adc_n),
    .tick(dut.tick),.data(adc_d),.otr(adc_otr));
  wire [7:0] rx_data;
  wire rx_valid,rx_error;
  uart_rx #(.CLK_HZ(CLK_HZ),.UART_BAUD(BAUD)) host_rx(
    .clk_i(clk_ctrl),.rst_ni(rst_ctrl_n),.rx_i(uart_tx),.byte_o(rx_data),
    .byte_valid_o(rx_valid),.framing_error_o(rx_error));
  integer f,ack_count=0,result_count=0,done_count=0;
  logic [7:0] ack_status;
  // The receive parser accepts CMD; a separate byte-level check decodes output
  // through the Python protocol decoder after simulation.
  integer total_samples=0;
  always @(posedge clk_ctrl) begin
    if(rx_valid) $fwrite(f,"%02x\n",rx_data);
    if(rx_error) $fatal(1,"host framing error");
    if(pcb_write && (!pcb_read_n || !pcb_enr_n || pcb_enw_n)) $fatal(1,"interlock");
    if(dut.sample_valid) begin
      if(dut.sample[11:0]!==dut.sample_tick[11:0] || dut.sample[12]!==dut.sample_tick[5])
        $fatal(1,"ADC aperture tag mismatch tick=%d code=%d",dut.sample_tick,dut.sample);
      total_samples=total_samples+1;
    end
  end
  integer write_ticks=0,read_ticks=0,write_pulses=0,read_pulses=0;
  logic old_w=0,old_r=0;
  always @(negedge clk_ctrl) begin
    if(pcb_write) write_ticks=write_ticks+1;
    if(!pcb_read_n) read_ticks=read_ticks+1;
    if(old_w && !pcb_write) begin
      if(write_ticks!=DEFAULT_WRITE_CYCLES) $fatal(1,"write width %d",write_ticks);
      write_ticks=0; write_pulses=write_pulses+1;
    end
    if(old_r && pcb_read_n) begin
      if(read_ticks!=DEFAULT_READ_CYCLES) $fatal(1,"read width %d",read_ticks);
      read_ticks=0; read_pulses=read_pulses+1;
    end
    old_w=pcb_write; old_r=!pcb_read_n;
  end
  task automatic byte_send(input logic [7:0] value);
    @(negedge clk_ctrl); uart_rx=0; repeat(UART_BIT_CYCLES) @(negedge clk_ctrl);
    for(int i=0;i<8;i++) begin uart_rx=value[i]; repeat(UART_BIT_CYCLES) @(negedge clk_ctrl); end
    uart_rx=1; repeat(UART_BIT_CYCLES) @(negedge clk_ctrl);
  endtask
  logic [31:0] seq=0;
  task automatic command(input logic [15:0] n,input logic [959:0] p,input logic corrupt=0);
    logic [15:0] crc;
    logic [7:0] b;
    seq=seq+1; crc=16'hffff;
    byte_send(8'ha5); byte_send(8'h5a);
    for(int i=0;i<8+int'(n);i++) begin
      case(i)
        0:b=1; 1:b=CMD; 2:b=n[7:0]; 3:b=n[15:8];
        4,5,6,7:b=seq[(i-4)*8+:8];
        default:b=p[(i-8)*8+:8];
      endcase
      crc=crc_byte(crc,b); byte_send(b);
    end
    byte_send(crc[7:0]^{7'd0,corrupt}); byte_send(crc[15:8]);
    // ACK is 104 bytes. This also lets single operations finish and drain.
    repeat(CLK_HZ/400) @(negedge clk_ctrl);
  endtask
  config_t c;
  logic [959:0] p;
  initial begin
    f=$fopen("uart_output.hex","w");
    #100; rst_ctrl_n=1; rst_adc_n=1; power_good=1;
    repeat(100) @(negedge clk_ctrl);
    command(1,960'(STATUS));
    command(3,960'h010004); // WRITE cell0 bit1, unarmed
    command(2,960'h2005); // illegal cell32 (READ)
    command(1,960'(PING),1); // CRC error
    c=defaults(); c.period_ticks=200_000; c.duration_ticks=600_000; c.raw_every=1;
    p=0; p[7:0]=CONFIG; p[8+:336]=c;
    command(43,p);
    c.write_cycles=16'(MAX_WRITE_CYCLES+1); p[8+:336]=c; command(43,p); // invalid cycle count
    p=0; p[7:0]=ARM; p[8+:32]=32'h314d5241; command(5,p);
    command(3,960'h010004); // write1
    command(2,960'h0005); // read0
    command(3,960'h000b04); // write0 cell11
    command(2,960'h0b05); // read11
    command(3,960'h010c06); // run cell12 bit1
    // Wait for all three periods and queued UART records.
    repeat(700_000) @(negedge clk_ctrl);
    if(total_samples<100 || write_pulses!=3 || read_pulses!=5) $fatal(1,"unexpected operations w=%d r=%d",write_pulses,read_pulses);
    $fclose(f);
    f=$fopen("system.pass","w"); $fwrite(f,"PASS\n"); $fclose(f);
    $display("PASS tb_system samples=%0d external_delay_ps=%0d",total_samples,ADC_DELAY_PS); $finish;
  end
  initial begin #150_000_000; $fatal(1,"simulation timeout"); end
endmodule
`default_nettype wire
