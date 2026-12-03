// Copyright (c) 2026 Maksym Marnov (Alchimist). All rights reserved.
// File-driven sampled phase-map workload through the M32 core.
// Run from the repository root with +TASK_FILE=path +OUT=existing_directory.
// Whitespace-separated input, no comments or extra tokens:
// FRP_PHASE_TASK_V1
// CELLS MODE COMPUTE_TICKS
// CELL INITIAL_STATE PHASE_HEX FREQUENCY_Q16 GAMMA_HEX ATTENUATION_Q30
// One cell record per index, in ascending order; hex words have eight digits.
// MODE: 0=FREE, 1=7:1, 2=1:7; COMPUTE_TICKS: 1..4096.
// State: -1/0/1; frequency: signed int32; attenuation: 0..1073741824.
// Phase and gamma words map one unsigned 32-bit cycle to one turn.
// Local gamma/thermal sources are disabled; file values drive those inputs.
// The computed phase/frequency snapshot is held during target execution.
// At 128/256 cells, seeding stops at verified state/capture readiness and
// scheduler position 4; the original enabled-tick bound remains enforced.
// Trace stages: 1=load, 2=compute, 3=capture, 4=execute.
`timescale 1ns/1ps
`include "frp_m32_core.sv"

module frp_m32_phase_workload_tb #(parameter int CELLS=8);
  import frp_m31_pkg::*;
  typedef logic signed [31:0] word_t;
  localparam int LANES=CELLS/4, INDEX_BITS=$clog2(CELLS);
  logic clk=0, rst_n=1, tick_enable=0, clear_counters=0;
  logic phase_load_valid=0, auto_target_enable=0;
  logic local_gamma_enable=0, gamma_update_valid=0, local_thermal_enable=0;
  logic [CELLS*32-1:0] phase_load=0, frequency_load_q16=0;
  logic [CELLS*32-1:0] gamma_effective_word=0, gamma_targets_q16=0;
  logic [CELLS*32-1:0] thermal_node_factor_q30={CELLS{32'h40000000}};
  logic [LANES-1:0] external_request_valid=0;
  logic [LANES*INDEX_BITS-1:0] external_request_cell_index=0;
  logic [LANES*2-1:0] external_request_target=0;
  logic [CELLS*2-1:0] external_target_bank=0;
  frp_m31_scheduler_mode_e scheduler_mode=FRP_MODE_FREE, scheduler_mode_q;
  frp_m31_scheduler_state_e scheduler_state_q;
  wire [CELLS*32-1:0] phase_word_q, frequency_current_q16;
  wire [CELLS*32-1:0] coupling_field_q16, phase_projection_q30;
  wire [CELLS*2-1:0] phase_target_source, registered_target_q;
  wire [CELLS*2-1:0] state_out, pending_route_out;
  wire registered_target_valid_q;
  wire [31:0] accepted_changes, switch_load_numerator, actual_direct_events, queue_overflow_events;
  wire [9:0] invariant_flags;
  wire signed [31:0] local_mean_heat_q16, stability_margin_q16;
  wire signed [31:0] local_stability_margin_q16, temperature_proxy_q16;

  frp_m32_core #(.CELLS(CELLS)) dut (
    .clk, .rst_n, .tick_enable,
    .clear_counters, .scheduler_mode, .phase_load_valid,
    .phase_load, .frequency_load_q16, .gamma_effective_word,
    .thermal_node_factor_q30, .auto_target_enable, .external_request_valid,
    .external_request_cell_index, .external_request_target, .external_target_bank,
    .local_gamma_enable, .gamma_update_valid, .gamma_targets_q16,
    .local_thermal_enable, .phase_word_q, .frequency_current_q16,
    .coupling_field_q16, .phase_projection_q30, .phase_target_source,
    .registered_target_q, .registered_target_valid_q, .state_out,
    .pending_route_out, .scheduler_mode_q, .scheduler_state_q,
    .accepted_changes, .switch_load_numerator, .actual_direct_events,
    .invariant_flags, .local_mean_heat_q16, .stability_margin_q16,
    .local_stability_margin_q16, .phase_target_domain_valid(), .registered_target_domain_valid(),
    .target_capture_accepted(), .target_capture_rejected(), .accepted_target_capture_events_q(),
    .rejected_target_capture_events_q(), .registered_request_enable(), .phase_request_valid(),
    .phase_request_cell_index(), .phase_request_target(), .execution_request_valid(),
    .execution_request_cell_index(), .execution_request_target(), .execution_target_bank(),
    .ticks_recorded_q(), .scheduler_count_free_q(), .scheduler_count_balance_q(),
    .scheduler_count_commit_q(), .scheduler_count_excite_q(), .scheduler_count_neutralize_q(),
    .request_accept(), .request_reject(), .accepted_cell_mask(),
    .neutral_routed_cell_mask(), .accepted_change_mask(), .capacity_remaining(),
    .capacity_exhausted(), .requested_direct_events(), .prevented_direct_events(),
    .neutral_routed_events(), .reserved_state_events(), .queue_overflow_events,
    .pair_coherence_q30(), .cluster_coherence_q30(), .global_coherence_q30(),
    .organization_dispersion_q30(), .normalized_cycle_cost_q16(), .temperature_proxy_q16,
    .peak_temperature_proxy_q16(), .thermal_sample_count_q(), .coherence_capacity_q16(),
    .pressure_q16(), .stable(), .local_heat_q16(),
    .local_heat_peak_q16(), .local_generated_power_q16(), .local_thermal_dissipation_q16(),
    .local_thermal_diffusion_q16(), .local_thermal_overload_q16(), .local_next_heat_q16(),
    .local_next_overload_q16(), .local_frequency_lag_q16(), .local_mean_heat_peak_q16(),
    .local_maximum_heat_peak_q16(), .local_gamma_noise_target_q16(), .local_gamma_noise_state_q16(),
    .local_gamma_drift_word(), .local_gamma_effective_word(), .local_next_gamma_drift_word(),
    .local_next_gamma_effective_word(), .phase_gamma_effective_word(), .local_thermal_node_factor_q30(),
    .local_next_thermal_node_factor_q30(), .phase_thermal_node_factor_q30(), .group_coherence_q30(),
    .level_mean_coherence_q30(), .level_min_coherence_q30(), .level_max_coherence_q30(),
    .level_dispersion_q30(), .local_coherence_compression_q30(), .local_effective_coherence_q30(),
    .local_coherence_capacity_q16(), .local_pressure_q16(), .local_stable(),
    .local_previous_margin_q16(), .local_stability_valid_q(), .local_stability_sample_count_q(),
    .local_stability_raw_coherence_q30(), .local_stability_cluster_coherence_q30(), .local_stability_mean_heat_q16(),
    .local_stability_mean_overload_q16(), .local_stability_mean_lag_q16(), .local_stability_neutral_fraction_q30(),
    .local_stability_compression_arg_q16(), .local_stability_switch_load_q16()
  );


  word_t sine_table[4096], frequency[CELLS], fields[CELLS];
  logic [31:0] phase[CELLS], initial_phase[CELLS];
  word_t initial_frequency[CELLS];
  int initial_state[CELLS], goal[CELLS];
  int mode_ref, position_ref, task_mode, compute_ticks;
  int stage, cycles, checks, routes, completions;
  int source_fd, input_fd, trace_fd, result_fd;
  string task_file, outdir;

  function automatic logic [1:0] enc(input int value);
    case(value)
      -1:return 2'b11; 0:return 2'b00; 1:return 2'b01;
      default:begin $fatal(1,"Invalid ternary value"); return 2'b10; end
    endcase
  endfunction

  function automatic int dec(input logic [1:0] value);
    case(value)
      2'b11:return -1; 2'b00:return 0; 2'b01:return 1;
      default:begin $fatal(1,"Reserved ternary encoding"); return 2; end
    endcase
  endfunction

  function automatic int selection(input logic [31:0] angle);
    word_t value;
    value=sine_table[angle[31:20]];
    return value>354334802 ? 1 : (value< -354334802 ? -1 : 0);
  endfunction

  function automatic int cadence;
    case(mode_ref)
      0:return 0;
      1:return position_ref==7 ? 2:1;
      2:return position_ref==0 ? 3:4;
      default:begin $fatal(1,"Invalid scheduler mode"); return 7; end
    endcase
  endfunction

  function automatic longint signed rounded(input longint signed v, d);
    /*verilator no_inline_task*/
    longint signed q, r;
    if (d<=0) $fatal(1,"Reference denominator must be positive");
    q=v/d; r=v%d;
    if (2*r>=d) q++;
    if (2*r<=-d) q--;
    return q;
  endfunction

  function automatic word_t clipped(input longint signed v);
    /*verilator no_inline_task*/
    if (v>2147483647) return 32'sh7fffffff;
    if (v< -64'sd2147483648) return 32'sh80000000;
    return word_t'(v);
  endfunction

  function automatic word_t product(input word_t a,b, input int fraction);
    /*verilator no_inline_task*/
    return clipped(rounded(longint'(a)*longint'(b),64'sd1<<fraction));
  endfunction

  function automatic word_t weight(input int a,b);
    /*verilator no_inline_task*/
    int span,level;
    // Find the smallest aligned dyadic block containing both cells.
    span=2; level=0;
    while (a/span!=b/span) begin span*=2; level++; end
    case(CELLS)
      8: case(level)
        0:return 516461574; 1:return 158959695; default:return 59840215;
      endcase
      16: case(level)
        0:return 436841896; 1:return 134453864;
        2:return 50615020; default:return 20691515;
      endcase
      64: case(level)
        0:return 350050538; 1:return 107740697; 2:return 40558875;
        3:return 16580545; 4:return 7091397; default:return 3120865;
      endcase
      32: case(level)
        0:return 385947114; 1:return 118789159; 2:return 44718058;
        3:return 18280826; default:return 7818597;
      endcase
      128: case(level)
        0:return 323075264;
        1:return 99438080;
        2:return 37433364;
        3:return 15302830;
        4:return 6544926;
        5:return 2880367;
        default:return 1292871;
      endcase
      256: case(level)
        0:return 301887440;
        1:return 92916768;
        2:return 34978422;
        3:return 14299245;
        4:return 6115699;
        5:return 2691468;
        6:return 1208082;
        default:return 550139;
      endcase
      default:return 0;
    endcase
  endfunction

  function automatic word_t field_for(input int receiver);
    longint signed sum;
    word_t factor, term;
    logic [31:0] angle;
    sum=0;
    for(int j=0;j<CELLS;j++) if(j!=receiver) begin
      angle=phase[j]-phase[receiver]-gamma_effective_word[receiver*32+:32];
      factor=product(word_t'(thermal_node_factor_q30[receiver*32+:32]),
                     word_t'(thermal_node_factor_q30[j*32+:32]),30);
      term=product(product(weight(receiver,j),factor,30),sine_table[angle[31:20]],30);
      sum+=longint'(term);
    end
    return product(18350,clipped(rounded(longint'(clipped(sum)),16384)),16);
  endfunction

  function automatic logic [31:0] phase_step(input word_t velocity);
    longint signed magnitude, delta;
    magnitude=longint'(velocity);
    if(magnitude<0) magnitude=-magnitude;
    delta=magnitude*10430+rounded(magnitude*64'sd1625002897,64'sd4294967296);
    return 32'(velocity<0 ? -delta:delta);
  endfunction


  function automatic string token;
    string value;
    if($fscanf(source_fd,"%s",value)!=1) $fatal(1,"WORKLOAD_INPUT missing token");
    return value;
  endfunction

  function automatic longint signed decimal_value(input longint signed low,high);
    string value;
    longint signed magnitude, result;
    int start, digit;
    value=token(); start=value.len()>0 && value.getc(0)==45 ? 1:0;
    if(value.len()<=start || value.len()>11) $fatal(1,"WORKLOAD_INPUT decimal length");
    magnitude=0;
    for(int k=start;k<value.len();k++) begin
      digit=int'(value.getc(k))-48;
      if(digit<0 || digit>9) $fatal(1,"WORKLOAD_INPUT decimal syntax");
      magnitude=magnitude*10+digit;
      if(magnitude>64'sd2147483648) $fatal(1,"WORKLOAD_INPUT integer overflow");
    end
    result=start==1 ? -magnitude:magnitude;
    if(result<low || result>high) $fatal(1,"WORKLOAD_INPUT integer range");
    return result;
  endfunction

  function automatic logic [31:0] hex_word;
    string value;
    logic [31:0] result;
    int ch, digit;
    value=token(); result=0;
    if(value.len()!=8) $fatal(1,"WORKLOAD_INPUT hex width");
    for(int k=0;k<8;k++) begin
      ch=int'(value.getc(k));
      if(ch>=48 && ch<=57) digit=ch-48;
      else if(ch>=65 && ch<=70) digit=ch-65+10;
      else if(ch>=97 && ch<=102) digit=ch-97+10;
      else begin $fatal(1,"WORKLOAD_INPUT hex syntax"); digit=0; end
      result=(result<<4)|32'(digit);
    end
    return result;
  endfunction

  task automatic require(input bit condition, input string label_text);
    checks++;
    if(!condition) $fatal(1,"PHASE_WORKLOAD cells=%0d cycle=%0d %s",CELLS,cycles,label_text);
  endtask

  task automatic step(input bit enabled);
    logic [CELLS*2-1:0] old_state, old_pending, captured;
    int advertised, changes, before_value, after_value, destination;
    clk=0; tick_enable=enabled; #1;
    old_state=state_out; old_pending=pending_route_out; captured=phase_target_source;
    advertised=int'(accepted_changes);
    require(int'(scheduler_mode_q)==mode_ref && int'(scheduler_state_q)==cadence(),"scheduler");
    require(invariant_flags==10'h3ff && actual_direct_events==0 && queue_overflow_events==0,"invariants");
    if(enabled) position_ref=(position_ref+1)%8;
    mode_ref=int'(scheduler_mode);
    clk=1; #1;
    if(enabled) require(registered_target_valid_q && registered_target_q===captured,"registered capture");
    else require(state_out===old_state && pending_route_out===old_pending,"paused retention");
    changes=0;
    for(int c=0;c<CELLS;c++) begin
      before_value=dec(old_state[2*c+:2]); after_value=dec(state_out[2*c+:2]);
      require(before_value*after_value!=-1,"direct polarity transition");
      if(before_value!=after_value) changes++;
      destination=dec(pending_route_out[2*c+:2]);
      if(destination!=0) require(after_value==0,"active-neutral ownership");
      if(old_pending[2*c+:2]!=0) begin
        if(destination==0) begin
          require(state_out[2*c+:2]===old_pending[2*c+:2],"retained destination");
          if(stage==4) completions++;
        end else require(pending_route_out[2*c+:2]===old_pending[2*c+:2],"pending retention");
      end else if(destination!=0) begin
        require(before_value*destination==-1,"mediated route origin");
        if(stage==4) begin routes++; end
      end
    end
    require(changes==(enabled ? advertised:0) && changes<=LANES,"transition accounting");
    if(stage!=0) begin
      $fdisplay(trace_fd,"%0d,%0d,%0d,%0d,%h,%h,%h,%h,%h,%0d,%0d,%0d",
        cycles,stage,enabled,phase_load_valid,
        phase_word_q,frequency_current_q16,registered_target_q,state_out,pending_route_out,
        changes,actual_direct_events,queue_overflow_events);
    end
    clk=0; #1; cycles++;
  endtask

  task automatic load_reference;
    for(int c=0;c<CELLS;c++) begin
      phase_load[32*c+:32]=phase[c]; frequency_load_q16[32*c+:32]=frequency[c];
    end
    phase_load_valid=1; step(0);
  endtask

  task automatic check_phase;
    for(int c=0;c<CELLS;c++) begin
      require(phase_word_q[32*c+:32]===phase[c],"phase oracle");
      require(frequency_current_q16[32*c+:32]===$unsigned(frequency[c]),"frequency oracle");
      require(coupling_field_q16[32*c+:32]===$unsigned(field_for(c)),"hierarchical coupling oracle");
      require(phase_projection_q30[32*c+:32]===$unsigned(sine_table[phase[c][31:20]]),"phase projection");
      require(phase_target_source[2*c+:2]===enc(selection(phase[c])),"phase selection");
    end
  endtask


  task automatic predict;
    word_t target, correction, velocity;
    int push;
    for(int c=0;c<CELLS;c++) fields[c]=field_for(c);
    push=cadence()==2 ? 655 : (cadence()==3 ? 393:197);
    for(int c=0;c<CELLS;c++) begin
      target=65536+(initial_state[c]!=0 ? 3932:0);
      correction=clipped(rounded((longint'(target)-longint'(frequency[c]))*19661,65536));
      frequency[c]=clipped(longint'(frequency[c])+longint'(correction));
      velocity=word_t'(longint'(product(frequency[c],3932,16))+push+longint'(fields[c]));
      phase[c]+=phase_step(velocity);
    end
  endtask

  function automatic bit finished;
    for(int c=0;c<CELLS;c++)
      if(state_out[2*c+:2]!==enc(goal[c]) || pending_route_out[2*c+:2]!=0) return 0;
    return 1;
  endfunction

  function automatic bit initial_ready;
    if(registered_target_valid_q!==1'b1 || pending_route_out!=='0) return 0;
    for(int c=0;c<CELLS;c++) begin
      if(state_out[2*c+:2]!==enc(initial_state[c])) return 0;
      if(registered_target_q[2*c+:2]!==enc(initial_state[c])) return 0;
    end
    return 1;
  endfunction

  task automatic seed;
    int seed_ticks;
    stage=0; auto_target_enable=0; tick_enable=0; phase_load_valid=0;
    scheduler_mode=FRP_MODE_FREE; rst_n=0;
    #1; clk=1; #1; clk=0; #1; rst_n=1; mode_ref=0; position_ref=0;
    for(int c=0;c<CELLS;c++) begin
      phase[c]=initial_state[c]==1 ? 32'h40000000 : (initial_state[c]==-1 ? 32'hc0000000:32'd0);
      frequency[c]=65536;
    end
    load_reference(); auto_target_enable=1;
    seed_ticks=0;
    if(CELLS<=64) begin
      repeat(2*CELLS+4) begin step(1); seed_ticks++; end
    end else begin
      while(seed_ticks<2*CELLS+4) begin
        step(1); seed_ticks++;
        if(initial_ready() && position_ref==4) break;
      end
    end
    require(initial_ready(),"initial state and capture ready");
    require(position_ref==4,"initial scheduler position");
    $display("PHASE_WORKLOAD_SEED cells=%0d ticks=%0d scheduler_position=%0d",
      CELLS,seed_ticks,position_ref);
    for(int c=0;c<CELLS;c++) require(state_out[2*c+:2]===enc(initial_state[c]),"initial retained state");
    require(pending_route_out=='0,"initial pending empty");
    auto_target_enable=0; scheduler_mode=frp_m31_scheduler_mode_e'(task_mode); step(0);
  endtask

  initial begin : run
    real scaled;
    int elapsed, expected_routes;
    string extra;
    if(!(CELLS inside {8,16,32,64,128,256})) $fatal(1,"Supported CELLS: 8,16,32,64,128,256");
    if(!$value$plusargs("TASK_FILE=%s",task_file)) $fatal(1,"WORKLOAD_INPUT TASK_FILE required");
    if(!$value$plusargs("OUT=%s",outdir)) outdir=".";
    source_fd=$fopen(task_file,"r");
    if(source_fd==0) $fatal(1,"WORKLOAD_INPUT file open failed");
    if(token()!="FRP_PHASE_TASK_V1") $fatal(1,"WORKLOAD_INPUT format version");
    if(decimal_value(8,256)!=CELLS) $fatal(1,"WORKLOAD_INPUT cell count mismatch");
    task_mode=int'(decimal_value(0,2)); compute_ticks=int'(decimal_value(1,4096));
    for(int c=0;c<CELLS;c++) begin
      if(decimal_value(0,CELLS-1)!=c) $fatal(1,"WORKLOAD_INPUT cell order");
      initial_state[c]=int'(decimal_value(-1,1)); initial_phase[c]=hex_word();
      initial_frequency[c]=word_t'(decimal_value(-64'sd2147483648,64'sd2147483647));
      gamma_effective_word[32*c+:32]=hex_word();
      thermal_node_factor_q30[32*c+:32]=32'(decimal_value(0,1073741824));
    end
    if($fscanf(source_fd,"%s",extra)==1) $fatal(1,"WORKLOAD_INPUT trailing token");
    $fclose(source_fd);
    for(int a=0;a<4096;a++) begin
      scaled=$sin(6.283185307179586476925286766559*real'(a)/4096.0)*1073741824.0;
      sine_table[a]=$rtoi(scaled<0 ? scaled-0.5:scaled+0.5);
    end
    input_fd=$fopen({outdir,"/phase_workload_inputs.csv"},"w");
    trace_fd=$fopen({outdir,"/phase_workload_trace.csv"},"w");
    result_fd=$fopen({outdir,"/phase_workload_results.csv"},"w");
    if(input_fd==0 || trace_fd==0 || result_fd==0) $fatal(1,"Workload output file open failed");
    $fdisplay(input_fd,"cell,cells,mode,compute_ticks,scheduler_position,initial_state,phase_word,frequency_q16,gamma_word,attenuation_q30");
    $fdisplay(trace_fd,"cycle,stage,enabled,phase_load,phase_bank,frequency_bank,registered_bank,state_bank,pending_bank,changes,direct,overflow");
    $fdisplay(result_fd,"cell,cells,mode,compute_ticks,execution_ticks,initial_state,expected_phase,actual_phase,expected_frequency_q16,actual_frequency_q16,expected_symbol,actual_symbol,pending");
    seed();
    for(int c=0;c<CELLS;c++) begin
      phase[c]=initial_phase[c]; frequency[c]=initial_frequency[c];
      $fdisplay(input_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%08h,%0d,%08h,%0d",
        c,CELLS,task_mode,compute_ticks,position_ref,initial_state[c],phase[c],frequency[c],
        gamma_effective_word[32*c+:32],thermal_node_factor_q30[32*c+:32]);
    end
    stage=1; load_reference(); check_phase(); phase_load_valid=0; stage=2;
    repeat(compute_ticks) begin
      predict(); step(1); check_phase();
      for(int c=0;c<CELLS;c++) require(state_out[2*c+:2]===enc(initial_state[c]),"retention during computation");
    end
    expected_routes=0;
    for(int c=0;c<CELLS;c++) begin
      goal[c]=selection(phase[c]);
      if(initial_state[c]*goal[c]==-1) expected_routes++;
    end
    stage=3; load_reference(); step(1);
    require(registered_target_q===phase_target_source,"task target capture");
    auto_target_enable=1; stage=4; elapsed=0;
    while(!finished() && elapsed<16*CELLS+32) begin step(1); elapsed++; end
    require(finished(),"task completion bound");
    step(0); check_phase();
    require(routes==expected_routes && completions==expected_routes,"completed task routes");
    for(int c=0;c<CELLS;c++) begin
      $fdisplay(result_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%08h,%08h,%0d,%0d,%0d,%0d,%0d",
        c,CELLS,task_mode,compute_ticks,elapsed,initial_state[c],phase[c],phase_word_q[32*c+:32],
        frequency[c],$signed(frequency_current_q16[32*c+:32]),goal[c],dec(state_out[2*c+:2]),
        dec(pending_route_out[2*c+:2]));
    end
    $fclose(input_fd); $fclose(trace_fd); $fclose(result_fd);
    $display("PHASE_WORKLOAD_PASS cells=%0d mode=%0d compute_ticks=%0d execution_ticks=%0d results=%0d checks=%0d routes=%0d completed=%0d state=%h",
      CELLS,task_mode,compute_ticks,elapsed,CELLS,checks,routes,completions,state_out);
    $finish;
  end

  initial begin #10000000; $fatal(1,"Phase workload watchdog expired"); end
endmodule
