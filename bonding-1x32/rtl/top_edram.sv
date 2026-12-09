`default_nettype none
module top_edram (
  input wire sys_clk_p,sys_clk_n,rst_n,uart_rx,
  output wire uart_tx,
  output wire [4:0] pcb_addr,
  output wire pcb_enw_n,pcb_write,pcb_data,pcb_enr_n,pcb_read_n,adc_clk_out,adc_pdwn,
  input wire [11:0] adc_d,
  input wire adc_otr,power_good
);
  wire clk_ctrl,clk_adc,rst_ctrl_n,rst_adc_n;
  clock_reset u_clocks(.*);
  assign adc_pdwn=1'b0;
  edram_core u_core(.*);
endmodule
`default_nettype wire
