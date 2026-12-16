// Differential check of the two VSLDU blocks. The VRF memory model is read-only,
// with independent random grants. Compare all outputs, even while stalled.
module lockstep;
  import spatz_pkg::*;
  import rvv_pkg::*;
  logic clk, rst_n, issue, rd_grant, wr_grant;
  spatz_req_t cmd;
  vrf_data_t mem[1<<$bits(vrf_addr_t)];
  typedef struct packed {
    logic ready, done, we, re;
    vsldu_rsp_t rsp;
    vrf_addr_t wa, ra;
    vrf_data_t wd;
    vrf_be_t be;
    spatz_id_t [1:0] ids;
  } observed_t;
  observed_t a,b;
  localparam int N = 12000;
  int sent, retired, ticks, read_stalls, write_stalls, writes, queue_stalls, compress;
  int widths[4];
  logic [31:0] offsets;
  logic [4:0] kind_seen;
  int kind, ew, amount, vl;
  logic have;
  always #5 clk = ~clk;
  ref_vsldu reference (
    .clk_i(clk), .rst_ni(rst_n), .spatz_req_i(cmd), .spatz_req_valid_i(issue),
    .spatz_req_ready_o(a.ready), .vsldu_rsp_valid_o(a.done), .vsldu_rsp_o(a.rsp),
    .vrf_waddr_o(a.wa), .vrf_wdata_o(a.wd), .vrf_we_o(a.we), .vrf_wbe_o(a.be),
    .vrf_wvalid_i(a.we && wr_grant), .vrf_id_o(a.ids), .vrf_raddr_o(a.ra),
    .vrf_re_o(a.re), .vrf_rdata_i(mem[a.ra]), .vrf_rvalid_i(a.re && rd_grant)
  );
  spatz_vsldu candidate (
    .clk_i(clk), .rst_ni(rst_n), .spatz_req_i(cmd), .spatz_req_valid_i(issue),
    .spatz_req_ready_o(b.ready), .vsldu_rsp_valid_o(b.done), .vsldu_rsp_o(b.rsp),
    .vrf_waddr_o(b.wa), .vrf_wdata_o(b.wd), .vrf_we_o(b.we), .vrf_wbe_o(b.be),
    .vrf_wvalid_i(b.we && wr_grant), .vrf_id_o(b.ids), .vrf_raddr_o(b.ra),
    .vrf_re_o(b.re), .vrf_rdata_i(mem[b.ra]), .vrf_rvalid_i(b.re && rd_grant)
  );
  initial begin
    clk=0; rst_n=0; cmd='0; issue=0; have=0;
    rd_grant=0; wr_grant=0;
    foreach (mem[i])
      for (int j=0;j<VRFWordWidth;j+=32)
        mem[i][j+:32]=$urandom;
    mem[2]='0;
    mem[4]='1;
    repeat(4) @(negedge clk);
    rst_n=1;
    while (retired<N && ticks<2000000) begin
      if (!have && sent<N && sent-retired<3) begin
        cmd='0;
        cmd.ex_unit=SLD;
        cmd.id=spatz_id_t'(sent);
        kind=$urandom_range(4);
        ew=$urandom_range(3);
        widths[ew]++;
        kind_seen[kind]=1;
        vl=$urandom_range(128>>ew,1);
        amount=$urandom_range(vl-1);
        cmd.op=kind==0 ? VCOMPRESS : (kind==1 || kind==3) ? VSLIDEUP : VSLIDEDOWN;
        cmd.vtype.vsew=vew_e'(ew);
        cmd.vl=vlen_t'(vl);
        cmd.vs2=8; cmd.use_vs2=1; cmd.vd=16; cmd.use_vd=1;
        cmd.op_sld.insert=kind>=3;
        cmd.rs1=kind>=3 ? {$urandom,$urandom} : amount;
        cmd.op_sld.vm=(kind==0) || ($urandom_range(1)!=0);
        if (kind==0) begin
          cmd.vs1=$urandom_range(7,1);
          cmd.use_vs1=1;
          compress++;
        end
        if (kind==1 || kind==2) offsets[(amount<<ew)%32]=1;
        have=1;
      end
      issue=have;
      rd_grant=$urandom_range(99)<61;
      wr_grant=$urandom_range(99)<49;
      @(posedge clk);
      if (a!==b) $fatal(1,"output mismatch tick %d sent %d retired %d",ticks,sent,retired);
      if (a.done) begin
        if (a.rsp.id!=spatz_id_t'(retired)) $fatal(1,"response ordering");
        retired++;
      end
      if (a.ready && issue) begin sent++; have=0; end
      if (a.re && !rd_grant) read_stalls++;
      if (a.we && !wr_grant) write_stalls++;
      if (a.we && wr_grant) writes++;
      if (!a.ready && issue) queue_stalls++;
      ticks++;
      @(negedge clk);
    end
    $display("ticks=%0d accepted=%0d retired=%0d vcompress=%0d writes=%0d read_stalls=%0d write_stalls=%0d queue_stalls=%0d offsets=%h kinds=%h",ticks,sent,retired,compress,writes,read_stalls,write_stalls,queue_stalls,offsets,kind_seen);
    foreach(widths[i]) if(widths[i]==0) $fatal(1,"width missing");
    if(retired!=N || sent!=N || !(&offsets) || !(&kind_seen) || !read_stalls || !write_stalls || !queue_stalls) $fatal(1,"coverage");
    $display("PASS lockstep");
    $finish;
  end
endmodule
