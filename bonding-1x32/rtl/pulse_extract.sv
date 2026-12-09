`default_nettype none
module pulse_extract (
  input wire clk, rst_n, start, cancel,
  input edram_pkg::config_t cfg,
  input wire [4:0] cell_id,
  input wire write_bit, write_known,
  input wire [63:0] pulse_id, pulse_tick, write_end,
  input wire [31:0] overflow_count, missed_count,
  input wire sample_valid,
  input wire [63:0] sample_tick,
  input wire [12:0] sample,
  output logic result_valid,
  output logic [15:0] result_len,
  output logic [959:0] result_payload
);
  logic collecting, raw;
  logic [63:0] first_tick, end_tick, p_tick;
  logic [15:0] index, baseline, peak, flags;
  logic [15:0] width;
  logic [959:0] packet;
  logic [63:0] raw_counter;
  logic signed [16:0] delta, best;
  always_comb begin
    delta=$signed({1'b0,4'd0,sample[11:0]})-$signed({1'b0,baseline});
    best=$signed({1'b0,peak})-$signed({1'b0,baseline});
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      collecting<=0; raw<=0; raw_counter<=0; result_valid<=0; result_len<=0;
      result_payload<=0; packet<=0; index<=0; baseline<=0; peak<=0;
      flags<=0; first_tick<=0; end_tick<=0; p_tick<=0; width<=0;
    end else begin
      result_valid<=0;
      if(cancel) collecting<=0;
      else if(start) begin
        collecting<=1; index<=0; baseline<=0; peak<=0; flags<={12'd0,write_known,3'd0};
        p_tick<=pulse_tick; width<=cfg.read_cycles;
        first_tick<=pulse_tick-64'(cfg.pre_samples)*2;
        end_tick<=pulse_tick+64'(cfg.post_samples)*2;
        raw<=cfg.raw_every!=0 && (pulse_id==0 || raw_counter==0);
        if(pulse_id==0 || raw_counter==0) raw_counter<=64'(cfg.raw_every)-1;
        else raw_counter<=raw_counter-1;
        packet<=0;
        packet[7:0]<={3'd0,cell_id}; packet[15:8]<={7'd0,write_bit};
        packet[32+:64]<=pulse_id; packet[96+:64]<=write_end;
        packet[160+:64]<=pulse_tick;
        packet[304+:16]<=cfg.read_cycles;
        packet[320+:32]<=overflow_count; packet[352+:32]<=missed_count;
      end else if(collecting && sample_valid) begin
        if(sample_tick>=first_tick && sample_tick<end_tick) begin
          if(index==0) packet[224+:64]<=sample_tick;
          packet[416+index*16+:16]<={3'd0,sample}; index<=index+1;
          if(sample[12]) flags[0]<=1;
          if(sample_tick<p_tick) begin baseline<={4'd0,sample[11:0]}; flags[1]<=1; end
          if(sample_tick>=p_tick && sample_tick<p_tick+64'(width)) begin
            flags[2]<=1;
            if(!flags[2] || (delta<0 ? -delta : delta)>(best<0 ? -best : best)) peak<={4'd0,sample[11:0]};
          end
        end else if(sample_tick>=end_tick) begin
          collecting<=0; result_valid<=1;
          result_payload<=packet;
          result_payload[16+:16]<=flags;
          result_payload[288+:16]<=raw ? index : 16'd0;
          result_payload[384+:16]<=baseline; result_payload[400+:16]<=peak;
          result_len<=16'd52+(raw ? index*16'd2 : 16'd0);
        end
      end
    end
  end
endmodule
`default_nettype wire
