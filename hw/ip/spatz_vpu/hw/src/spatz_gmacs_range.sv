// SPDX-License-Identifier: Apache-2.0
// V4 ping-pong Li/Lx storage. V1 uses bank zero. Range fills bank
// zero first, then fetches at most one future batch into the other bank.
// advance_i releases a consumed input bank after the Gather operands are
// captured. Execution state and older unacknowledged writes stay in V4.
module spatz_gmacs_range
  #(parameter type req_t = logic, parameter type rsp_t = logic) (
    input  logic clk_i, rst_ni,
    input  logic start_i, range_i, advance_i, prefetch_i,
    input  logic [31:0] sources_i,
    input  logic wide_i,
    input  logic [4:0] vl_i,
    input  logic [1:0] vr_write_i, vr_word_i,
    input  logic [1:0][255:0] vr_data_i,
    output logic [1:0][1:0][255:0] data_o,
    output logic loading_o, filled_o,
    output logic [3:0] pending_o,
    output req_t [3:0] req_o,
    output logic [3:0] valid_o,
    input  logic [3:0] ready_i,
    input  rsp_t [3:0] rsp_i,
    input  logic [3:0] rsp_valid_i
  );
  logic range_q, loading_q, consume_q;
  wire filling = loading_q || prefetch_i;
  wire target = loading_q ? consume_q : !consume_q;
  logic [1:0][16:0] offset_q;
  // One 512-bit payload per source. A ninth beat covers the upper word
  // when a 32-bit span starts at byte offset 4. It never holds another VL.
  logic [1:0][1:0][8:0][63:0] bank_q;
  logic [1:0][4:0] beats;
  logic [3:0] filled;
  assign loading_o = loading_q;
  assign filled_o = &filled;
  wire step = (loading_q && filled_o) || advance_i;

  for (genvar s = 0; s < 2; s++) begin : gen_align
    wire [575:0] bank = bank_q[consume_q][s];
    // All full strides are multiples of eight, so the current bank
    // keeps the same half-word alignment as the look-ahead address.
    wire high = offset_q[s][2];
    assign beats[s] = (s == 1 && wide_i) ? vl_i :
                      ((vl_i + {4'b0, high} + 5'd1) >> 1);
    assign data_o[s] = (range_q && high) ? bank[32 +: 512] :
                                          bank[0 +: 512];
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      range_q <= 1'b0;
      consume_q <= 1'b0;
      loading_q <= 1'b0;
      offset_q <= '0;
    end else if (start_i) begin
      range_q <= range_i;
      consume_q <= 1'b0;
      loading_q <= range_i;
      // Both offsets count four-byte units, including FP64 addresses.
      offset_q[0] <= {sources_i[14:0], 2'b0};
      offset_q[1] <= {sources_i[30:16], 2'b0};
    end else if (step) begin
      // Start the next fill as soon as the first bank becomes readable.
      // Subsequent fills only start after the consumer releases its bank.
      loading_q <= 1'b0;
      if (advance_i) consume_q <= !consume_q;
      offset_q[0] <= offset_q[0] + (wide_i ? 17'd32 : 17'd64);
      offset_q[1] <= offset_q[1] + 17'd64;
    end
  end

  // Port p owns beats p, p+4 and p+8 of each source. Independent request
  // and response cursors handle arbitrary bank stalls and in-order latency.
  // Send this lane's index beats first, then its coefficient beats.
  for (genvar p = 0; p < 4; p++) begin : gen_port
    logic [2:0] sent_q, recv_q;
    wire [2:0] ni = 3'((beats[0] + 5'(3-p)) >> 2);
    wire [2:0] nv = 3'((beats[1] + 5'(3-p)) >> 2);
    wire [2:0] total = ni + nv;
    wire src = sent_q >= ni;
    wire [2:0] row = src ? sent_q - ni : sent_q;
    wire [4:0] beat = {row, p[1:0]};
    wire [16:0] base = offset_q[src];
    wire head = beat == 0 && base[2];
    wire tail = beat + 1 == beats[src] && !(src && wide_i) &&
                (vl_i[0] ^ base[2]);
    wire accept = valid_o[p] && ready_i[p];
    assign pending_o[p] = filling && recv_q < sent_q;
    wire receive = pending_o[p] && rsp_valid_i[p];
    assign valid_o[p] = filling && sent_q < total;
    assign filled[p] = recv_q == total || (receive && recv_q + 1 == total);
    always_comb begin
      req_o[p] = '0;
      req_o[p].amo = reqrsp_pkg::AMONone;
      // The memory returns a full aligned 64-bit word. Mark only live
      // bytes at either boundary, including a one-element upper half.
      req_o[p].addr = 32'h0010_0000 + {15'b0, base[16:3], head, 2'b0}
                                      + {24'b0, beat, 3'b0};
      req_o[p].strb = head ? 8'hf0 : (tail ? 8'h0f : 8'hff);
    end
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        sent_q <= '0;
        recv_q <= '0;
      end else if (start_i || step) begin
        sent_q <= '0;
        recv_q <= '0;
      end else begin
        if (accept) sent_q <= sent_q + 1'b1;
        if (receive) recv_q <= recv_q + 1'b1;
      end
    end

    for (genvar s = 0; s < 2; s++) begin : gen_source
      for (genvar b = p; b < 9; b += 4) begin : gen_beat
        wire [2:0] ticket = (s == 0 ? 3'd0 : ni) + 3'(b/4);
        wire hit = receive && recv_q == ticket && (s == 0 ? recv_q < ni : recv_q >= ni);
        // The last beat can arrive on the swap edge. Nonblocking writes
        // still use the old target bank. VRF never writes bank one.
        always_ff @(posedge clk_i) begin
          if (hit) bank_q[target][s][b] <= rsp_i[p].data;
          else if (b < 8 && vr_write_i[s] && vr_word_i[s] == 1'(b/4))
            bank_q[0][s][b] <= vr_data_i[s][64*p +: 64];
        end
      end
    end
`ifndef SYNTHESIS
    always @(posedge clk_i) if (rst_ni && filling) begin
      assert (recv_q <= sent_q && sent_q <= total && total <= 6);
      assert (!receive || recv_q < sent_q);
      assert (!(|vr_write_i));
      assert (!prefetch_i || (!loading_q && target != consume_q));
      assert (!advance_i || (prefetch_i && filled_o));
    end
`endif
  end
endmodule
