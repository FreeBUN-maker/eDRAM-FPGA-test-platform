`default_nettype none
module edram_seq (
  input wire clk, rst_n, pg_ready, start, abort,
  input wire [1:0] mode, // 0=write, 1=read once, 2=write then periodic read
  input wire [4:0] cell_id,
  input wire write_bit,
  input edram_pkg::config_t config_in,
  input wire overflow,
  output logic busy, done,
  output logic [7:0] reason,
  output logic [63:0] tick, write_end, pulse_id, pulse_tick,
  output logic [31:0] missed_count,
  output logic [4:0] active_cell,
  output logic active_bit, write_known,
  output logic capture_start, capture_cancel,
  output edram_pkg::config_t active_config,
  output logic [4:0] pcb_addr,
  output logic pcb_enw_n, pcb_write, pcb_data, pcb_enr_n, pcb_read_n
);
  import edram_pkg::*;
  typedef enum logic [4:0] {IDLE,WI,WA,WC,WS,WP,WH,WZ,WR,
    RI,RA,RC,RB,RP,RR,RWAIT,XH,XZ,XI} state_t;
  state_t state;
  logic [15:0] remaining;
  logic [1:0] mode_q;
  logic [63:0] next_tick, end_tick;
  logic [4:0] written_cell;
  logic written_bit, written_valid;
  task automatic enter(input state_t s,input logic [15:0] cycles);
    state<=s; remaining<=cycles;
  endtask
  task automatic baseline();
    enter(RB,active_config.baseline_cycles);
    pulse_tick<=tick+64'(active_config.baseline_cycles);
    capture_start<=1;
  endtask
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      tick<=0; write_end<=0; pulse_id<=0; pulse_tick<=0; missed_count<=0;
      busy<=0; done<=0; reason<=0; state<=IDLE; remaining<=0; mode_q<=0;
      next_tick<=0; end_tick<=0; active_cell<=0; active_bit<=0;
      written_cell<=0; written_bit<=0; written_valid<=0; write_known<=0;
      active_config<=defaults(); capture_start<=0; capture_cancel<=0;
      pcb_addr<=0; pcb_enw_n<=1; pcb_write<=0; pcb_data<=0; pcb_enr_n<=1; pcb_read_n<=1;
    end else begin
      tick<=tick+1; done<=0; capture_start<=0; capture_cancel<=0;
      if(busy && state!=XH && state!=XZ && state!=XI && (abort || !pg_ready || overflow)) begin
        reason<=!pg_ready ? 8'd2 : overflow ? 8'd3 : 8'd1;
        pcb_write<=0; pcb_read_n<=1; capture_cancel<=1;
        written_valid<=0;
        enter(XH,active_config.hold_cycles>active_config.recover_cycles ?
          active_config.hold_cycles : active_config.recover_cycles);
      end else if(state==IDLE) begin
        if(start) begin
          active_config<=config_in; active_cell<=cell_id; active_bit<=write_bit;
          mode_q<=mode; busy<=1; reason<=0; pulse_id<=0; missed_count<=0;
          write_known<=mode!=1 || (written_valid && written_cell==cell_id);
          if(mode==1) active_bit<=written_bit;
          enter(mode==1 ? RI : WI,config_in.isolate_cycles);
        end
      end else if(remaining>1) remaining<=remaining-1;
      else case(state)
        WI: begin pcb_addr<=cell_to_addr(active_cell); enter(WA,active_config.addr_cycles); end
        WA: begin pcb_enw_n<=0; enter(WC,active_config.connect_cycles); end
        WC: begin pcb_data<=active_bit; enter(WS,active_config.setup_cycles); end
        WS: begin pcb_write<=1; enter(WP,active_config.write_cycles); end
        WP: begin pcb_write<=0; enter(WH,active_config.hold_cycles); end
        WH: begin pcb_data<=0; enter(WZ,active_config.zero_cycles); end
        WZ: begin pcb_enw_n<=1; enter(WR,active_config.isolate_cycles); end
        WR: begin
          write_end<=tick; written_cell<=active_cell; written_bit<=active_bit; written_valid<=1;
          end_tick<=tick+active_config.duration_ticks;
          if(mode_q==0) begin busy<=0; done<=1; state<=IDLE; end
          else enter(RI,active_config.isolate_cycles);
        end
        RI: begin pcb_addr<=cell_to_addr(active_cell); enter(RA,active_config.addr_cycles); end
        RA: begin pcb_enr_n<=0; enter(RC,active_config.connect_cycles); end
        RC: baseline();
        RB: begin
          pcb_read_n<=0; enter(RP,active_config.read_cycles);
          next_tick<=tick+active_config.period_ticks;
          pulse_id<=pulse_id+1;
        end
        RP: begin pcb_read_n<=1; enter(RR,active_config.recover_cycles); end
        RR: begin
          if(mode_q==1) begin pcb_enr_n<=1; busy<=0; done<=1; state<=IDLE; end
          else begin state<=RWAIT; remaining<=1; end
        end
        RWAIT: begin
          if(tick>=end_tick || next_tick>=end_tick) begin
            if(tick>=end_tick) begin pcb_enr_n<=1; busy<=0; done<=1; state<=IDLE; end
          end else if(tick==next_tick-64'(active_config.baseline_cycles)) baseline();
          else if(tick>next_tick-64'(active_config.baseline_cycles)) begin
            missed_count<=missed_count+1; reason<=4; pcb_read_n<=1;
            enter(XH,active_config.recover_cycles); capture_cancel<=1;
          end
        end
        XH: begin pcb_data<=0; enter(XZ,active_config.zero_cycles); end
        XZ: begin pcb_enw_n<=1; pcb_enr_n<=1; enter(XI,active_config.isolate_cycles); end
        XI: begin busy<=0; done<=1; state<=IDLE; end
        default: state<=IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
