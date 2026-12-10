// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
// One RERI v1.0 error record for asynchronous, critical hardware errors.
module cva6_reri #(
    parameter bit Enabled = 1'b1,
    parameter type axi_req_t = logic,
    parameter type axi_rsp_t = logic
) (
    input logic clk_i,
    input logic rst_ni,
    input ariane_pkg::ras_event_t event_i,
    input axi_req_t axi_req_i,
    output axi_rsp_t axi_rsp_o,
    output logic irq_o
);

  localparam logic [63:0] BankInfo = 64'h0100_0000_0001_0000;
  localparam logic [31:0] StatusMask = 32'hff80_f759;
  typedef enum logic [1:0] {Idle, WriteData, WriteResponse, ReadResponse} state_t;

  state_t state_q;
  localparam int unsigned IdWidth = $bits(axi_req_i.aw.id);
  logic [IdWidth-1:0] id_q;
  logic [11:0] write_addr_q;
  logic [7:0] read_remaining_q;
  logic write_error_q, read_error_q, atomic_read_q, write_rsp_q;
  logic [63:0] read_data_q;
  logic write_register, invalidate;
  logic [63:0] write_mask, write_data, control_write;
  logic [63:0] address_q, address_d;
  logic [31:0] status_q, status_d, status_write;
  logic log_q, log_d, signal_q, signal_d, notify_q, notify_d;

  function automatic logic valid_access(logic [11:0] addr, logic [2:0] size, logic [7:0] len);
    return Enabled && len == 0 &&
           ((size == 3 && addr[2:0] == 0) || (size == 2 && addr[1:0] == 0));
  endfunction

  function automatic logic [63:0] read_register(logic [11:0] addr);
    case (addr[11:3])
      9'h001: return BankInfo;
      9'h002: return {62'b0, status_q[0], 1'b1};
      9'h008: return {56'b0, signal_q, 6'b0, log_q};
      9'h009: return {32'b0, status_q};
      9'h00a: return address_q;
      default: return '0;
    endcase
  endfunction

  // Serialize accesses to the bank. Reject bursts and atomics, while consuming
  // their AXI beats and returning the responses required to complete them.
  always_comb begin
    axi_rsp_o = '0;
    case (state_q)
      Idle: begin
        axi_rsp_o.aw_ready = 1'b1;
        axi_rsp_o.ar_ready = !axi_req_i.aw_valid;
      end
      WriteData: axi_rsp_o.w_ready = 1'b1;
      WriteResponse: begin
        axi_rsp_o.b_valid = write_rsp_q;
        axi_rsp_o.b.id = id_q;
        axi_rsp_o.b.resp = write_error_q ? axi_pkg::RESP_SLVERR : axi_pkg::RESP_OKAY;
        axi_rsp_o.r_valid = atomic_read_q;
        axi_rsp_o.r.id = id_q;
        axi_rsp_o.r.last = read_remaining_q == 0;
        axi_rsp_o.r.resp = axi_pkg::RESP_SLVERR;
      end
      ReadResponse: begin
        axi_rsp_o.r_valid = 1'b1;
        axi_rsp_o.r.id = id_q;
        axi_rsp_o.r.data = read_data_q;
        axi_rsp_o.r.last = read_remaining_q == 0;
        axi_rsp_o.r.resp = read_error_q ? axi_pkg::RESP_SLVERR : axi_pkg::RESP_OKAY;
      end
      default: ;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= Idle;
      id_q <= '0;
      write_addr_q <= '0;
      read_remaining_q <= '0;
      write_error_q <= 1'b0;
      read_error_q <= 1'b0;
      atomic_read_q <= 1'b0;
      write_rsp_q <= 1'b0;
      read_data_q <= '0;
    end else begin
      case (state_q)
        Idle: begin
          if (axi_req_i.aw_valid) begin
            id_q <= axi_req_i.aw.id;
            write_addr_q <= axi_req_i.aw.addr[11:0];
            write_error_q <= !valid_access(axi_req_i.aw.addr[11:0], axi_req_i.aw.size,
                                           axi_req_i.aw.len) ||
                             axi_req_i.aw.lock || axi_req_i.aw.atop != 0;
            atomic_read_q <= axi_req_i.aw.atop[5];
            read_remaining_q <= axi_req_i.aw.len;
            state_q <= WriteData;
          end else if (axi_req_i.ar_valid) begin
            id_q <= axi_req_i.ar.id;
            read_remaining_q <= axi_req_i.ar.len;
            read_error_q <= !valid_access(axi_req_i.ar.addr[11:0], axi_req_i.ar.size,
                                          axi_req_i.ar.len) || axi_req_i.ar.lock;
            read_data_q <= valid_access(axi_req_i.ar.addr[11:0], axi_req_i.ar.size,
                                        axi_req_i.ar.len) && !axi_req_i.ar.lock ?
                                        read_register(axi_req_i.ar.addr[11:0]) : '0;
            state_q <= ReadResponse;
          end
        end
        WriteData: if (axi_req_i.w_valid && axi_req_i.w.last) begin
          write_rsp_q <= 1'b1;
          state_q <= WriteResponse;
        end
        WriteResponse: begin
          if (axi_req_i.b_ready) write_rsp_q <= 1'b0;
          if (atomic_read_q && axi_req_i.r_ready) begin
            if (read_remaining_q == 0) atomic_read_q <= 1'b0;
            else read_remaining_q <= read_remaining_q - 1'b1;
          end
          if ((!write_rsp_q || axi_req_i.b_ready) &&
              (!atomic_read_q || (axi_req_i.r_ready && read_remaining_q == 0)))
            state_q <= Idle;
        end
        ReadResponse: if (axi_req_i.r_ready) begin
          if (read_remaining_q == 0) state_q <= Idle;
          else read_remaining_q <= read_remaining_q - 1'b1;
        end
        default: state_q <= Idle;
      endcase
    end
  end

  assign write_register = state_q == WriteData && axi_req_i.w_valid && axi_req_i.w.last &&
                          !write_error_q;
  for (genvar b = 0; b < 8; b++) begin : gen_byte_mask
    assign write_mask[8*b +: 8] = {8{axi_req_i.w.strb[b]}};
  end
  assign write_data = axi_req_i.w.data & write_mask;
  assign control_write = (read_register(12'h040) & ~write_mask) | write_data;
  assign invalidate = write_register && write_addr_q[11:3] == 9'h008 &&
                      write_data[48] && (status_q[23] || write_data[49]);
  assign status_write = (status_q & ~write_mask[31:0]) | write_data[31:0];

  always_comb begin
    log_d = log_q;
    signal_d = signal_q;
    notify_d = notify_q;
    status_d = status_q;
    address_d = address_q;

    if (write_register) begin
      case (write_addr_q[11:3])
        9'h008: begin
          log_d = control_write[0];
          signal_d = control_write[7:6] == 2;
          if (write_data[49]) status_d[23] = 1'b1;  // SRDP
          if (invalidate) begin
            status_d[0] = 1'b0;
            notify_d = 1'b0;
          end
        end
        9'h009: if (!status_q[0]) begin
          status_d = status_write & StatusMask;
          if (!(status_write[15:12] inside {4'd1, 4'd3})) status_d[15:12] = '0;
          if (!(status_write[10:8] inside {3'd0, 3'd4, 3'd5, 3'd7})) status_d[10:8] = '0;
          if (status_write[31:24] inside {[8'd28:8'd63]}) status_d[31:24] = '0;
          // A software-created record can exercise the interrupt handler.
          notify_d = log_q && signal_q && status_d[0] && status_d[3];
        end
        9'h00a: if (!status_q[0]) address_d = (address_q & ~write_mask) | write_data;
        default: ;
      endcase
    end

    if (Enabled && event_i.valid && log_q) begin
      // A precise trap takes priority over an older asynchronous record so
      // a synchronous handler can read its own error code.
      if (status_q[0] && status_q[3] && status_d[0] &&
          (!event_i.synchronous || status_q[4])) begin
        status_d[6] = 1'b1;
        status_d[23] = 1'b0;
      end else begin
        status_d = '0;
        status_d[0] = 1'b1;
        status_d[3] = 1'b1;
        status_d[4] = event_i.synchronous;
        status_d[6] = event_i.multiple || (status_q[0] && status_q[3] && !invalidate);
        status_d[10:8] = event_i.transaction_type;
        status_d[15:12] = event_i.addr_valid ? (event_i.addr_virtual ? 4'd3 : 4'd1) : 4'd0;
        status_d[23] = !status_q[0] || invalidate;
        status_d[31:24] = event_i.error_code;
        address_d = event_i.addr_valid ? event_i.address : '0;
        notify_d |= signal_d && event_i.notify;
      end
    end
  end

  assign irq_o = Enabled && notify_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      log_q <= 1'b1;
      signal_q <= 1'b0;
      notify_q <= 1'b0;
      status_q <= '0;
      address_q <= '0;
    end else begin
      log_q <= log_d;
      signal_q <= signal_d;
      notify_q <= notify_d;
      status_q <= status_d;
      address_q <= address_d;
    end
  end

  // A concurrent software write cannot prevent an enabled event from logging.
  assert property (@(posedge clk_i) disable iff (!rst_ni)
      Enabled && event_i.valid && log_q |=> status_q[0] && status_q[3]);
endmodule
