
// Copyright 2025 Bruno Sá and Zero-Day Labs.
// Copyright 2025 Capabilities Limited.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions ansd limitations under the License.
//
// Author: Bruno Sá <bruno.vilaca.sa@gmail.com>
// Acknowledges: Technology Inovation Institute (TII)
//
// Date: 01.01.2025
// Description: CVA6 RVFI DII Generator
//

import "DPI-C" function byte get_dii_cmd(int idx);
import "DPI-C" function int get_dii_insn(int idx);
import "DPI-C" function int test_dii_start();

`include "common_cells/registers.svh"

module rvfi_dii_generator
  import ariane_pkg::*;
#(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
    parameter type ypb_fetch_req_t = logic,
    parameter type ypb_fetch_rsp_t = logic
) (
    input logic clk_i,
    input logic rst_ni,
    //  fetch requests of the frontend (in place of the I$): each request is granted, and responded
    //  in the next cycle
    input  ypb_fetch_req_t ypb_fetch_req_i,
    output ypb_fetch_rsp_t ypb_fetch_rsp_o,
    //  the fetch is redirected: the response of this cycle is dropped by the frontend, and the
    //  instruction stream restarts at the DII ID of the next request
    input  logic                        dii_fetch_kill_i,
    input  logic [CVA6Cfg.DIIIDLEN-1:0] dii_fetch_id_i,
    //  DII ID of the first instruction of the response
    output logic [CVA6Cfg.DIIIDLEN-1:0] dii_fetch_rsp_id_o
);
    localparam [31:0] end_of_test_instr = 32'h13;
    logic [CVA6Cfg.FETCH_ALIGN_BITS:0] fetch_offset_q, fetch_offset_d;
    logic [CVA6Cfg.FETCH_WIDTH*2-1:0] fetch_buff_q, fetch_buff_d;
    logic [CVA6Cfg.DIIIDLEN-1:0] dii_id_q, dii_id_d;
    logic busy;
    logic flushing;
    logic [CVA6Cfg.VLEN-1:0] vaddr_buff;

    logic found_last_id_q, found_last_id_d;
    logic [CVA6Cfg.DIIIDLEN-1:0] test_last_id_q, test_last_id_d;

    always_comb begin
        automatic logic [CVA6Cfg.FETCH_WIDTH*2-1:0] instr = '0; // Wider than needed to be shifted in
        automatic logic [2:0] instr_bytes = '0;
        automatic logic [CVA6Cfg.DIIIDLEN-1:0] last_id_offset = '0;
        automatic logic past_end = '0;
        dii_id_d = dii_id_q;
        fetch_offset_d = fetch_offset_q;
        fetch_buff_d = fetch_buff_q;
        found_last_id_d = found_last_id_q;
        test_last_id_d = test_last_id_q;
        if (busy && !dii_fetch_kill_i) begin
            fetch_offset_d = {1'b0, fetch_offset_d[CVA6Cfg.FETCH_ALIGN_BITS-1:0]};
            fetch_buff_d = fetch_buff_d >> CVA6Cfg.FETCH_WIDTH;
            fetch_offset_d = fetch_offset_d + vaddr_buff[CVA6Cfg.FETCH_ALIGN_BITS-1:0];
            fetch_buff_d = fetch_buff_d << {vaddr_buff[CVA6Cfg.FETCH_ALIGN_BITS-1:0], 3'b0};
            while (~fetch_offset_d[CVA6Cfg.FETCH_ALIGN_BITS] & (~fetch_offset_d[CVA6Cfg.FETCH_ALIGN_BITS-1:0] != 0)) begin
                last_id_offset = dii_id_d - test_last_id_d;
                past_end = found_last_id_d && ~last_id_offset[CVA6Cfg.DIIIDLEN-1];
                if (!found_last_id_d && get_dii_cmd(dii_id_d) == 0) begin
                    found_last_id_d = 1'b1;
                    test_last_id_d = dii_id_d;
                end
                instr = past_end ? end_of_test_instr : get_dii_insn(past_end ? test_last_id_d : dii_id_d);
                instr_bytes = instr[1:0] == 2'b11 ? 3'd4 : 3'd2;
                fetch_buff_d = fetch_buff_d | (instr << ({fetch_offset_d, 3'b0}));
                fetch_offset_d = fetch_offset_d + instr_bytes;
                if (!past_end) dii_id_d = dii_id_d + 1;
            end
        end
        ypb_fetch_rsp_o = '0;
        ypb_fetch_rsp_o.vgnt = 1'b1;
        ypb_fetch_rsp_o.pgnt = 1'b1;
        //  a response frees the fetch buffer entry of the frontend, even when it is dropped
        ypb_fetch_rsp_o.rvalid = busy;
        ypb_fetch_rsp_o.rdata = fetch_buff_d[CVA6Cfg.FETCH_WIDTH-1:0];
        dii_fetch_rsp_id_o = dii_id_q;
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            dii_id_q <= test_dii_start();
            fetch_buff_q <= '0;
            fetch_offset_q <= '0;
            flushing <= '0;
            busy <= '0;
            vaddr_buff <= '0;
            found_last_id_q <= '0;
            test_last_id_q <= '0;
        end else begin
            found_last_id_q <= found_last_id_d;
            test_last_id_q <= test_last_id_d;
            if (dii_fetch_kill_i) begin
                fetch_buff_q <= '0;
                fetch_offset_q <= '0;
            end else begin
                dii_id_q <= dii_id_d;
                fetch_buff_q <= fetch_buff_d;
                fetch_offset_q <= fetch_offset_d;
            end
            busy <= ypb_fetch_req_i.preq;
            if (ypb_fetch_req_i.preq) begin
                vaddr_buff <= ypb_fetch_req_i.vaddr;
                //  first request after a redirection: restart the instruction stream
                if (flushing || dii_fetch_kill_i) begin
                    dii_id_q <= dii_fetch_id_i;
                end
                flushing <= 1'b0;
            end else if (dii_fetch_kill_i) begin
                flushing <= 1'b1;
            end
        end
    end
endmodule
