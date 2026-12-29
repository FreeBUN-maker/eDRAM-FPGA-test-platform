`default_nettype none
module reset_sync(input wire clk, async_ok, output wire rst_n);
  (* ASYNC_REG="TRUE" *) logic [2:0] release_q;
  always_ff @(posedge clk or negedge async_ok)
    if(!async_ok) release_q<=0; else release_q<={release_q[1:0],1'b1};
  assign rst_n=release_q[2];
endmodule
module clock_reset(input wire sys_clk_p,sys_clk_n,rst_n,
  output wire clk_ctrl,clk_adc,rst_ctrl_n,rst_adc_n,adc_clk_out);
  // Use integer output dividers for both clocks in every build profile.
  localparam int MMCM_MULT=edram_pkg::CLK_HZ==16_000_000 ? 4 : 5;
  localparam int MMCM_VCO_HZ=200_000_000*MMCM_MULT;
  localparam real CTRL_DIVIDE=real'(MMCM_VCO_HZ)/edram_pkg::CLK_HZ;
  localparam int ADC_DIVIDE=MMCM_VCO_HZ/edram_pkg::ADC_HZ;
  wire clk_in,fb,fb_buf,ctrl_raw,adc_raw,locked;
  IBUFDS u_input(.I(sys_clk_p),.IB(sys_clk_n),.O(clk_in));
  MMCME4_BASE #(.CLKIN1_PERIOD(5.0),.DIVCLK_DIVIDE(1),.CLKFBOUT_MULT_F(real'(MMCM_MULT)),
    .CLKOUT0_DIVIDE_F(CTRL_DIVIDE),.CLKOUT1_DIVIDE(ADC_DIVIDE),.STARTUP_WAIT("FALSE")) u_mmcm (
    .CLKIN1(clk_in),.CLKFBIN(fb_buf),.RST(!rst_n),.PWRDWN(1'b0),
    .CLKFBOUT(fb),.CLKFBOUTB(),.CLKOUT0(ctrl_raw),.CLKOUT0B(),
    .CLKOUT1(adc_raw),.CLKOUT1B(),.CLKOUT2(),.CLKOUT2B(),.CLKOUT3(),
    .CLKOUT3B(),.CLKOUT4(),.CLKOUT5(),.CLKOUT6(),.LOCKED(locked));
  BUFG u_fb_buf(.I(fb),.O(fb_buf));
  BUFG u_ctrl_buf(.I(ctrl_raw),.O(clk_ctrl));
  BUFG u_adc_buf(.I(adc_raw),.O(clk_adc));
  reset_sync u_ctrl_rst(.clk(clk_ctrl),.async_ok(rst_n && locked),.rst_n(rst_ctrl_n));
  reset_sync u_adc_rst(.clk(clk_adc),.async_ok(rst_n && locked),.rst_n(rst_adc_n));
  ODDRE1 #(.SIM_DEVICE("ULTRASCALE_PLUS")) u_forward (
    .C(clk_adc),.D1(1'b1),.D2(1'b0),.SR(!rst_adc_n),.Q(adc_clk_out));
endmodule
`default_nettype wire
