// Copyright 2018 ETH Zurich and University of Bologna.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License. You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

// Select the compact implementation for shallow, narrow AXI queues.
module axi_id_queue #(
    parameter int ID_WIDTH  = 0,
    parameter int CAPACITY  = 0,
    parameter bit FULL_BW   = 0,
    parameter bit CUT_OUP_POP_INP_GNT = 0,
    parameter int NUM_CMP_PORTS = 1,
    parameter type data_t   = logic[31:0],
    // Dependent parameters, DO NOT OVERRIDE!
    localparam type id_t    = logic[ID_WIDTH-1:0]
) (
    input  logic    clk_i,
    input  logic    rst_ni,

    input  id_t     inp_id_i,
    input  data_t   inp_data_i,
    input  logic    inp_req_i,
    output logic    inp_gnt_o,

    input  data_t [NUM_CMP_PORTS-1:0] exists_data_i,
    input  data_t [NUM_CMP_PORTS-1:0] exists_mask_i,
    input  logic  [NUM_CMP_PORTS-1:0] exists_req_i,
    output logic  [NUM_CMP_PORTS-1:0] exists_o,
    output logic  [NUM_CMP_PORTS-1:0] exists_gnt_o,

    input  id_t     oup_id_i,
    input  logic    oup_pop_i,
    input  logic    oup_req_i,
    output data_t   oup_data_o,
    output logic    oup_data_valid_o,
    output logic    oup_gnt_o,

    output logic    full_o,
    output logic    empty_o
);

    // At 16 entries the compaction path can exceed the linked queue's
    // logic depth. Bound the row width to limit the amount of data moved
    // on each pop.
    localparam bit UseCompact = CAPACITY > 0 && CAPACITY <= 12 &&
                                ID_WIDTH > 0 && ID_WIDTH <= 8 &&
                                $bits(data_t) <= 32;

    if (UseCompact) begin : gen_compact
        axi_id_queue_compact #(
            .ID_WIDTH            ( ID_WIDTH            ),
            .CAPACITY            ( CAPACITY            ),
            .FULL_BW             ( FULL_BW             ),
            .CUT_OUP_POP_INP_GNT ( CUT_OUP_POP_INP_GNT ),
            .NUM_CMP_PORTS       ( NUM_CMP_PORTS        ),
            .data_t              ( data_t               )
        ) i_queue (.*);
    end else begin : gen_linked
        id_queue #(
            .ID_WIDTH            ( ID_WIDTH            ),
            .CAPACITY            ( CAPACITY            ),
            .FULL_BW             ( FULL_BW             ),
            .CUT_OUP_POP_INP_GNT ( CUT_OUP_POP_INP_GNT ),
            .NUM_CMP_PORTS       ( NUM_CMP_PORTS        ),
            .data_t              ( data_t               )
        ) i_queue (.*);
    end

endmodule

module axi_id_queue_compact #(
    parameter int ID_WIDTH  = 0,
    parameter int CAPACITY  = 0,
    parameter bit FULL_BW   = 0,
    parameter bit CUT_OUP_POP_INP_GNT = 0,
    parameter int NUM_CMP_PORTS = 1,
    parameter type data_t   = logic[31:0],
    // Dependent parameters, DO NOT OVERRIDE!
    localparam type id_t    = logic[ID_WIDTH-1:0]
) (
    input  logic    clk_i,
    input  logic    rst_ni,

    input  id_t     inp_id_i,
    input  data_t   inp_data_i,
    input  logic    inp_req_i,
    output logic    inp_gnt_o,

    input  data_t [NUM_CMP_PORTS-1:0] exists_data_i,
    input  data_t [NUM_CMP_PORTS-1:0] exists_mask_i,
    input  logic  [NUM_CMP_PORTS-1:0] exists_req_i,
    output logic  [NUM_CMP_PORTS-1:0] exists_o,
    output logic  [NUM_CMP_PORTS-1:0] exists_gnt_o,

    input  id_t     oup_id_i,
    input  logic    oup_pop_i,
    input  logic    oup_req_i,
    output data_t   oup_data_o,
    output logic    oup_data_valid_o,
    output logic    oup_gnt_o,

    output logic    full_o,
    output logic    empty_o
);

    typedef logic [$clog2(CAPACITY + 1)-1:0] count_t;
    typedef struct packed {
        id_t   id;
        data_t data;
    } entry_t;

    entry_t [CAPACITY-1:0] entries_q;
    count_t count_q;
    logic push, pop;
    logic [CAPACITY:0] earlier_match;
    logic [CAPACITY-1:0] occupied, oldest_match;

    assign full_o  = count_q == count_t'(CAPACITY);
    assign empty_o = count_q == '0;
    assign inp_gnt_o = !full_o || (FULL_BW && !CUT_OUP_POP_INP_GNT && pop);
    assign push = inp_req_i && inp_gnt_o;
    assign oup_gnt_o = oup_req_i && (FULL_BW || !push);
    assign oup_data_valid_o = earlier_match[CAPACITY];
    assign pop = oup_pop_i && oup_data_valid_o;

    // Valid rows are packed in arrival order. Search by full ID and select
    // the first match, while allowing later requests with other IDs to retire.
    assign earlier_match[0] = 1'b0;
    for (genvar i = 0; i < CAPACITY; i++) begin : gen_row
        logic match_id, insert_here;
        entry_t next_entry;
        logic shift_here;

        assign occupied[i] = count_q > count_t'(i);
        assign match_id = oup_gnt_o && occupied[i] && entries_q[i].id == oup_id_i;
        assign oldest_match[i] = match_id && !earlier_match[i];
        assign earlier_match[i+1] = earlier_match[i] || match_id;
        assign insert_here = push && (pop ? count_q == count_t'(i+1) : count_q == count_t'(i));

        if (i + 1 < CAPACITY) begin : gen_shift
            assign next_entry = entries_q[i+1];
            assign shift_here = pop && earlier_match[i+1] && occupied[i+1];
        end else begin : gen_last
            assign next_entry = '0;
            assign shift_here = 1'b0;
        end

        // Occupancy is reset by count_q. Invalid rows never affect a lookup.
        always_ff @(posedge clk_i) begin
            if (insert_here)
                entries_q[i] <= '{id: inp_id_i, data: inp_data_i};
            else if (shift_here)
                entries_q[i] <= next_entry;
        end
    end

    always_comb begin
        oup_data_o = '0;
        for (int i = 0; i < CAPACITY; i++)
            oup_data_o |= entries_q[i].data & {$bits(data_t){oldest_match[i]}};
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni)
            count_q <= '0;
        else if (push != pop)
            count_q <= push ? count_q + 1'b1 : count_q - 1'b1;
    end

    for (genvar k = 0; k < NUM_CMP_PORTS; k++) begin : gen_lookup_port
        logic [CAPACITY-1:0] matching;
        for (genvar i = 0; i < CAPACITY; i++) begin : gen_lookup
            assign matching[i] = occupied[i] &&
                ((entries_q[i].data & exists_mask_i[k]) == (exists_data_i[k] & exists_mask_i[k]));
        end
        assign exists_gnt_o[k] = exists_req_i[k];
        assign exists_o[k] = exists_req_i[k] && (|matching);
    end

endmodule
