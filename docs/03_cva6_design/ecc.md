# ECC in the Caches and the CHERI Tag Controller

CVA6-CHERI can protect the L1 data cache (D$), the instruction cache (I$) and the CHERI tag controller's tag caches with SECDED ECC (single error correct, double error detect).
All three are HPDcache instances and rely on HPDCache ECC support.

## Configuration
- `CVA6Cfg.DcacheEccEnable` turns on ECC in the D$, the I$ and the tag controller (`ecc_en`).
  There is no separate I$ switch.
- `DcacheEccScrubberEnable` (background scrubber) is off; the scrubber configuration is not currently well tested.
- ECC requires the HPDcache `lowLatency` mode.

## What is protected
| Structure | Code |
|---|---|
| Directory (tag and state), every cache | One SECDED code per way's entry (e.g. 8 codes per set in an 8-way cache) |
| D$ data | Hsiao SECDED (72,64) per 64-bit chunk; a 128-bit capability word is two codes |
| D$ user bits (capability tags) | One SECDED code per cache line’s user row |
| I$ data | Hsiao SECDED (72,64) per 64-bit word |
| Tag-cache data (capability tags) | One Hsiao SECDED (72,64) code per 64-bit row of 64 one-bit tags |

The MSHRs, replay table, write buffer and refill FIFOs are not protected.

## Correctable errors
When a correctible error is detected, the request waits in the replay table while the error handler writes the corrected directory entry, data row and tags back to the RAMs; the request is then replayed, reading the corrected data.
D$ errors are counted in the `CSR_DCACHE` (0x7C1) counters: directory and data, correctable (and also uncorrectable), 4 bits each, saturating, clearable by writing the CSR.
I$ and tag-cache errors are not counted; they appear only on the error signals below.
For the integrated I$, D$ and tag caches, each cacheable request gets one ECC recovery attempt.
If the retry still detects an ECC error, the cache completes the request with an
error and releases its replay entry. The limit applies per request, so separate
accesses to the same faulty cell can each report an error.

## Error signals for the SoC
Each cache drives one-cycle pulses that an SoC can watch, e.g. to count errors or raise an interrupt.
Directory and data (including capability-tag) errors are ORed together.

| Module | Output | Pulses when |
|---|---|---|
| `cva6` | `dcache_ecc_cor_err_o` | A D$ error was corrected, or an uncorrectable error hit a clean line (recovered by refetching) |
| `cva6` | `dcache_ecc_unc_err_o` | A D$ request failed due to ECC, including after exhausting its retry |
| `cva6` | `icache_ecc_cor_err_o` | An I$ error triggered recovery. A failed retry returns an instruction access fault |
| `axi_tagctrl_top` | `ecc_cor_err_o` | As for the D$, in the root or leaf tag cache |
| `axi_tagctrl_top` | `ecc_unc_err_o` | As for the D$, in the root or leaf tag cache |

The D$ pair carries the same events as the `CSR_DCACHE` counters.
A pulse means an access detected the error, so the over-reporting rules below apply.
The first recoverable error pulses the correctable output. A failed D$ retry pulses the uncorrectable output.
Errors found only on eviction or flush do not pulse.
The outputs are 0 without ECC, and the `cva6` ones are 0 for non-HPDcache caches.

## Uncorrectable errors in the D$ and I$
The handling depends on where the error is and whether the line is dirty.

| Error | Clean line | Dirty line (D$ only) |
|---|---|---|
| Data or user (capability tags) | Line invalidated and refetched; transparent. Counted as *correctable*. | Line written back with the bad words as **zero** and their tags cleared, then invalidated. The request gets an error. |
| Directory | D$: the request gets an error; the line is invalidated. I$: invalidated and refetched; transparent. | The request gets an error; the line is invalidated **without write-back** (its dirty data is lost). |

If a D$ user row has an uncorrectable error, all capability tags in that row read as zero. The row-level code cannot identify which tags were affected. On Xilinx, the user row uses distributed RAM so a masked write can merge the old codeword without adding a cache cycle.

How the error reaches the core (D$):
- **Loads:** exception cause 19 (`HARDWARE_ERROR`), with `tval` set to the load address.
- **Stores:** no synchronous exception. A failed retired store is dropped, and the RV64 ECC SoC records the asynchronous failure in its RERI bank.
- **LR, SC and AMOs:** exception cause 19 (`HARDWARE_ERROR`), with `tval` 0; the AMO does not update memory and `rd` is not written. The same happens when the access gets an AXI error (`SLVERR` or `DECERR`). The RERI record holds the physical address of the access.
- **Page-table walks:** the walk stops without updating the TLB and raises an access fault of the original access type (cause 1, 5 or 7), as when the PTE access fails a PMP check. The same happens when the PTE read gets an AXI error (`SLVERR` or `DECERR`).

The I$ raises an instruction access fault for a bus error or if its ECC recovery
attempt fails.

### Uncached D-cache operation after a persistent fault

On the RV64 ECC configuration, firmware can enter uncached D-cache operation by
executing `fence iorw, iorw` to write back dirty lines, then clearing bit 0 of
`CSR_DCACHE` (0x7C1). The fence waits for the D-cache flush on this configuration.
Subsequent accesses use the uncached path, which also invalidates matching clean
lines. Leave the cache disabled until the hardware fault is addressed.

This sequence can preserve memory when a persistent single-bit data fault still
allows ECC to reconstruct every dirty word during writeback. A RERI cache-data
error code alone does not establish that condition. An uncorrectable dirty word,
an untrustworthy directory, or a writeback failure can lose committed data.
Firmware should resume only when the recovery conditions are established.
A failed retired store is reported asynchronously and its value may need to be
reconstructed by software before resuming.

Errors found while reading a dirty line for writeback generate a RERI event. Uncorrectable words are written as zeros with their tags cleared.

### RERI error reporting

The RV64 ECC simulation and Xilinx SoCs expose a single RERI record at
physical address `0x19001000`. The 4 KiB window is uncached. It supports
naturally aligned little-endian 32-bit and 64-bit MMIO. The bank implements
the critical uncorrected (UEC) subset of [RERI v1.0](https://docs.riscv.org/reference/ras-eri/_attachments/riscv-reri.pdf).

| Offset | Register | Implemented fields |
|--------|----------|--------------------|
| `0x00` | `vendor_n_imp_id` | Zero |
| `0x08` | `bank_info` | Layout 0, one record, version 1 |
| `0x10` | `valid_summary` | Summary supported in bit 0, record valid in bit 1 |
| `0x40` | `control_0` | Logging enable (bit 0), UEC signal (bits 7:6), SINV (48), SRDP (49) |
| `0x48` | `status_0` | V (0), UEC (3), PRI (5:4), MO (6), TT (10:8), AIT (15:12), RDIP (23), EC (31:24) |
| `0x50` | `addr_info_0` | Physical address when AIT is 1, virtual address when AIT is 3 |
| `0x58–0x68` | `info_0`, `suppl_info_0`, `timestamp_0` | Zero |

Reserved offsets read as zero. Unsupported control and status fields read as zero.

Logging starts enabled. To request a high-priority RAS interrupt on a new UEC,
write `0x81` to `control_0` and enable `mie[43]` and `mstatus.MIE`. The
interrupt remains pending until software acknowledges the record. It is
delivered to M-mode with interrupt cause 43 and cannot be delegated. A
second UEC of the same priority retains the first record, sets MO and clears
RDIP. A committed `HARDWARE_ERROR` exception records a UEC at PRI 1: a load
or LR with transaction type 4 (explicit read), an SC or AMO with transaction
type 5 (explicit write). It can replace an asynchronous
record at PRI 0, preserving any already-pending interrupt. A synchronous
record by itself does not raise interrupt 43. Write
`0x0003_0000_0000_0081` to acknowledge with SRDP and SINV while keeping
logging and high-priority signaling enabled. With 32-bit MMIO, write `0x3`
to the control register’s high word at offset `0x44`. An enabled hardware
event concurrent with acknowledgement can fill the newly freed record.
Writing a UEC record through `status_0` while it is invalid can exercise
the handler. The delayed error injection facility is disabled.

The bank records the following error codes in `status_0.ec`:

| EC | Source |
|----|--------|
| 1 | Hardware-error exception without a classified response |
| 3 | Uncorrectable cache data or capability-tag SRAM error |
| 5 | Uncorrectable cache directory metadata |
| 15 | Failed downstream AXI read or write response |

HPDCache sends the load error class alongside the response. CVA6 carries it
with the load exception through the scoreboard and records it when the trap
commits. A synchronous record can report the faulting virtual address if it
identifies the affected access. An LR, SC or AMO carries its error class in
the AMO response instead, and its record reports the physical address of the
access (AIT 1), since its `tval` is 0. Directory faults and ECC faults in a
different way of the indexed set omit the address. The downstream AXI
response does not identify whether the original error came from the tag
controller, memory, or another target, so EC 15 identifies the boundary at
which the failure was observed.

Asynchronous records cover failed retired stores, uncorrectable SRAM rows
read for writeback, and failed downstream writes from the writeback, write
buffer, or response-free store path. Transaction type is 5 for explicit
writes and 7 for implicit writeback or write-buffer traffic. A whole-cache
flush invalidates a corrupt directory entry without issuing a write to an
untrusted address.

Writeback uses the existing ECC containment policy: an uncorrectable data
word is written as zeros with its capability tag clear. The flush controller
still consumes the write response, including an error response, so this
reporting path does not retain a flush slot. Firmware should treat asynchronous
UECs as fatal. The record is an independent slave on the SoC AXI crossbar,
but the hart still needs a working memory path and an interruptible boundary
to service it. This implementation does not add an NMI or a recovery reset.

`verif/tests/custom/reri/reri_bank_tb.sv` checks the register and acknowledgement
behavior. `reri_irq.S` in the same directory is a standalone M-mode smoke test
for WFI, interrupt cause, both MMIO access widths, and unmapped AXI writes
and reads. The read test checks the error code from the hardware-error trap.
`reri_amo.S` sends an LR and an AMO to the same unmapped address and checks
that each traps with `HARDWARE_ERROR`, `tval` 0 and `rd` unchanged, and that
the record holds the physical address with transaction type 4 (LR) or 5 (AMO).
Build and run the smoke test with the normal RV64 ECC Verilator harness:

```sh
riscv64-unknown-elf-gcc -march=rv64imac_zicsr -mabi=lp64 -nostdlib \
  -Wl,-N,-Ttext=0x80000000 verif/tests/custom/reri/reri_irq.S -o reri_irq.elf
tohost=0x$(riscv64-unknown-elf-nm reri_irq.elf | awk '$3 == "tohost" {print $1}')
work-ver/Variane_testharness reri_irq.elf +tohost_addr="$tohost"
```

## Over-reporting
An access can fail because of a fault in data it did not ask for:
- **Directory:** every way of the set is checked, so an uncorrectable directory error in *any* way fails the access, even if it hit in another way.
- **Data:** the same word index is checked in every valid way, so an uncorrectable error in another *dirty* way of the set fails a load or a partial store.
- **Capability tags:** the tags of the whole line are checked in every valid way, so a tag error anywhere in a dirty line of the set fails a load or a partial store.

Errors in clean ways only cause a replay.

Stores follow these rules but are dropped instead of failing; AMOs follow them and fail like loads.
Only partial ones (narrower than a 64-bit ECC word) read the data RAM.
A full-word store or AMO checks only the directory, so data and tag errors never affect it, in any way.
A full-word store that hits the bad word overwrites it with a fresh code, which repairs it.
Bad words elsewhere in the line stay until a later read finds them.

## The tag controller
The tag caches are write-back HPDcaches with the same rules as the D$, so uncorrectable errors in a dirty line or a directory entry produce an error response.
The tag controller turns that into an AXI `SLVERR`:
- **Reads:** every beat of the transaction gets `SLVERR`, with the memory data and tag 0. A memory error on the beat takes precedence.
  A root-cache error stops the walk (no leaf lookup).
- **Writes:** the `B` response is `SLVERR`, overriding any memory error; the memory data is still written.
  After a root-cache read error the controller cannot tell whether a leaf exists. A write that clears tags writes the leaf; a write that sets a tag writes the root bit and a new zeroed leaf line, which may clear up to 255 other tags in that 4 KiB region. This avoids leaving a stale tag set.

In the core, `SLVERR` on a refill becomes a `HARDWARE_ERROR` exception on the load.
`SLVERR` on a write-back from the core raises no exception; with RERI it is recorded asynchronously (EC 15, transaction type 7).

Over-reporting is coarser than in the D$:
- One code covers 64 tags: 1 KiB of memory for a leaf row, 256 KiB for a root row.
  An access to any of them sees the error.
- Directory and dirty-data errors in other ways of the set fail unrelated accesses, as in the D$.
- Only the first access gets `SLVERR`.
  The row is then written back as zeros, so later reads silently return tag 0: up to 256 KiB of tags for a root row.

Errors with no reporting path are dropped:
- Root-table initialisation ignores its write responses; a failed initialisation write leaves the row unwritten.
- Flushes (`FLUSH_INVAL_ALL`) always respond without error.
- Evictions write a row with an uncorrectable error back as zeros, clearing its 64 tags.
- Error responses to eviction writes to memory are discarded.

The tag controller has no ECC counter, status bit or interrupt of its own. Besides the `ecc_cor_err_o`/`ecc_unc_err_o` pulses (see Error signals for the SoC), an uncorrectable error seen by an access reaches RERI through the `SLVERR` (EC 15).
Its configuration error output is not connected at the top level.

## Known gaps
- Stores never raise an exception for an uncorrectable error or a bus write error. With RERI (RV64 with `DcacheEccEnable`) the bank records them asynchronously and can raise interrupt 43; without it an ECC failure shows only as a `dcache_ecc_unc_err_o` pulse and a bus write error is lost.
- A directory error in a dirty line loses its data. RERI records it (EC 5) but cannot restore it. For a tag-cache leaf line, the older copy in memory can bring back a cleared tag.
- Correctable errors and all I$ errors are never recorded in RERI, and only D$ errors are counted (`CSR_DCACHE`). A failed I$ recovery raises an instruction access fault, which is not recorded.
- Tag-cache errors reach RERI only as bus errors (EC 15) on the access that saw them, with no indication that the tag controller was the source. Errors found on eviction or root-table initialisation are dropped.
- The test harness does not connect the ECC error pulses of the core or the tag controller; in simulation only the pulse monitor (`corev_apu/tb/ecc_pulse_mon.sv`) observes them.

## Testing
- `verif/tests/custom/reri/reri_stuck_bit.S` checks that a persistent D$ data bit
  fault raises `HARDWARE_ERROR` with the RERI cache-data code. It then flushes,
  disables the D-cache and verifies that both the affected and an unrelated
  dirty line can be read uncached. The test requires forcing the SRAM bit low
  continuously as described in the source.
- `verif/regress/ecc-fault-inj.sh` runs a riscv-tests benchmark (qsort by default) on the Verilator test harness with random single- and double-bit faults injected into the cache SRAMs (`HPDCACHE_FAULT_INJ`).
  It checks the error signals and the `CSR_DCACHE` counters against each other, that single faults and I$ faults are recovered, and that uncorrectable D$ and tag-cache faults end in `HARDWARE_ERROR`.
- The HPDcache testbench (`core/cache_subsystem/hpdcache/rtl/tb`) tests the caches on their own, with fault injection (`CONF_HPDCACHE_TEST_FAULT_INJ`).
