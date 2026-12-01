..
   Copyright (c) 2026 OpenHW Group

   SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

.. Level 1
   =======

   Level 2
   -------

   Level 3
   ~~~~~~~

   Level 4
   ^^^^^^^

.. _cva6_cvx_interface_extensions:

CV-X-IF Extensions for Memory-Coupled Coprocessors
==================================================

The CV-X-IF 1.0 specification lets a coprocessor execute instructions that
read the integer registers of the core and write one result back. A vector
unit such as an RVV coprocessor needs more than that:

* it performs its instructions after they are committed and cannot undo
  them, so it must only receive instructions that will retire;
* its loads and stores raise exceptions (page faults, access faults);
* it reads and writes the floating-point registers, uses the dynamic
  rounding mode and raises floating-point exception flags;
* it accesses the memory directly, through a wide port of its own, with
  virtual addresses that the core must translate and check;
* its memory accesses must be ordered with the ones of the core, and the
  data cache of the core must not keep stale copies of the data it writes.

The CV-X-IF 1.0 specification has no memory interface and no exception,
context status or floating-point register support. This chapter specifies a
set of extensions of the CV-X-IF, implemented by CVA6, which cover these
needs. They are enabled by the ``CvxifExtEn`` parameter. Ara, the RVV
coprocessor of the PULP platform, uses them to run on CVA6; its integration is
the reference implementation of the coprocessor side.

*Applicability of this chapter to configurations:*

.. csv-table::
   :widths: auto
   :align: left
   :header: "Configuration", "Implementation"

   "CV32A60AX", "Not included"
   "CV32A60X", "Not included"
   "CV64A6_MMU", "Optional (``CvxifExtEn``)"


Overview
--------

The extensions keep the CV-X-IF 1.0 transactions and add:

=============================== ======================================= ===============================
Extension                       Signals                                 Purpose
=============================== ======================================= ===============================
Non-speculative commit          ``commit`` (behaviour)                  Commit only instructions that
                                                                        will retire, kill the others
Memory instruction flag         ``issue_resp.loadstore``                Order the scalar loads/stores
                                                                        after uncommitted offloaded
                                                                        memory instructions
Result exceptions               ``result.exc``, ``result.exccode``,     Precise synchronous exceptions
                                ``result.exctval``                      of offloaded instructions
Context                         ``ext.frm``, ``ext.fs``, ``ext.vs``     Architectural state needed by
                                                                        the coprocessor
Floating-point flags            ``ext.fflags_valid``, ``ext.fflags``    Accrue ``fcsr.fflags``
Memory ordering                 ``ext.ld_pending``, ``ext.st_pending``  Order the memory accesses of
                                (both directions)                       the core and the coprocessor
Address translation             ``ext.xlate_*``                         Translate and check the
                                                                        coprocessor's virtual addresses
Cache invalidation              ``ext.inval_*``                         Keep the data cache coherent
                                                                        with the coprocessor's writes
=============================== ======================================= ===============================

All the new signals are carried in the ``ext`` member of the
``cvxif_req_t``/``cvxif_resp_t`` bundles and in new fields of
``x_issue_resp_t`` and ``x_result_t`` (``core/include/cvxif_types.svh``).
They exist in every configuration. When ``CvxifExtEn`` is 0, CVA6 drives the
``ext`` fields of the request to 0 and ignores the new response fields: a
coprocessor that only implements CV-X-IF 1.0 ties them to 0.

The V extension (``RVV = 1``) is decoded by CVA6 even though it is executed by
the coprocessor (see `Vector extension decoding`_). It is independent of
``CvxifExtEn``, but a vector unit that accesses memory needs both.


Enabling
--------

Set ``CvxifExtEn`` (and ``CvxifEn``) in the ``cva6_user_cfg_t`` of the target.
The configuration checks of ``cva6.sv`` require:

* ``CvxifEn`` (``CvxifExtEn`` is ignored without it);
* a write-through data cache (``CacheWritePolicy = CACHE_WT``) or no data
  cache (``MemSubsystem = MEM_OBI``): the coprocessor reads the memory and
  must see the stores of the core.

The data cache gains one HPDcache requester, used for the invalidations.


Commit
------

With CV-X-IF 1.0 as implemented by CVA6 without the extensions, the commit
transaction of an offloaded instruction is performed in the same cycle as its
issue transaction. This is only correct when an issued instruction can no
longer be flushed. On CVA6 an instruction is issued before the older ones are
complete: an older load or store can still raise an exception, an older CSR
write or ``fence.i`` can still flush the pipeline, an interrupt can still be
taken. A coprocessor that performs side effects at commit (a vector store)
would then perform instructions that do not retire.

With ``CvxifExtEn``, CVA6 follows the CV-X-IF rule that ``commit_kill = 0``
means *non-speculative*:

* An accepted instruction is committed (``commit_kill = 0``) when it is the
  oldest instruction of the scoreboard and no flush is being taken in that
  cycle. Commits are performed in program order, one per cycle.
* When the pipeline is flushed (exception, interrupt, ``mret``, ``fence.i``,
  ``sfence.vma``, CSR side effect...), the oldest accepted and uncommitted
  instruction is killed (``commit_kill = 1``): it and every younger
  offloaded instruction are discarded by the coprocessor.
* An instruction that the coprocessor rejects (``accept = 0``) is killed in
  the cycle of its issue transaction, as required by the specification
  ("every issued instruction is committed or killed"). A kill never targets an
  instruction older than an uncommitted accepted one.

The core retires the offloaded instruction once its result transaction is
received, so the coprocessor must answer a committed instruction without
waiting for a younger one to be committed.

**Throughput.** An offloaded instruction is committed when it reaches the
head of the scoreboard, i.e. when the older instructions have retired. A
coprocessor that answers quickly (Ara answers most vector instructions in the
cycle it accepts them, before executing them) sees one instruction every few
cycles. Moving the commit point earlier, e.g. once the older instructions can
no longer raise an exception, is a possible improvement.


Issue and register interfaces
-----------------------------

CVA6 drives the register interface together with the issue interface
(``X_ISSUE_REGISTER_SPLIT = 0``). It presents an offloaded instruction as soon
as it is at the head of the issue queue, possibly before its source operands
are available: ``register.rs_valid`` tells which ones are. A coprocessor must
hold ``issue_ready`` low until the registers it reads are valid (this applies
with and without ``CvxifExtEn``). The instruction is presented again in the
next cycles until the issue transaction completes.

``issue_resp.loadstore`` (new, ``CvxifExtEn``) is set when the accepted
instruction reads or writes the memory. It is used for memory ordering.

Floating-point operands
~~~~~~~~~~~~~~~~~~~~~~~

``register.rs[0]`` carries the floating-point register ``f[rs1]`` instead of
``x[rs1]`` for the instructions that CVA6 decodes as reading the FP register
file (``OFFLOAD_FRS1``): the floating-point vector-scalar instructions of the V
extension. The value is the content of the ``FLEN``-bit register, NaN-boxed
as stored. This requires ``RVV``.


Result interface
----------------

Exceptions
~~~~~~~~~~

Three fields are added to ``x_result_t``:

=============== =========== =====================================================
Field           Width       Description
=============== =========== =====================================================
``exc``         1           The instruction raised a synchronous exception
``exccode``     6           Exception code (value written to ``mcause``)
``exctval``     ``XLEN``    Value written to ``mtval``/``stval`` (e.g. faulting
                            virtual address); ignored when ``TvalEn = 0``
=============== =========== =====================================================

When ``exc`` is set the destination register is not written (``we`` is
ignored) and the core takes the trap at the instruction, exactly as for a
scalar instruction. The coprocessor reports the side effects it already
performed through its own state (for RVV, ``vstart``).

Floating-point destination
~~~~~~~~~~~~~~~~~~~~~~~~~~

``data`` is written to ``f[rd]`` instead of ``x[rd]`` for the instructions
CVA6 decodes as writing the FP register file (``OFFLOAD_FRD``):
``vfmv.f.s``. The coprocessor returns the value NaN-boxed to ``FLEN``.
Writing an FP register sets ``mstatus.FS`` to Dirty.


Context
-------

``ext.frm``, ``ext.fs`` and ``ext.vs`` are valid in every cycle and reflect
``fcsr.frm``, ``mstatus.FS`` and ``mstatus.VS``. A coprocessor samples them
when it observes the (non-killed) commit of an instruction: all the older
instructions, including CSR writes, have retired by then, and the younger
ones cannot retire before the instruction is answered.

``mstatus.FS``/``mstatus.VS`` are given for the coprocessors that decide
on their own whether an instruction is legal; with ``RVV`` CVA6 already raises
the illegal instruction exceptions of the V extension.


Floating-point exception flags
------------------------------

``ext.fflags_valid``/``ext.fflags`` (coprocessor to core) accrue flags into
``fcsr.fflags`` in the cycle they are valid; a non-zero value also sets
``mstatus.FS`` to Dirty. The flags may be reported at any time after the
instruction is answered, for instance when its last element completes.

*Limitation:* a younger ``frflags``/``frcsr`` is not delayed until the
coprocessor has reported the flags of the older instructions. Software that
needs exact flags reads them after an instruction that depends on the
result (``vfmv.f.s``) or after a ``fence``.


Memory ordering
---------------

The core and the coprocessor access the memory through different paths. The
extensions order them as follows (RVWMO between the two is guaranteed in
program order for overlapping and non-overlapping addresses, which is stronger
than required):

* **Scalar access after an uncommitted offloaded memory instruction.** The
  core does not issue a scalar load or store while an accepted offloaded
  instruction with ``issue_resp.loadstore`` set is not committed.
* **Scalar access after a committed offloaded memory instruction.** The
  coprocessor drives ``ext.ld_pending`` (``ext.st_pending``) while a committed
  instruction may still read (write) the memory. Both must be set from the
  cycle that follows the commit transaction. While ``st_pending`` is set the
  core issues no scalar load (RAW) and no store (WAW); while ``ld_pending`` is
  set, no scalar store (WAR). AMOs and CBOs count as stores.
* **Fences.** ``fence``, ``fence.i``, ``sfence.vma`` (and the other
  instructions waiting for the store buffer) also wait until both are cleared.
  As they only cover committed instructions, a fence never waits for a younger
  offloaded instruction.
* **Coprocessor access after a scalar store.** The core drives
  ``ext.st_pending`` (core to coprocessor) while committed scalar stores are
  not yet visible to the memory (store buffer or data cache write buffer not
  empty): the coprocessor delays its loads until it is cleared. It is the same
  condition the core uses for ``fence``.

``st_pending`` of the coprocessor must also cover the invalidations of the
lines it wrote (see below): it may only be cleared once they are acknowledged.


Address translation
-------------------

The coprocessor uses the MMU and the PMP of the core to translate and check
its virtual addresses, with the privilege, ``satp``, ``mstatus.SUM``/``MXR``
and ``MPRV`` of the scalar loads and stores. When address translation is off
the physical address is the virtual one, and the PMP is still checked.

=========================== ========= ======================================================
Signal                      Direction Description
=========================== ========= ======================================================
``ext.xlate_req_valid``     to core   Translation request
``ext.xlate_vaddr``         to core   Virtual address (``VLEN`` bits)
``ext.xlate_is_store``      to core   Check the write (store) permission, else the read one
``ext.xlate_resp_valid``    to copro  Response (one cycle)
``ext.xlate_paddr``         to copro  Physical address (``PLEN`` bits)
``ext.xlate_exc``           to copro  The translation or the PMP check failed
``ext.xlate_exccode``       to copro  Load/store page fault or access fault code
=========================== ========= ======================================================

Protocol:

* One translation is outstanding at a time. The request is held stable until
  the response; it may be deasserted in the cycle of the response (the request
  in that cycle belongs to the completed translation). The response comes at
  least one cycle after the request.
* A translation covers the page of ``xlate_vaddr``: a coprocessor access
  spanning several pages needs one translation per page. The PMP is checked
  at ``xlate_vaddr`` only, so a coprocessor access must not span a PMP region
  boundary (in practice it stays within a 4 KiB page).
* The coprocessor reports the exception with ``result.exc`` and the faulting
  virtual address in ``result.exctval``.

The MMU is shared with the load/store unit. It is handed over to a coprocessor
request in the cycle after the request when no scalar load or store is
presented to the LSU, and given back after the response. The memory ordering
rules above make the LSU idle while the coprocessor translates.

*Not supported:* the hypervisor extension (G-stage translation, ``hlv``-like
accesses), misaligned access exceptions (the coprocessor raises them itself).


Cache invalidation
------------------

A coprocessor that writes the memory directly asks the core to invalidate the
corresponding data cache lines:

=========================== ========= ======================================================
Signal                      Direction Description
=========================== ========= ======================================================
``ext.inval_valid``         to core   Invalidation request
``ext.inval_addr``          to core   Any physical address within the line (``PLEN`` bits)
``ext.inval_ready``         to copro  The line is invalid in the data cache
=========================== ========= ======================================================

The request is held stable until ``inval_ready``. ``inval_ready`` is raised
once the data cache has invalidated the line (``CMO_INVAL_NLINE`` request of
the HPDcache, answered): a scalar load that reaches the cache afterwards misses
and reads the memory. A request covers one line of ``DcacheLineWidth`` bits; the
coprocessor sends one request per line written. Without a data cache
(``MEM_OBI``) the requests are acknowledged immediately.


Vector extension decoding
-------------------------

With ``RVV = 1`` the V extension is implemented by a CV-X-IF coprocessor, but
the core keeps the scalar register files and the CSRs. The CVA6 decoder
classifies the standard V encodings:

* accesses to ``vstart``, ``vxsat``, ``vxrm``, ``vcsr``, ``vl``, ``vtype`` and
  ``vlenb`` are offloaded instead of being executed by the CSR unit; the
  immediate forms (``csrrwi``...) do not read a register, the coprocessor takes
  the immediate from the instruction;
* the scalar operand of the ``OPFVF`` instructions is read from the FP
  register file (``OFFLOAD_FRS1``), the result of ``vfmv.f.s`` is written to it
  (``OFFLOAD_FRD``), with the usual RAW/WAW tracking;
* vector instructions and vector CSR accesses are illegal when
  ``mstatus.VS`` is Off, the floating-point ones also when ``mstatus.FS`` is
  Off (the core raises the exception without offloading the instruction);
* committing an offloaded instruction sets ``mstatus.VS`` to Dirty, and
  ``mstatus.SD`` includes ``mstatus.VS``.

The coprocessor still decides which instructions it accepts and raises the
illegal instruction exceptions that depend on its state (``vtype``,
``vill``, reserved encodings) with ``result.exc``.


Superscalar configurations
--------------------------

Offloaded instructions are only issued on the first issue port (as without
the extensions). With ``CvxifExtEn``, no load or store is issued on the second
port in the cycle an offloaded instruction is issued on the first one.


Reference implementation
------------------------

The Ara vector processor (https://github.com/pulp-platform/ara) connects to
these extensions through an adapter that queues the issued instructions until
they are committed, hands the committed ones to Ara, and maps Ara's memory
management, consistency and exception signals to the ``ext`` sub-interfaces.
With this integration Ara passes its RVV riscv-tests on an unmodified CVA6
pipeline, including tests that exercise Sv39 translation of vector accesses
across pages, page and PMP faults with ``vstart`` reporting, the coherence of
the data cache, and the killing of an offloaded store behind a faulting
scalar load.
