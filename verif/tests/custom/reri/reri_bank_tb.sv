// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
module reri_bank_tb;
  timeunit 1ns;
  timeprecision 1ns;

  logic clk = 0;
  logic rst_n = 0;
  logic irq;
  ariane_pkg::ras_event_t ras_event;
  ariane_axi_soc::req_slv_t req;
  ariane_axi_soc::resp_slv_t rsp;
  logic [63:0] value;
  always #5 clk = ~clk;

  cva6_reri #(
      .axi_req_t(ariane_axi_soc::req_slv_t),
      .axi_rsp_t(ariane_axi_soc::resp_slv_t)
  ) dut (
      .clk_i(clk),
      .rst_ni(rst_n),
      .event_i(ras_event),
      .axi_req_i(req),
      .axi_rsp_o(rsp),
      .irq_o(irq)
  );

  task automatic write_reg(
      logic [11:0] addr, logic [2:0] size, logic [63:0] data,
      logic [7:0] strb, logic concurrent_event = 0
  );
    req.aw_valid = 1;
    req.aw.addr = 64'(addr);
    req.aw.size = size;
    req.aw.id = 1;
    do @(posedge clk); while (!rsp.aw_ready);
    @(negedge clk);
    req.aw_valid = 0;
    req.w_valid = 1;
    req.w.last = 1;
    req.w.data = data;
    req.w.strb = strb;
    if (concurrent_event) ras_event = '{valid:1, notify:1, error_code:5, transaction_type:5, default:'0};
    do @(posedge clk); while (!rsp.w_ready);
    @(negedge clk);
    req.w_valid = 0;
    ras_event = '0;
    req.b_ready = 1;
    do @(posedge clk); while (!rsp.b_valid);
    assert (rsp.b.id == 1 && rsp.b.resp == axi_pkg::RESP_OKAY) else $fatal;
    @(negedge clk);
    req.b_ready = 0;
  endtask

  task automatic read_reg(
      logic [11:0] addr, logic [2:0] size, output logic [63:0] data
  );
    req.ar_valid = 1;
    req.ar.addr = 64'(addr);
    req.ar.size = size;
    req.ar.id = 2;
    do @(posedge clk); while (!rsp.ar_ready);
    @(negedge clk);
    req.ar_valid = 0;
    req.r_ready = 1;
    do @(posedge clk); while (!rsp.r_valid);
    assert (rsp.r.id == 2 && rsp.r.last && rsp.r.resp == axi_pkg::RESP_OKAY) else $fatal;
    data = rsp.r.data;
    @(negedge clk);
    req.r_ready = 0;
  endtask

  task automatic reject_atomic_burst;
    req.aw_valid = 1;
    req.aw.addr = 64'h40;
    req.aw.id = 3;
    req.aw.size = 3;
    req.aw.len = 1;
    req.aw.atop = axi_pkg::ATOP_ATOMICSWAP;
    do @(posedge clk); while (!rsp.aw_ready);
    @(negedge clk);
    req.aw = '0;
    req.aw_valid = 0;
    req.w_valid = 1;
    req.w.strb = '1;
    req.w.last = 0;
    do @(posedge clk); while (!rsp.w_ready);
    @(negedge clk);
    req.w.last = 1;
    do @(posedge clk); while (!rsp.w_ready);
    @(negedge clk);
    req.w_valid = 0;
    req.b_ready = 1;
    do @(posedge clk); while (!rsp.b_valid);
    assert (rsp.b.id == 3 && rsp.b.resp == axi_pkg::RESP_SLVERR) else $fatal;
    @(negedge clk);
    req.b_ready = 0;
    req.r_ready = 1;
    for (int beat = 0; beat < 2; beat++) begin
      do @(posedge clk); while (!rsp.r_valid);
      assert (rsp.r.id == 3 && rsp.r.resp == axi_pkg::RESP_SLVERR &&
              rsp.r.last == (beat == 1)) else $fatal;
      @(negedge clk);
    end
    req.r_ready = 0;
  endtask

  task automatic write_error(logic [63:0] addr);
    ras_event = '{valid:1, notify:1, addr_valid:1, address:addr, error_code:3,
                  transaction_type:5, default:'0};
    @(negedge clk);
    ras_event = '0;
  endtask

  initial begin
    req = '0;
    ras_event = '0;
    repeat (2) @(negedge clk);
    rst_n = 1;
    read_reg('h008, 3, value);
    assert (value == 64'h0100_0000_0001_0000) else $fatal;
    write_error(64'h1234_8877_6655);
    assert (!irq) else $fatal;
    read_reg('h010, 2, value);
    assert (value[31:0] == 3) else $fatal;
    write_reg('h040, 2, 'h81, 'h0f);
    assert (!irq) else $fatal;  // Changing enables does not notify an old record.
    write_error(64'hfedc);
    read_reg('h048, 3, value);
    assert (value == 64'h0300_1549) else $fatal;
    read_reg('h050, 2, value);
    assert (value[31:0] == 32'h8877_6655) else $fatal;
    read_reg('h054, 2, value);
    assert (value[63:32] == 32'h1234) else $fatal;
    write_reg('h04c, 2, '0, 'hf0);  // A valid record rejects status writes.
    write_reg('h044, 2, 64'h0001_0000_0000_0000, 'hf0); // SINV with RDIP clear.
    read_reg('h010, 2, value);
    assert (value == 3) else $fatal;
    write_reg('h044, 2, 64'h0003_0000_0000_0000, 'hf0, 1);
    assert (irq) else $fatal;
    read_reg('h048, 3, value);
    assert (value == 64'h0580_0509) else $fatal;
    read_reg('h050, 3, value);
    assert (value == 0) else $fatal;
    write_reg('h040, 3, 64'h0003_0000_0000_0081, 'hff);
    assert (!irq) else $fatal;
    write_reg('h040, 2, 'h80, 'h0f);  // Logging disabled, signaling configured.
    write_error(64'h1234);
    read_reg('h010, 2, value);
    assert (value == 1 && !irq) else $fatal;
    write_reg('h040, 2, 'h81, 'h0f);
    ras_event = '{valid:1, synchronous:1, addr_valid:1, addr_virtual:1, address:64'h8000,
                  error_code:3, transaction_type:4, default:'0};
    @(negedge clk);
    ras_event = '0;
    assert (!irq) else $fatal;
    read_reg('h048, 3, value);
    assert (value == 64'h0380_3419) else $fatal;
    // A precise load exception has priority over a pending asynchronous record.
    write_reg('h044, 2, 64'h0003_0000_0000_0000, 'hf0);
    write_error(64'h1000);
    assert (irq) else $fatal;
    ras_event = '{valid:1, synchronous:1, error_code:5, transaction_type:4, default:'0};
    @(negedge clk);
    ras_event = '0;
    assert (irq) else $fatal;
    read_reg('h048, 3, value);
    assert (value == 64'h0500_0459) else $fatal;
    read_reg('h050, 3, value);
    assert (value == 0) else $fatal;
    reject_atomic_burst();
    $display("RERI bank tests passed");
    $finish;
  end

  initial begin
    #10000;
    $fatal(1, "Timed out waiting for an AXI response");
  end
endmodule
