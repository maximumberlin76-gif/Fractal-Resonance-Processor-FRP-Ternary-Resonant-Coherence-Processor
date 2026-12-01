// Sampled phase-map task executed by the M32 phase and ternary paths.
// Modes: 0=FREE, 1=7:1, 2=1:7. Trace stages: 1=load, 2=compute, 3=capture, 4=execute.
// The computed phase/frequency snapshot is held during ternary execution.
// External gamma and attenuation are explicit task inputs; local source enables are zero.
// Run from the repository root; +OUT selects an existing output directory.
`timescale 1ns/1ps
`include "frp_m32_core.sv"

module frp_m32_phase_map_task_tb #(parameter int CELLS=8);
  import frp_m31_pkg::*;
  typedef logic signed [31:0] word_t;
  localparam int LANES=CELLS/4, INDEX_BITS=$clog2(CELLS);
  localparam int BANK_WORDS=(2*CELLS+63)/64;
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
  logic [31:0] phase[CELLS], isolated[CELLS], initial_phase[CELLS];
  word_t initial_frequency[CELLS];
  int goal[CELLS], seed_state, mode_ref, position_ref;
  int task_id, task_mode, profile, stage, cycles, input_fd, trace_fd, result_fd;
  int checks, results, routes, completions, relative_choices, neutral_updates;
  int target_bins[3], mode_effects[3], mode_routes[3][2];
  string outdir;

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
      default: case(level)
        0:return 385947114; 1:return 118789159; 2:return 44718058;
        3:return 18280826; default:return 7818597;
      endcase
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

  task automatic require(input bit condition, input string label_text);
    checks++;
    if(!condition) $fatal(1,"PHASE_MAP cells=%0d task=%0d cycle=%0d %s",
                         CELLS,task_id,cycles,label_text);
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
        if(stage==4) begin routes++; mode_routes[task_mode][destination==1]++; end
      end
    end
    require(changes==(enabled ? advertised:0) && changes<=LANES,"transition accounting");
    if(stage!=0) begin
      $fdisplay(trace_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%h,%h,%h,%h,%h,%0d,%0d,%0d,%0d,%0d",
        task_id,CELLS,task_mode,profile,cycles,stage,enabled,phase_load_valid,
        phase_word_q,frequency_current_q16,registered_target_q,state_out,pending_route_out,
        changes,actual_direct_events,queue_overflow_events,local_mean_heat_q16,local_stability_margin_q16);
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
    word_t target, correction, velocity, free_velocity, previous_frequency;
    logic [31:0] previous_phase;
    int push;
    for(int c=0;c<CELLS;c++) fields[c]=field_for(c);
    push=cadence()==2 ? 655 : (cadence()==3 ? 393:197);
    for(int c=0;c<CELLS;c++) begin
      previous_frequency=frequency[c]; previous_phase=phase[c];
      target=65536+(seed_state!=0 ? 3932:0);
      correction=clipped(rounded((longint'(target)-longint'(frequency[c]))*19661,65536));
      frequency[c]=clipped(longint'(frequency[c])+longint'(correction));
      free_velocity=word_t'(longint'(product(frequency[c],3932,16))+push);
      velocity=word_t'(longint'(free_velocity)+longint'(fields[c]));
      isolated[c]+=phase_step(free_velocity);
      phase[c]+=phase_step(velocity);
      if(seed_state==0 && frequency[c]!=previous_frequency && phase[c]!=previous_phase)
        neutral_updates++;
    end
  endtask

  function automatic bit finished;
    for(int c=0;c<CELLS;c++)
      if(state_out[2*c+:2]!==enc(goal[c]) || pending_route_out[2*c+:2]!=0) return 0;
    return 1;
  endfunction

  task automatic seed;
    stage=0; auto_target_enable=0; tick_enable=0; phase_load_valid=0;
    scheduler_mode=FRP_MODE_FREE; rst_n=0;
    #1; clk=1; #1; clk=0; #1; rst_n=1; mode_ref=0; position_ref=0;
    for(int c=0;c<CELLS;c++) begin
      phase[c]=seed_state==1 ? 32'h40000000 : (seed_state==-1 ? 32'hc0000000:32'd0);
      frequency[c]=65536;
    end
    load_reference(); auto_target_enable=1;
    repeat(2*CELLS+4) step(1);
    for(int c=0;c<CELLS;c++) require(state_out[2*c+:2]===enc(seed_state),"initial retained state");
    require(pending_route_out=='0,"initial pending empty");
    auto_target_enable=0; scheduler_mode=frp_m31_scheduler_mode_e'(task_mode); step(0);
  endtask

  initial begin : run
    real scaled;
    int iterations, elapsed, task_routes, task_completions;
    if(!(CELLS inside {8,16,32,64})) $fatal(1,"Supported CELLS: 8,16,32,64");
    if(!$value$plusargs("OUT=%s",outdir)) outdir=".";
    input_fd=$fopen({outdir,"/phase_map_inputs.csv"},"w");
    trace_fd=$fopen({outdir,"/phase_map_trace.csv"},"w");
    result_fd=$fopen({outdir,"/phase_map_results.csv"},"w");
    if(input_fd==0 || trace_fd==0 || result_fd==0) $fatal(1,"Output file open failed");
    $fdisplay(input_fd,"task,cells,mode,profile,cell,compute_ticks,scheduler_position,initial_state,phase_word,frequency_q16,gamma_word,attenuation_q30");
    $fdisplay(trace_fd,"task,cells,mode,profile,cycle,stage,enabled,phase_load,phase_bank,frequency_bank,registered_bank,state_bank,pending_bank,changes,direct,overflow,mean_heat_q16,local_margin_q16");
    $fdisplay(result_fd,"task,cells,mode,profile,cell,compute_ticks,execution_ticks,initial_state,expected_phase,actual_phase,expected_frequency_q16,actual_frequency_q16,isolated_phase,isolated_symbol,expected_symbol,actual_symbol,pending,routes,completed");
    for(int a=0;a<4096;a++) begin
      scaled=$sin(6.283185307179586476925286766559*real'(a)/4096.0)*1073741824.0;
      sine_table[a]=$rtoi(scaled<0 ? scaled-0.5:scaled+0.5);
    end
    for(int mode=0;mode<3;mode++) for(int initial_value=-1;initial_value<=1;initial_value++)
      for(int pattern=0;pattern<4;pattern++) begin
        task_id++; task_mode=mode; profile=pattern; seed_state=initial_value;
        seed(); iterations=profile<2 ? 1:16;
        for(int c=0;c<CELLS;c++) begin
          case(profile)
            0: phase[c]=seed_state==1 ? 32'hc0000000:32'h40000000;
            1: phase[c]=32'd219<<20;
            2: phase[c]=c%2==0 ? 32'd0:32'h80000000;
            3: phase[c]=(32'(c%4)<<30)+32'(c*1048576);
          endcase
          frequency[c]=word_t'(67584+c*17);
          initial_phase[c]=phase[c]; initial_frequency[c]=frequency[c]; isolated[c]=phase[c];
          gamma_effective_word[32*c+:32]=32'd644245094;
          thermal_node_factor_q30[32*c+:32]=profile==3 ? 32'h20000000:32'h40000000;
          $fdisplay(input_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%08h,%0d,%08h,%0d",
            task_id,CELLS,task_mode,profile,c,iterations,position_ref,seed_state,initial_phase[c],initial_frequency[c],
            gamma_effective_word[32*c+:32],thermal_node_factor_q30[32*c+:32]);
        end
        stage=1; load_reference(); check_phase(); phase_load_valid=0; stage=2;
        repeat(iterations) begin
          predict(); step(1); check_phase();
          for(int c=0;c<CELLS;c++) require(state_out[2*c+:2]===enc(seed_state),"retention during computation");
        end
        for(int c=0;c<CELLS;c++) begin
          goal[c]=selection(phase[c]); target_bins[goal[c]+1]++;
          if(goal[c]!=selection(isolated[c])) begin relative_choices++; mode_effects[mode]++; end
        end
        stage=3; load_reference(); step(1);
        require(registered_target_q===phase_target_source,"task target capture");
        auto_target_enable=1; stage=4; elapsed=0;
        task_routes=routes; task_completions=completions;
        while(!finished() && elapsed<16*CELLS+32) begin step(1); elapsed++; end
        require(finished(),"task completion bound");
        step(0); check_phase();
        require(routes-task_routes==completions-task_completions,"completed task routes");
        for(int c=0;c<CELLS;c++) begin
          $fdisplay(result_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%08h,%08h,%0d,%0d,%08h,%0d,%0d,%0d,%0d,%0d,%0d",
            task_id,CELLS,task_mode,profile,c,iterations,elapsed,seed_state,
            phase[c],phase_word_q[32*c+:32],frequency[c],$signed(frequency_current_q16[32*c+:32]),
            isolated[c],selection(isolated[c]),goal[c],dec(state_out[2*c+:2]),dec(pending_route_out[2*c+:2]),
            routes-task_routes,completions-task_completions);
          results++;
        end
      end
    require(task_id==36 && results==36*CELLS,"result matrix");
    require(routes>0 && routes==completions && neutral_updates>0,"active-neutral execution");
    for(int m=0;m<3;m++) require(mode_effects[m]>0 && mode_routes[m][0]>0 && mode_routes[m][1]>0,"mode participation");
    foreach(target_bins[k]) require(target_bins[k]>0,"ternary output domain");
    $fclose(input_fd); $fclose(trace_fd); $fclose(result_fd);
    $display("PHASE_MAP_PASS cells=%0d tasks=%0d results=%0d checks=%0d routes=%0d completed=%0d relative_choices=%0d neutral_updates=%0d",
      CELLS,task_id,results,checks,routes,completions,relative_choices,neutral_updates);
    $finish;
  end

  initial begin #10000000; $fatal(1,"Phase-map task watchdog expired"); end
endmodule
