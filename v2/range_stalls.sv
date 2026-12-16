// SPDX-License-Identifier: Apache-2.0
// Standalone timing test only. Never include these package stubs in S3.
// The full cluster tests check FP arithmetic and use the real S3 packages.
package spatz_pkg;
  typedef logic [5:0] vrf_addr_t;
  typedef logic [255:0] vrf_data_t;
endpackage
package reqrsp_pkg;
  localparam logic AMONone = 0;
endpackage

module range_stalls;
  typedef struct packed {
    logic [31:0] addr;
    logic amo, write;
    logic [7:0] strb;
    logic [63:0] data;
  } request_t;
  typedef struct packed {logic [63:0] data;} response_t;
  logic clk = 0, rst_n = 0, start = 0, busy, done;
  logic [1:0] re;
  request_t [3:0] req, saved;
  response_t [3:0] rsp;
  logic [3:0] valid, ready, response, mac, accept, result;
  logic [3:0][63:0] x, coeff, payload;
  // Run both a single-credit memory and a pipelined in-order memory.
  // The latter can have X reads and prefetch reads outstanding together.
  bit queued;
  logic [3:0] mixed;
  initial queued = $test$plusargs("queued");
  logic [3:0][5:0] writes;
  int tick = 0;
  logic [3:0] overlap, blocked;
  request_t [3:0] held;
  wire [7:0] acked = 8'(writes[0]) + 8'(writes[1]) + 8'(writes[2]) + 8'(writes[3]);
  // Independent timing oracle for the three full 16-element boundaries.
  // Count actual memory responses, not DUT counters or write grants.
  logic [3:0] store_rsp;
  wire [7:0] ack_after = acked + 8'(store_rsp[0]) + 8'(store_rsp[1]) +
                                8'(store_rsp[2]) + 8'(store_rsp[3]);
  wire boundary = ack_after != acked &&
                  (ack_after == 16 || ack_after == 32 || ack_after == 48);
  bit check_gather;
  int switches = 0;
  always @(posedge clk) begin
    if (rst_n) begin
      // A full batch issues input reads before writes on every port.
      // All its prefetched inputs have therefore returned by the last ACK.
      assert (dut.advance == boundary);
      if (boundary) begin
        assert (dut.filled && !done);
        switches <= switches + 1;
      end
      // Check the proposal even when the next memory grant is delayed.
      if (check_gather) begin
        assert (valid[0] && !req[0].write);
        assert (req[0].addr == 32'h0010_0400 + 4 * 32'(acked));
      end
    end
    check_gather <= rst_n && boundary;
  end
  always #1 clk = !clk;
  initial begin
    repeat (4) @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    start = 1;
    @(negedge clk);
    start = 0;
    wait (done);
    assert (acked == 51 && |overlap && switches == 3);
    if (queued) assert (|mixed);
    @(negedge clk);
    @(negedge clk);
    assert (!busy);
    $display("PASS: 51 elements, Li/Lx prefetch, delayed stores, Gather one cycle after ACK, queued=%b", queued);
    $finish;
  end

  // Li at +0, Lx at +512, X at +1024. Three full batches and a tail of 3.
  spatz_gmacs_v1 #(.req_t(request_t), .rsp_t(response_t)) dut (
    .clk_i(clk), .rst_ni(rst_n), .start_i(start), .range_i(1'b1),
    .base_i(32'h0080_0000), .dest_count_i(32'h0100_0033),
    .alpha_i('0), .fp64_i(1'b0), .vl_i('0), .index_reg_i('0), .coeff_reg_i('0),
    .busy_o(busy), .done_o(done), .fp64_o(), .alpha_o(),
    .raddr_o(), .re_o(re), .rdata_i('0), .rvalid_i('0),
    .req_o(req), .req_valid_o(valid), .req_ready_i(ready),
    .rsp_i(rsp), .rsp_valid_i(response),
    .coeff_o(coeff), .x_o(x), .mac_valid_o(mac), .mac_ready_i(accept),
    .result_valid_i(result), .result_i(payload)
  );

  always @(posedge clk) begin
    tick <= tick + 1;
    assert (tick < 1000 && re == 0);
    if (busy && acked < 51) assert (!done);
  end
  for (genvar p = 0; p < 4; p++) begin : mem
    wire [31:0] offset = req[p].addr - 32'h0010_0000;
    request_t fifo [16];
    int due [16];
    int unsigned sent, recv, next_mac, next_write;
    wire [31:0] index = {25'b0, saved[p].addr[8:3], 1'b0};
    wire [31:0] low = index + (saved[p].addr < 32'h0010_0200 ? 32'b0 :
                              saved[p].addr < 32'h0010_0400 ? 32'h3f80_0000 : 32'h4000_0000);
    assign saved[p] = fifo[recv % 16];
    assign ready[p] = sent - recv < (queued ? 16 : 1) && (tick + p) % 4 != 0;
    assign store_rsp[p] = response[p] && saved[p].write;
    assign response[p] = sent != recv && tick >= due[recv % 16];
    assign rsp[p].data = {low + 32'd1, low};
    assign accept[p] = (tick + p) % 5 == 1;
    always_ff @(posedge clk) begin
      if (!rst_n) begin
        sent <= 0;
        recv <= 0;
        mixed[p] <= 0;
        next_mac <= p;
        next_write <= p;
        writes[p] <= '0;
        blocked[p] <= 0;
        overlap[p] <= 0;
        result[p] <= 0;
      end else begin
        // Independently stall each port. Delay the last lane's write
        // responses for 17 cycles to separate final grant from final ACK.
        if (valid[p] && ready[p]) begin
          fifo[sent % 16] <= req[p];
          due[sent % 16] <= tick + ((req[p].write && p == 3) ? 17 :
                                    (queued ? 9 : 2) + (tick + p) % 5);
          sent <= sent + 1;
          if (sent != recv && offset < 1024 && !saved[p].write &&
              saved[p].addr >= 32'h0010_0400) mixed[p] <= 1;
          if (req[p].write) begin
            assert (offset == 1024 + 4 * next_write);
            assert (req[p].data[31:0] == 32'h4000_0000 + next_write);
            next_write <= next_write + 4;
          end
        end
        if (response[p]) recv <= recv + 1;
        if (response[p] && saved[p].write) writes[p] <= writes[p] + 1'b1;
        // Deliberately hold back the last store. Input reads *must*
        // overlap, but even proposing a next-batch X read is illegal.
        if (blocked[p]) assert (valid[p] && req[p] == held[p]);
        blocked[p] <= valid[p] && !ready[p];
        held[p] <= req[p];
        if (valid[p] && ready[p] && offset < 1024 && offset[8:0] >= 64 &&
            acked < 16) overlap[p] <= 1;
        // Only input addresses can be one batch ahead. Check each
        // batch boundary including bank reuse and the final short batch.
        if (valid[p] && offset >= 1024) begin
          assert (offset < 1024 + 4 * 51);
          assert ((offset - 1024) / 64 == 32'(acked) / 16);
        end
        if (valid[p] && offset < 1024)
          assert (32'(offset[8:0]) / 64 <= 32'(acked) / 16 + 1);
        // One-cycle mock MAC with input backpressure, checking alignment.
        result[p] <= mac[p] && accept[p];
        if (mac[p] && accept[p]) begin
          assert (x[p][31:0] == 32'h4000_0000 + next_mac);
          assert (coeff[p][31:0] == 32'h3f80_0000 + next_mac);
          next_mac <= next_mac + 4;
          payload[p] <= x[p];
        end
      end
    end
  end
endmodule
