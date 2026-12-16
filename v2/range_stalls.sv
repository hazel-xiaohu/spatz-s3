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
  logic [3:0][4:0] delay_q;
  logic [3:0][5:0] writes;
  int tick = 0;
  wire [7:0] acked = 8'(writes[0]) + 8'(writes[1]) + 8'(writes[2]) + 8'(writes[3]);
  always #1 clk = !clk;
  initial begin
    repeat (4) @(negedge clk);
    rst_n = 1;
    @(negedge clk);
    start = 1;
    @(negedge clk);
    start = 0;
    wait (done);
    assert (acked == 19);
    @(negedge clk);
    @(negedge clk);
    assert (!busy);
    $display("PASS: 19 elements, delayed stores, no early advance");
    $finish;
  end

  // Li at +0, Lx at +512, X at +1024. One full batch and a tail of 3.
  spatz_gmacs_v1 #(.req_t(request_t), .rsp_t(response_t)) dut (
    .clk_i(clk), .rst_ni(rst_n), .start_i(start), .range_i(1'b1),
    .base_i(32'h0080_0000), .dest_count_i(32'h0100_0013),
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
    if (busy && acked < 19) assert (!done);
  end
  for (genvar p = 0; p < 4; p++) begin : mem
    wire [31:0] offset = req[p].addr - 32'h0010_0000;
    wire [31:0] index = {23'b0,saved[p].addr[8:0]} >> 2;
    assign ready[p] = delay_q[p] == 0 && (tick + p) % 4 != 0;
    assign response[p] = delay_q[p] == 1;
    assign rsp[p].data = saved[p].addr < 32'h0010_0200 ?
                          {index+32'd1, index} : 64'h3f800000_3f800000;
    assign accept[p] = (tick + p) % 5 == 1;
    always_ff @(posedge clk) begin
      if (!rst_n) begin
        delay_q[p] <= '0;
        writes[p] <= '0;
        result[p] <= 0;
      end else begin
        // Independently stall each port. Delay the last lane's write
        // responses for 17 cycles to separate final grant from final ACK.
        if (valid[p] && ready[p]) begin
          saved[p] <= req[p];
          delay_q[p] <= req[p].write && p == 3 ? 5'd17 : 5'(2 + (tick + p) % 5);
        end else if (delay_q[p] != 0) delay_q[p] <= delay_q[p] - 1'b1;
        if (response[p] && saved[p].write) writes[p] <= writes[p] + 1'b1;
        // Check even a proposed request, not only a granted one.
        if (valid[p] && offset < 1024 && offset[8:0] >= 64)
          assert (acked == 16);
        // One-cycle mock MAC with input backpressure, checking alignment.
        result[p] <= mac[p] && accept[p];
        if (mac[p] && accept[p]) begin
          assert (x[p][31:0] == 32'h3f800000 && coeff[p][31:0] == 32'h3f800000);
          payload[p] <= x[p];
        end
      end
    end
  end
endmodule
