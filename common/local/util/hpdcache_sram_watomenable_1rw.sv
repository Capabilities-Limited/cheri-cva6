// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

module hpdcache_sram_watomenable_1rw #(
    parameter int unsigned ADDR_SIZE = 0,
    parameter int unsigned DATA_SIZE = 0,
    parameter int unsigned DEPTH = 2**ADDR_SIZE,
    parameter int unsigned ATOM_SIZE = DATA_SIZE >= 8 ? 8 : DATA_SIZE,
    parameter bit WRITE_LOOKUP = 1'b0,
    localparam int unsigned NATOMS = (DATA_SIZE + ATOM_SIZE - 1) / ATOM_SIZE
) (
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic                 cs,
    input  logic                 we,
    input  logic [ADDR_SIZE-1:0] addr,
    input  logic [DATA_SIZE-1:0] wdata,
    input  logic [NATOMS-1:0]    watomenable,
    output logic [DATA_SIZE-1:0] rdata,
    output logic [DATA_SIZE-1:0] write_old_o
);

    // Masked ECC writes need the old codeword in the write cycle. The lookup
    // and the registered read share an address, so a single LUT RAM suffices.
    (* ram_style = "distributed" *) logic [DATA_SIZE-1:0] mem [DEPTH];
    logic [DATA_SIZE-1:0] addressed_data;

    assign addressed_data = mem[addr];
    assign write_old_o = WRITE_LOOKUP ? addressed_data : '0;

    for (genvar atom = 0; atom < NATOMS; atom++) begin : gen_atom
        localparam int unsigned LSB = atom * ATOM_SIZE;
        localparam int unsigned WIDTH = (DATA_SIZE - LSB < ATOM_SIZE) ? DATA_SIZE - LSB : ATOM_SIZE;

        always_ff @(posedge clk) begin
            if (cs && we && watomenable[atom]) begin
                mem[addr][LSB +: WIDTH] <= wdata[LSB +: WIDTH];
            end
        end
    end

    always_ff @(posedge clk) begin
        if (cs && !we) begin
            rdata <= addressed_data;
        end
    end

endmodule
