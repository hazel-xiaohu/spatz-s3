module timing_monitor(input logic clk,rst,stall,exc,input logic [31:0] opa,hart,pc,insn,input logic [63:0] count);
  integer fd,vals;
  initial vals=$fopen($sformatf("vals_%m.txt"),"w");
  integer tick;
  always @(posedge clk) begin
    if (rst) begin
      if(fd==0)fd=$fopen($sformatf("h%0d.ticks",hart),"w");
      tick<=0;
    end else begin
      tick<=tick+1;
      if(!stall && insn==32'h00038013) $fwrite(vals,"%08x %08x\n",pc,opa);
      if(!stall && fd!=0) $fwrite(fd,"%0d %08x %08x %0d %0d\n",count,pc,insn,exc,tick);
    end
  end
endmodule
bind snitch timing_monitor i_timing(.opa(opa),.clk(clk_i),.rst(rst_i),.stall(stall),.exc(exception),.hart(hart_id_i),.pc(pc_q),.insn(inst_data_i),.count(instret_q));
