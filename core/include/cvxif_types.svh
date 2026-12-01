`ifndef CVXIF_TYPES_SVH
`define CVXIF_TYPES_SVH

//CVXIF
`define READREGFLAGS_T(Cfg) logic [Cfg.X_NUM_RS+Cfg.X_DUALREAD-1:0]
`define WRITEREGFLAGS_T(Cfg) logic [Cfg.X_DUALWRITE:0]
`define ID_T(Cfg) logic [Cfg.X_ID_WIDTH-1:0]
`define HARTID_T(Cfg) logic [Cfg.X_HARTID_WIDTH-1:0]

`define X_COMPRESSED_REQ_T(Cfg, hartid_t) struct packed { \
    logic [15:0] instr; /*Offloaded compressed instruction*/ \
    hartid_t     hartid;  /*Identification of the hart offloading the instruction*/ \
}
`define X_COMPRESSED_RESP_T(Cfg) struct packed { \
    logic [31:0] instr; /*Uncompressed instruction*/ \
    logic accept; /*Is the offloaded compressed instruction (id) accepted by the coprocessor?*/ \
}

`define X_ISSUE_REQ_T(Cfg, hartid_t, id_t) struct packed { \
    logic [31:0] instr; /*Offloaded instruction*/ \
    hartid_t hartid; /*Identification of the hart offloading the instruction*/ \
    id_t id; /*Identification of the offloaded instruction*/ \
}
`define X_ISSUE_RESP_T(Cfg, writeregflags_t, readregflags_t) struct packed { \
    logic accept; /*Is the offloaded instruction (id) accepted by the coprocessor?*/ \
    writeregflags_t writeback; /*Will the coprocessor perform a writeback in the core to rd?*/ \
    readregflags_t register_read; /*Will the coprocessor perform require specific registers to be read?*/ \
    logic loadstore; /*CV-X-IF extension (CvxifExtEn): the instruction accesses memory*/ \
}

`define X_REGISTER_T(Cfg, hartid_t, id_t, readregflags_t) struct packed { \
    hartid_t hartid;  /*Identification of the hart offloading the instruction*/ \
    id_t id;  /*Identification of the offloaded instruction*/ \
    logic [Cfg.X_NUM_RS-1:0][Cfg.X_RFR_WIDTH-1:0] rs;  /*Register file source operands for the offloaded instruction.*/ \
    readregflags_t rs_valid; /*Validity of the register file source operand(s).*/ \
}

`define X_COMMIT_T(Cfg, hartid_t, id_t) struct packed { \
    hartid_t hartid;  /*Identification of the hart offloading the instruction*/ \
    id_t id;  /*Identification of the offloaded instruction*/ \
    logic commit_kill;  /*Shall an offloaded instruction be killed?*/ \
}

`define X_RESULT_T(Cfg, hartid_t, id_t, writeregflags_t) struct packed { \
    hartid_t hartid;  /*Identification of the hart offloading the instruction*/ \
    id_t id;  /*Identification of the offloaded instruction*/ \
    logic [Cfg.X_RFW_WIDTH-1:0] data;  /*Register file write data value(s)*/ \
    logic [4:0] rd;  /*Register file destination address(es)*/ \
    writeregflags_t we;  /*Register file write enable(s)*/ \
    /* CV-X-IF extension (CvxifExtEn), ignored by the core otherwise. */ \
    logic exc;  /*The instruction raised a synchronous exception, we is ignored*/ \
    logic [5:0] exccode;  /*Exception code (mcause[5:0])*/ \
    logic [Cfg.XLEN-1:0] exctval;  /*Value written to xtval (e.g. faulting virtual address)*/ \
}


// ------------------------------------------------------------------------
// CV-X-IF extensions for memory-coupled coprocessors (CvxifExtEn)
//
// These signals are not part of the CV-X-IF 1.0 specification. They are
// carried in the `ext` member of the request/response bundles below and are
// only driven/observed by CVA6 when CvxifExtEn is set. See
// docs/01_cva6_user/CVX_Interface_Extensions.rst for the protocol.
// ------------------------------------------------------------------------

// Core -> coprocessor
`define X_EXT_REQ_T(Cfg) struct packed { \
    /* Context: architectural state, valid every cycle. A coprocessor samples */ \
    /* it when it observes the (non-killed) commit of an instruction. */ \
    logic [2:0] frm;  /*fcsr.frm*/ \
    logic [1:0] fs;  /*Effective mstatus.FS (Off/Initial/Clean/Dirty)*/ \
    logic [1:0] vs;  /*Effective mstatus.VS (Off/Initial/Clean/Dirty)*/ \
    /* Memory ordering */ \
    logic st_pending;  /*Committed scalar stores are not yet globally visible*/ \
    /* Address translation: response */ \
    logic xlate_resp_valid;  /*Translation response, one cycle, in request order*/ \
    logic [Cfg.PLEN-1:0] xlate_paddr;  /*Physical address*/ \
    logic xlate_exc;  /*Translation or PMP check failed*/ \
    logic [5:0] xlate_exccode;  /*Exception code for the failed access*/ \
    /* Cache invalidation: handshake */ \
    logic inval_ready;  /*The line was invalidated in the data cache*/ \
}

// Coprocessor -> core
`define X_EXT_RESP_T(Cfg) struct packed { \
    /* Floating-point exception flags, accrued into fcsr.fflags */ \
    logic fflags_valid; \
    logic [4:0] fflags; \
    /* Memory ordering */ \
    logic ld_pending;  /*Committed instructions may still read memory*/ \
    logic st_pending;  /*Committed instructions may still write memory*/ \
    /* Address translation: request (held until the response) */ \
    logic xlate_req_valid; \
    logic [Cfg.VLEN-1:0] xlate_vaddr;  /*Virtual address to translate*/ \
    logic xlate_is_store;  /*Check write (store) instead of read (load) permission*/ \
    /* Cache invalidation: request (held until inval_ready) */ \
    logic inval_valid; \
    logic [Cfg.PLEN-1:0] inval_addr;  /*Any physical address in the line written by the coprocessor*/ \
}

`define CVXIF_REQ_T(Cfg, x_compressed_req_t, x_issue_req_t, x_register_t, x_commit_t) struct packed { \
    logic              compressed_valid; \
    x_compressed_req_t compressed_req; \
    logic              issue_valid; \
    x_issue_req_t      issue_req; \
    logic              register_valid; \
    x_register_t       register; \
    logic              commit_valid; \
    x_commit_t         commit; \
    logic              result_ready; \
    `X_EXT_REQ_T(Cfg)  ext; /*CV-X-IF extension (CvxifExtEn)*/ \
}

`define CVXIF_RESP_T(Cfg, x_compressed_resp_t, x_issue_resp_t, x_result_t) struct packed { \
    logic               compressed_ready; \
    x_compressed_resp_t compressed_resp; \
    logic               issue_ready; \
    x_issue_resp_t      issue_resp; \
    logic               register_ready; \
    logic               result_valid; \
    x_result_t          result; \
    `X_EXT_RESP_T(Cfg)  ext; /*CV-X-IF extension (CvxifExtEn)*/ \
}

`endif  // CVXIF_TYPES_SVH
