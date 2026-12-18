// SPDX-License-Identifier: Apache-2.0
// GMACS.V1: one unmasked RVV group, four shared TCDM ports and four FPnew lanes.
// S3 contract: VLEN=512, ELEN=64, LMUL=1/2/4/8, 32-bit unsigned element indices.
// For every active k: X[Li[k]] = fma(-alpha, Lx[k], X[Li[k]]).
// The caller supplies distinct in-range indices within one VL. Internal slices
// are ordered by the final store acknowledgments, even for the same address.
module spatz_gmacs_v1
  import spatz_pkg::*;
  #(parameter type req_t = logic, parameter type rsp_t = logic) (
    input  logic clk_i, rst_ni,
    input  logic start_i, fp64_i,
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
    // dimensioned for one internal slice, so FPnew output never needs to stall.
    output logic [3:0][63:0] coeff_o, x_o,
    output logic [3:0] mac_valid_o,
    input  logic [3:0] mac_ready_i, result_valid_i,
    input  logic [3:0][63:0] result_i
  );

  logic active_q, wide_q;
  logic [4:0] vl_q;
  logic [31:0] base_q;
  logic [63:0] alpha_q;
  // Address of the first 256-bit VRF word of each current slice.
  // The Li and Lx streams advance independently for double precision.
  vrf_addr_t [1:0] src_q;
  logic [7:0] left_q;
  function automatic logic [4:0] slice_vl(input logic [7:0] n, input logic wide);
    return n > (wide ? 8'd8 : 8'd16) ? (wide ? 5'd8 : 5'd16) : n[4:0];
  endfunction
  logic [1:0][1:0] words_q;
  logic [1:0][1:0][255:0] src_data_q;
  logic [3:0] drained;

  assign busy_o  = active_q;
  // No prefetch or overlap. Reuse the four slots per lane only once
  // every Scatter response of this slice has been observed. One busy
  // reservation and one completion cover the entire LMUL group.
  wire [7:0] rest = left_q - {3'b0,vl_q};
  wire boundary = active_q && (&drained);
  wire advance = boundary && (rest != 0);
  assign done_o  = boundary && (rest == 0);
  assign fp64_o  = wide_q;
  assign alpha_o = alpha_q;

  // Capture an architectural snapshot, not a snoop of a particular preceding
  // instruction. A reused source or a source produced by another unit is valid.
  // One 256-bit word holds eight indices or eight FP32/four FP64 coefficients.
  for (genvar s = 0; s < 2; s++) begin : gen_sources
    wire second_word = vl_q > ((s == 1 && wide_q) ? 5'd4 : 5'd8);
    assign re_o[s] = active_q && (words_q[s] < (second_word ? 2'd2 : 2'd1));
    assign raddr_o[s] = src_q[s] + vrf_addr_t'(words_q[s][0]);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_q <= 1'b0;
      wide_q   <= 1'b0;
      vl_q     <= '0;
      left_q   <= '0;
      base_q   <= '0;
      alpha_q  <= '0;
      src_q    <= '0;
      words_q  <= '0;
    end else if (start_i) begin
      active_q <= 1'b1;
      wide_q   <= fp64_i;
      vl_q     <= slice_vl(vl_i, fp64_i);
      left_q   <= vl_i;
      base_q   <= base_i;
      alpha_q  <= alpha_i;
      src_q[0] <= {index_reg_i,1'b0};
      src_q[1] <= {coeff_reg_i,1'b0};
      words_q  <= '0;
    end else if (advance) begin
      // Every non-final slice spans a full Lx register. Eight u32
      // indices for e64 span only ONE 256-bit word (even or odd).
      src_q[0] <= src_q[0] + (wide_q ? 6'd1 : 6'd2);
      src_q[1] <= src_q[1] + 6'd2;
      words_q  <= '0;
      left_q   <= rest;
      vl_q     <= slice_vl(rest, wide_q);
    end else begin
      if (done_o) active_q <= 1'b0;
      for (int s = 0; s < 2; s++)
        if (re_o[s] && rvalid_i[s])
          words_q[s] <= words_q[s] + 1'b1;
    end
  end

  // The counters are also validity bits. Payloads need no reset and are never
  // consumed until the relevant word has actually been granted.
  always_ff @(posedge clk_i) begin
    for (int s = 0; s < 2; s++)
      if (re_o[s] && rvalid_i[s])
        src_data_q[s][words_q[s][0]] <= rdata_i[s];
  end

  for (genvar p = 0; p < 4; p++) begin : gen_lane
    // Element k = 4*row + p. The maximum slice VL is 16, hence four entries
    // per lane. All cursors count completed handshakes and can reach four.
    logic [2:0] rd_q, rx_q, mac_q, prod_q, wr_q, ack_q;
    logic [3:0][31:0] addr_q;
    logic [3:0][63:0] b_q, skid_q, scatter_q;
    wire [4:0] k = {rd_q, p[1:0]};
    wire idx_word = rd_q[1];
    wire val_word = wide_q ? rd_q[0] : rd_q[1];
    wire have_inputs = (words_q[0] > {1'b0,idx_word}) &&
                       (words_q[1] > {1'b0,val_word});
    wire [31:0] index = src_data_q[0][idx_word][32*k[2:0] +: 32];
    wire [63:0] coeff = wide_q ? src_data_q[1][val_word][64*p +: 64] :
                          {32'hffff_ffff, src_data_q[1][val_word][32*k[2:0] +: 32]};

    // Fuse vsll.vi and indexed address generation. RV32 wraps the byte
    // offset before addition. TCDM takes the local low bits at its port.
    wire [31:0] offset = wide_q ? (index << 3) : (index << 2);
    wire [31:0] gather_addr = base_q + offset;
    wire reads_done = k >= vl_q;
    wire gathering = active_q && !reads_done && have_inputs;
    wire scattering = active_q && reads_done && (wr_q < prod_q);
    wire [31:0] addr = scattering ? addr_q[wr_q[1:0]] : gather_addr;
    wire [63:0] value = scatter_q[wr_q[1:0]];

    // A blocked request stays selected with the same payload until accepted.
    // Reads always precede writes on a port, so no response tag RAM is needed.
    always_comb begin
      req_o[p]       = '0;
      req_o[p].addr  = addr;
      req_o[p].amo   = reqrsp_pkg::AMONone;
      req_o[p].write = scattering;
      req_o[p].strb  = wide_q ? 8'hff : (addr[2] ? 8'hf0 : 8'h0f);
      req_o[p].data  = scattering ? (wide_q ? value : {2{value[31:0]}}) : '0;
    end
    assign req_valid_o[p] = gathering || scattering;
    wire send_rd = gathering && req_ready_i[p];
    wire send_wr = scattering && req_ready_i[p];
    wire got_rd  = active_q && rsp_valid_i[p] && (rx_q < rd_q);
    wire got_wr  = active_q && rsp_valid_i[p] && (rx_q == rd_q) && (ack_q < wr_q);

    // Bypass 1: a fresh Gather response may enter FPnew in the same cycle.
    // An older buffered element wins. TCDM cannot be backpressured, so retain
    // every return in its own slot even if consumed via the fall-through path.
    wire [63:0] raw = rsp_i[p].data;
    wire [31:0] half_word = addr_q[rx_q[1:0]][2] ? raw[63:32] : raw[31:0];
    wire [63:0] boxed = wide_q ? raw : {32'hffff_ffff, half_word};
    assign mac_valid_o[p] = active_q && ((mac_q < rx_q) || got_rd);
    assign x_o[p] = (mac_q < rx_q) ? skid_q[mac_q[1:0]] : boxed;
    assign coeff_o[p] = b_q[mac_q[1:0]];
    wire fire = mac_valid_o[p] && mac_ready_i[p];

    // Bypass 2: direct FPnew -> Scatter FIFO. Addresses and coefficients
    // follow the accepted request order, never a predicted return cycle.
    always_ff @(posedge clk_i) begin
      if (send_rd) begin
        addr_q[rd_q[1:0]] <= gather_addr;
        b_q[rd_q[1:0]]    <= coeff;
      end
      if (got_rd) skid_q[rx_q[1:0]] <= boxed;
      if (active_q && result_valid_i[p]) scatter_q[prod_q[1:0]] <= result_i[p];
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        rd_q <= '0; rx_q <= '0; mac_q <= '0;
        prod_q <= '0; wr_q <= '0; ack_q <= '0;
      end else if (start_i || advance) begin
        rd_q <= '0; rx_q <= '0; mac_q <= '0;
        prod_q <= '0; wr_q <= '0; ack_q <= '0;
      end else if (active_q) begin
        if (send_rd) rd_q   <= rd_q + 1'b1;
        if (got_rd)  rx_q   <= rx_q + 1'b1;
        if (fire)    mac_q  <= mac_q + 1'b1;
        if (result_valid_i[p]) prod_q <= prod_q + 1'b1;
        if (send_wr) wr_q   <= wr_q + 1'b1;
        if (got_wr)  ack_q  <= ack_q + 1'b1;
      end
    end
    // No early completion on the final grant. Wait for every store response.
    assign drained[p] = reads_done && (ack_q == rd_q);

`ifndef SYNTHESIS
    always @(posedge clk_i) if (rst_ni && active_q) begin
      assert (vl_q != 0 && vl_q == slice_vl(left_q,wide_q));
      assert (!advance || (!done_o && !req_valid_o[p] && ack_q == rd_q));
      assert (ack_q <= wr_q && wr_q <= prod_q && prod_q <= mac_q &&
              mac_q <= rx_q && rx_q <= rd_q && rd_q <= 4);
      assert (!rsp_valid_i[p] || got_rd || got_wr);
      assert (!result_valid_i[p] || prod_q < mac_q);
    end
`endif
  end
endmodule
