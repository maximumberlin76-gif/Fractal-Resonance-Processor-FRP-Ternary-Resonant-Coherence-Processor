`timescale 1ns/1ps

module frp_m32_gamma_delivery_formal #(
  parameter int CELLS = 8
) (
  input logic clk, rst_n, load_begin,
  input logic configured, request_valid, request_ready,
  input logic bank_ready, bank_valid, busy, idle, drawing, twisting, loading, unconfigured,
  input logic [9:0] draw_index, twist_index,
  input logic [$clog2(CELLS)-1:0] lane,
  input logic half_word,
  input logic [26:0] fraction_high,
  input logic [31:0] tempered_word,
  input logic signed [31:0] target_word,
  input logic [32*CELLS-1:0] pending_bank, output_bank,
  output wire [15:0] reach
);
  localparam int COUNT_BITS = $clog2(2*CELLS+1);
  localparam logic [COUNT_BITS-1:0] WORDS = COUNT_BITS'(2*CELLS);

  // An accepted request consumes two words per lane, in ascending lane order.
  // A twist inserts 624 cycles without consuming a draw word.
  logic active, expected_valid;
  logic [COUNT_BITS-1:0] consumed;
  logic [9:0] expected_index, twist_left;
  logic [26:0] saved_high;
  logic [32*CELLS-1:0] assembled, published;
  wire accept = rst_n && !load_begin && request_valid && request_ready;
  wire draw = active && twist_left == 0;
  wire final_word = consumed == WORDS - 1'b1;
  wire [$clog2(CELLS)-1:0] expected_lane =
      $clog2(CELLS)'(consumed >> 1);
  wire [32*CELLS-1:0] next_assembled;

  for (genvar i = 0; i < CELLS; i++) begin : assemble_lane
    assign next_assembled[32*i +: 32] =
        expected_lane == i ? target_word : assembled[32*i +: 32];
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      active         <= 1'b0;
      expected_valid <= 1'b0;
      consumed       <= '0;
      expected_index <= '0;
      twist_left     <= '0;
      saved_high     <= '0;
      assembled      <= '0;
      published      <= '0;
    end else if (load_begin) begin
      active         <= 1'b0;
      expected_valid <= 1'b0;
      consumed       <= '0;
      expected_index <= '0;
      twist_left     <= '0;
      saved_high     <= '0;
      assembled      <= '0;
      published      <= '0;
    end else begin
      if (expected_valid && bank_ready) expected_valid <= 1'b0;
      if (accept) begin
        active         <= 1'b1;
        consumed       <= '0;
        expected_index <= draw_index;
        twist_left     <= draw_index == 10'd624 ? 10'd624 : 10'd0;
        assembled      <= '0;
      end else if (active) begin
        if (twist_left != 0) begin
          twist_left <= twist_left - 10'd1;
          if (twist_left == 1) expected_index <= '0;
        end else begin
          consumed       <= consumed + 1'b1;
          expected_index <= expected_index + 10'd1;
          if (!consumed[0]) saved_high <= tempered_word[31:5];
          else assembled <= next_assembled;
          if (final_word) begin
            active         <= 1'b0;
            expected_valid <= 1'b1;
            published      <= next_assembled;
          end else if (expected_index == 10'd623) begin
            twist_left <= 10'd624;
          end
        end
      end
    end
  end

  always @(posedge clk) begin
    assert (request_ready == (rst_n && !load_begin && configured && idle && !bank_valid));
    assert (busy == active);
    assert (bank_valid == expected_valid);
    assert (!(busy && bank_valid));
    assert (consumed <= WORDS);
    assert (unconfigured || loading || idle || drawing || twisting);
    assert (configured == (idle || drawing || twisting));
    if (loading || configured) assert (draw_index <= 10'd624);
    if (!active) assert (twist_left == 0);
    assert (twist_left <= 10'd624);
    if (accept) assert (!active && !expected_valid && draw_index <= 10'd624);
    if (bank_valid) assert (idle && configured && !request_ready);
    if (active) begin
      assert (configured && !request_ready && consumed < WORDS);
      assert (draw_index == expected_index && expected_index <= 10'd624);
      assert (lane == expected_lane && half_word == consumed[0]);
      if (consumed[0]) assert (fraction_high == saved_high);
      if (twist_left != 0) begin
        assert (twisting && !drawing && expected_index == 10'd624);
        assert ({1'b0, twist_index} + {1'b0, twist_left} == 11'd624);
      end else begin
        assert (drawing && !twisting && expected_index < 10'd624);
      end
    end
  end

  for (genvar i = 0; i < CELLS; i++) begin : bank_lane
    always @(posedge clk) begin
      output_matches: assert (output_bank[32*i +: 32] == published[32*i +: 32]);
      if (active)
        pending_matches: assert (pending_bank[32*i +: 32] == assembled[32*i +: 32]);
    end
  end

  // These witnesses distinguish initial, mid-pair and between-lane twists.
  assign reach[0] = accept && draw_index == 0;
  assign reach[1] = accept && draw_index == 10'd624;
  assign reach[2] = rst_n && !load_begin && draw && !consumed[0] && expected_index == 10'd623;
  assign reach[3] = rst_n && !load_begin && draw && consumed[0] && !final_word && expected_index == 10'd623;
  assign reach[4] = rst_n && !load_begin && active && twist_left == 1 && consumed[0];
  assign reach[5] = rst_n && !load_begin && active && twist_left == 1 && consumed != 0 && !consumed[0];
  assign reach[6] = rst_n && !load_begin && draw && final_word && expected_index == 10'd623;
  assign reach[7] = rst_n && !load_begin && draw && final_word && bank_ready;
  assign reach[8] = rst_n && !load_begin && bank_valid && !bank_ready && request_valid;
  assign reach[9] = rst_n && !load_begin && bank_valid && bank_ready && request_valid;
  assign reach[10] = rst_n && load_begin && active && twist_left != 0;
  assign reach[11] = rst_n && load_begin && draw && consumed[0];
  assign reach[12] = rst_n && load_begin && bank_valid;
  assign reach[13] = rst_n && !load_begin && draw && request_valid;
  assign reach[14] = rst_n && !load_begin && active && twist_left != 0 && request_valid;
  assign reach[15] = rst_n && !load_begin && bank_valid && bank_ready;

  for (genvar k = 0; k < $bits(reach); k++) begin : delivery_witness
    always_comb cover (reach[k]);
  end
endmodule

bind frp_m32_gamma_target_source frp_m32_gamma_delivery_formal #(
  .CELLS($bits(gamma_targets_q16) / 32)
) gamma_delivery_check (
  .clk, .rst_n, .load_begin, .configured, .request_valid, .request_ready,
  .bank_ready, .bank_valid, .busy,
  .idle(state_q == IDLE), .drawing(state_q == DRAW), .twisting(state_q == TWIST),
  .loading(state_q == LOADING), .unconfigured(state_q == UNCONFIGURED),
  .draw_index(index_q), .twist_index(twist_q), .lane(lane_q),
  .half_word(half_q), .fraction_high(fraction_high_q), .tempered_word, .target_word,
  .pending_bank(pending_bank_q), .output_bank(gamma_targets_q16), .reach()
);
