// Verification only. This monitor is not part of the synthesis inputs.
module pipe_checker #(
    parameter int NP=1, NW=1, AW=6, DW=256, BW=32,
    parameter type req_t=logic
) (
    input logic clk,rst_n,
    input logic [31:0] hart,
    input logic [NW-1:0] we,valid,
    input logic [NW-1:0][AW-1:0] addr,
    input logic [NW-1:0][BW-1:0] be,
    input logic [NW-1:0][DW-1:0] data,
    input logic [NP-1:0] req_v,req_r,
    input req_t [NP-1:0] req
);
    integer w,m,tick,limit;
    initial begin
        if (!$value$plusargs("max_tick=%d",limit)) limit=250000;
        if (DW!=8*BW) $fatal(1,"write geometry");
    end
    always @(posedge clk) begin
        if(!rst_n) tick<=0;
        else if(hart==1)begin
            tick<=tick+1;
            if(!w) w=$fopen("writes.log","w");
            if(!m) m=$fopen("requests.log","w");
            for(int i=0;i<NW;i++) if(we[i] && valid[i] && |be[i])begin
                logic [DW-1:0] mask;
                for(int j=0;j<BW;j++) mask[j*8+:8]={8{be[i][j]}};
                $fwrite(w,"%d %d %x %x %x\n",tick,i,addr[i],be[i],data[i]&mask);
            end
            for(int i=0;i<NP;i++) if(req_v[i] && req_r[i])begin
                logic [63:0] mask;
                for(int j=0;j<8;j++) mask[j*8+:8]={8{req[i].write && req[i].strb[j]}};
                $fwrite(m,"%d %d %x %x %x %x\n",tick,i,req[i].addr,req[i].write,req[i].strb,req[i].data&mask);
            end
            if(tick>=limit)begin
                $display("CHECK_LIMIT %0d",tick);
                $fflush();
                $finish;
            end
        end
    end
endmodule
bind spatz pipe_checker #(.NP(NrMemPorts),.NW(NrWritePorts),.AW($bits(vrf_addr_t)),.DW($bits(vrf_data_t)),.BW($bits(vrf_be_t)),.req_t(spatz_mem_req_t)) pipe_mon(
    .clk(clk_i),.rst_n(rst_ni),.hart(hart_id_i),
    .we(vrf_we),.valid(vrf_wvalid),.addr(vrf_waddr_buf),.be(vrf_wbe_buf),.data(vrf_wdata_buf),
    .req_v(spatz_mem_req_valid_o),.req_r(spatz_mem_req_ready_i),.req(spatz_mem_req_o)
);
