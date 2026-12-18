// SPDX-License-Identifier: Apache-2.0
// V4: two execution batches share the existing ping-pong Range loader.
// Gather and MAC of the younger batch may overlap older Scatter traffic.
// V1 consumes serial VRF slices. No data path connects stores to Gather.
// S3 contract: VLEN=512, ELEN=64, LMUL=1/2/4/8, 32-bit unsigned element indices.
// For every active k: X[Li[k]] = fma(-alpha, Lx[k], X[Li[k]]).
// Indices must be distinct within one batch. A repeated X address in
// another batch is read from TCDM only after its older store response.
module spatz_gmacs_v1
  import spatz_pkg::*;
  #(parameter type req_t = logic, parameter type rsp_t = logic) (
    input  logic clk_i, rst_ni,
    input  logic start_i, fp64_i, range_i,
    input  logic [31:0] dest_count_i,
    input  logic [7:0] vl_i,
    input  logic [4:0] index_reg_i, coeff_reg_i,
    input  logic [31:0] base_i,
    input  logic [63:0] alpha_i,
    output logic busy_o, done_o, fp64_o,
    output logic [63:0] alpha_o,

    // Port 0 reads Li, port 1 reads Lx. Each grant is independent. The
    // original VLSU is idle while these ports are borrowed.
    output vrf_addr_t [1:0] raddr_o,
    output logic [1:0] re_o,
    input  vrf_data_t [1:0] rdata_i,
    input  logic [1:0] rvalid_i,

    // S3 TCDM returns exactly one response per accepted request, in order
    // per port, no earlier than the next cycle. No fixed latency is assumed.
    output req_t [3:0] req_o,
    output logic [3:0] req_valid_o,
    input  logic [3:0] req_ready_i,
    input  rsp_t [3:0] rsp_i,
    input  logic [3:0] rsp_valid_i,

    // B and C feed existing FPnew FMADD units. The result FIFOs below are
    // sized for both resident batches so FPnew never needs to stall.
    output logic [3:0][63:0] coeff_o, x_o,
    output logic [3:0] mac_valid_o,
    input  logic [3:0] mac_ready_i, result_valid_i,
    input  logic [3:0][63:0] result_i
  );

  logic active_q, wide_q;
  logic [4:0] vl_q;
  logic [31:0] base_q;
  logic [63:0] alpha_q;
  vrf_addr_t [1:0] src_q; // 256-bit word addresses, not register IDs
  logic [1:0][1:0] words_q;
  logic [1:0][1:0][255:0] src_data_q;
  logic [3:0] drained;

  assign busy_o  = active_q;
  // An entire range occupies one controller reservation. Only the last
  // store ACK of the last batch completes the architectural instruction.
  logic range_q, loading;
  logic [15:0] left_q;
  wire executing = active_q && !loading;
  wire [15:0] rest = left_q - {11'b0,vl_q};
  wire prefetch = executing && range_q && rest != 0;
  logic filled;
  // Swap the input bank once every current Gather has captured its
  // address and coefficient. Only the *previous* execution batch must
  // have retired. Its last ACK can release the window on this very edge.
  // Pending results of the current batch remain live across the swap.
  logic [3:0] issued, older_clear;
  logic [3:0][7:0] older_q;
  logic [3:0][7:0][31:0] addr_q;
  wire advance = prefetch && filled && (&issued) && (&older_clear);
  // V1 and Range share the execution lanes but never a bank switch.
  // Only a drained V1 slice may reuse those lanes. Keep busy asserted and
  // report exactly one completion, even for an eight-register instruction.
  wire next_vrf = executing && !range_q && (&drained) && (rest != 0);
  assign done_o = !next_vrf && executing && !prefetch && (&drained);

  typedef enum logic [1:0] {Gather, Source, Store} owner_e;

  function automatic logic [4:0] clip_vl(input logic [15:0] n, input logic wide);
    return n > (wide ? 16'd8 : 16'd16) ? (wide ? 5'd8 : 5'd16) : n[4:0];
  endfunction
`ifndef SYNTHESIS
  always @(posedge clk_i) if (rst_ni && next_vrf) begin
    assert (!advance && !done_o && !(|re_o) && !(|req_valid_o));
    assert (left_q > {11'b0,vl_q} && vl_q == (wide_q ? 5'd8 : 5'd16));
  end
`endif
  assign fp64_o  = wide_q;
  assign alpha_o = alpha_q;

  // Capture an architectural snapshot, not a snoop of a particular preceding
  // instruction. A reused source or a source produced by another unit is valid.
  // One 256-bit word holds eight indices or eight FP32/four FP64 coefficients.
  for (genvar s = 0; s < 2; s++) begin : gen_sources
    wire second_word = vl_q > ((s == 1 && wide_q) ? 5'd4 : 5'd8);
    assign re_o[s] = active_q && !range_q && (words_q[s] < (second_word ? 2'd2 : 2'd1));
    assign raddr_o[s] = src_q[s] + vrf_addr_t'(words_q[s][0]);
  end

  // Range length still comes from rs2. V1 uses architectural VL, and
  // the same clip function limits each slice to 16 floats or 8 doubles.
  wire [15:0] command_vl = range_i ? dest_count_i[15:0] : {8'b0,vl_i};
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_q <= 1'b0;
      range_q  <= 1'b0;
      left_q   <= '0;
      wide_q   <= 1'b0;
      vl_q     <= '0;
      base_q   <= '0;
      alpha_q  <= '0;
      src_q    <= '0;
      words_q  <= '0;
    end else if (start_i) begin
      active_q <= 1'b1;
      wide_q   <= fp64_i;
      range_q  <= range_i;
      left_q   <= command_vl;
      vl_q     <= clip_vl(command_vl, fp64_i);
      base_q   <= range_i ? {15'd8, dest_count_i[30:16], 2'b0} : base_i;
      alpha_q  <= alpha_i;
      src_q[0] <= {index_reg_i,1'b0};
      src_q[1] <= {coeff_reg_i,1'b0};
      words_q  <= '0;
    end else begin
      if (done_o) active_q <= 1'b0;
      if (next_vrf) begin
        // Consume the next VRF words into bank zero only. FP64 uses
        // one u32-index word per slice, alternating register halves.
        src_q[0] <= src_q[0] + (wide_q ? 6'd1 : 6'd2);
        src_q[1] <= src_q[1] + 6'd2;
        words_q  <= '0;
      end
      if (advance || next_vrf) begin
        left_q <= rest;
        vl_q <= clip_vl(rest, wide_q);
      end
      for (int s = 0; s < 2; s++)
        if (re_o[s] && rvalid_i[s])
          words_q[s] <= words_q[s] + 1'b1;
    end
  end

  req_t [3:0] load_req;
  logic [3:0] load_valid, load_ready, load_pending, load_rsp;
  // The loader owns the current VL only during the initial fill.
  // A partial last batch must not cause an out-of-range speculative read.
  wire [4:0] fill_vl = loading ? vl_q : clip_vl(rest, wide_q);
  spatz_gmacs_range #(.req_t(req_t), .rsp_t(rsp_t)) i_range (
    .clk_i, .rst_ni, .start_i, .range_i, .advance_i(advance), .prefetch_i(prefetch),
    .sources_i(base_i), .wide_i(wide_q), .vl_i(fill_vl),
    .vr_write_i(re_o & rvalid_i), .vr_word_i({words_q[1][0],words_q[0][0]}),
    .vr_data_i(rdata_i), .data_o(src_data_q), .loading_o(loading),
    .req_o(load_req), .valid_o(load_valid), .ready_i(load_ready),
    .filled_o(filled), .pending_o(load_pending),
    .rsp_i, .rsp_valid_i(load_rsp)
  );

  for (genvar p = 0; p < 4; p++) begin : gen_lane
    // issued_q is relative to this Li/Lx bank. All other cursors run
    // monotonically modulo 16 across swaps, with at most eight live
    // entries per lane. The extra bit distinguishes full from empty.
    logic [2:0] issued_q;
    logic [3:0] rd_q, rx_q, mac_q, prod_q, wr_q, ack_q;
    logic [7:0][63:0] b_q, skid_q, scatter_q;
    logic [7:0] live_q;
    wire [4:0] k = {issued_q, p[1:0]};
    wire idx_word = issued_q[1];
    wire val_word = wide_q ? issued_q[0] : issued_q[1];
    wire have_inputs = range_q || ((words_q[0] > {1'b0,idx_word}) &&
                       (words_q[1] > {1'b0,val_word}));
    wire [31:0] index = src_data_q[0][idx_word][32*k[2:0] +: 32];
    wire [63:0] coeff = wide_q ? src_data_q[1][val_word][64*p +: 64] :
                          {32'hffff_ffff, src_data_q[1][val_word][32*k[2:0] +: 32]};

    // Fuse vsll.vi and indexed address generation. RV32 wraps the byte
    // offset before addition. TCDM takes the local low bits at its port.
    wire [31:0] offset = wide_q ? (index << 3) : (index << 2);
    wire [31:0] gather_addr = base_q + offset;
    wire reads_done = k >= vl_q;
    assign issued[p] = reads_done;

    // All older addresses are known before the bank swap. Compare the
    // physical TCDM word including the FP32 half select across all lanes.
    // The mask includes even a Gather still waiting for its MAC result.
    // A hit retries only after the ACK has cleared the owning slot.
    logic raw_hazard;
    always_comb begin
      raw_hazard = 1'b0;
      for (int lane = 0; lane < 4; lane++)
        for (int slot = 0; slot < 8; slot++)
          if (older_q[lane][slot] &&
              addr_q[lane][slot][16:2] == gather_addr[16:2])
            raw_hazard = 1'b1;
    end

    // Bounded priority: send this bank's Gather reads, then the next
    // Li/Lx reads, then drain results in MAC order. A RAW stall must
    // leave the port available to older stores to guarantee progress.
    // Only a stalled store can be overtaken (by a swap or a RAW release).
    // Lock that selection until grant. Reads hold their cursors on stalls.
    logic hold_store_q;
    wire gathering = executing && !reads_done && have_inputs &&
                     !raw_hazard && !hold_store_q;
    wire use_load = loading || (prefetch && reads_done && load_valid[p] &&
                                !hold_store_q);
    wire scattering = executing && !gathering && !use_load &&
                      (reads_done || older_q[p][wr_q[2:0]] || hold_store_q) &&
                      (wr_q != prod_q);
    assign load_ready[p] = use_load && req_ready_i[p];
    wire [31:0] addr = scattering ? addr_q[p][wr_q[2:0]] : gather_addr;
    wire [63:0] value = scatter_q[wr_q[2:0]];

    always_comb begin
      req_o[p]       = '0;
      req_o[p].addr  = addr;
      req_o[p].amo   = reqrsp_pkg::AMONone;
      req_o[p].write = scattering;
      req_o[p].strb  = wide_q ? 8'hff : (addr[2] ? 8'hf0 : 8'h0f);
      req_o[p].data  = scattering ? (wide_q ? value : {2{value[31:0]}}) : '0;
      if (use_load) req_o[p] = load_req[p];
    end
    assign req_valid_o[p] = use_load ? load_valid[p] : (gathering || scattering);
    wire send_rd = gathering && req_ready_i[p];
    wire send_wr = scattering && req_ready_i[p];
    // Per-port TCDM returns in grant order. Store ACKs can now be
    // interleaved with reads from a different batch. Record the owner
    // on acceptance, never infer it from the current issue phase.
    // At most eight X transactions plus six loader beats are outstanding.
    owner_e tags [16];
    logic [3:0] push_q, pop_q;
    wire push = req_valid_o[p] && req_ready_i[p];
    wire pop = active_q && rsp_valid_i[p] && (push_q != pop_q);
    wire got_rd = pop && tags[pop_q] == Gather;
    wire got_wr = pop && tags[pop_q] == Store;
    assign load_rsp[p] = pop && tags[pop_q] == Source;
    always_ff @(posedge clk_i) begin
      if (push) tags[push_q] <= use_load ? Source : (scattering ? Store : Gather);
    end

    // Bypass 1: a fresh Gather response may enter FPnew in the same cycle.
    // An older buffered element wins. TCDM cannot be backpressured, so retain
    // every return in its own slot even if consumed via the fall-through path.
    wire [63:0] raw = rsp_i[p].data;
    wire [31:0] half_word = addr_q[p][rx_q[2:0]][2] ? raw[63:32] : raw[31:0];
    wire [63:0] boxed = wide_q ? raw : {32'hffff_ffff, half_word};
    assign mac_valid_o[p] = executing && ((mac_q != rx_q) || got_rd);
    assign x_o[p] = (mac_q != rx_q) ? skid_q[mac_q[2:0]] : boxed;
    assign coeff_o[p] = b_q[mac_q[2:0]];
    wire fire = mac_valid_o[p] && mac_ready_i[p];

    // Bypass 2: direct FPnew -> Scatter FIFO. Addresses and coefficients
    // follow the accepted request order, never a predicted return cycle.
    always_ff @(posedge clk_i) begin
      if (send_rd) begin
        addr_q[p][rd_q[2:0]] <= gather_addr;
        b_q[rd_q[2:0]]    <= coeff;
      end
      if (got_rd) skid_q[rx_q[2:0]] <= boxed;
      if (executing && result_valid_i[p]) scatter_q[prod_q[2:0]] <= result_i[p];
    end

    // live_q is allocated at Gather grant and held through Scatter ACK.
    // At a swap no new Gather can be granted. Snapshot only the surviving
    // entries, excluding a possible last response on the same edge.
    wire [7:0] freed = got_wr ? (8'b1 << ack_q[2:0]) : '0;
    wire [7:0] alloc = send_rd ? (8'b1 << rd_q[2:0]) : '0;
    wire [7:0] survivors = live_q & ~freed;
    assign older_clear[p] = !(|(older_q[p] & ~freed));
    assign drained[p] = reads_done && !(|live_q);

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        issued_q <= '0; rd_q <= '0; rx_q <= '0; mac_q <= '0;
        prod_q <= '0; wr_q <= '0; ack_q <= '0;
        live_q <= '0; older_q[p] <= '0; hold_store_q <= 1'b0;
        push_q <= '0; pop_q <= '0;
      end else if (start_i || next_vrf) begin
        issued_q <= '0; rd_q <= '0; rx_q <= '0; mac_q <= '0;
        prod_q <= '0; wr_q <= '0; ack_q <= '0;
        live_q <= '0; older_q[p] <= '0; hold_store_q <= 1'b0;
        push_q <= '0; pop_q <= '0;
      end else if (active_q) begin
        if (push) push_q <= push_q + 1'b1;
        if (pop) pop_q <= pop_q + 1'b1;
        hold_store_q <= scattering && !req_ready_i[p];
        live_q <= survivors | alloc;
        older_q[p] <= advance ? survivors : (older_q[p] & ~freed);
        if (advance) issued_q <= '0;
        else if (send_rd) issued_q <= issued_q + 1'b1;
        if (send_rd) rd_q   <= rd_q + 1'b1;
        if (got_rd)  rx_q   <= rx_q + 1'b1;
        if (fire)    mac_q  <= mac_q + 1'b1;
        if (result_valid_i[p] && executing) prod_q <= prod_q + 1'b1;
        if (send_wr) wr_q   <= wr_q + 1'b1;
        if (got_wr)  ack_q  <= ack_q + 1'b1;
      end
    end

`ifndef SYNTHESIS
    always @(posedge clk_i) if (rst_ni && active_q) begin
      assert (!rsp_valid_i[p] || pop);
      assert (!push || (push_q + 4'd1 != pop_q));
      assert (!got_rd || rd_q != rx_q);
      assert (!got_wr || (wr_q != ack_q && live_q[ack_q[2:0]]));
      assert (!load_rsp[p] || load_pending[p]);
      assert (!result_valid_i[p] || (executing && prod_q != mac_q));
      assert (!send_rd || (!raw_hazard && !live_q[rd_q[2:0]]));
      assert ((older_q[p] & ~live_q) == '0);
      assert (!advance || (reads_done && filled && older_clear[p] && !send_rd));
      assert (!done_o || (push_q == pop_q && rd_q == ack_q));
    end
`endif
  end
endmodule
