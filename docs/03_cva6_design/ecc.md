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
When a correctable error is detected, the request waits in the replay table while the error handler writes the corrected directory entry, data row and tags back to the RAMs; the request is then replayed, reading the corrected data.
D$ errors are counted in the `CSR_DCACHE` (0x7C1) counters: directory and data, correctable (and also uncorrectable), 4 bits each, saturating, clearable by writing the CSR.
I$ and tag-cache errors are not counted; they appear only on the error signals below.
A permanent fault that keeps producing correctable errors replays the request forever (livelock).

## Error signals for the SoC
Each cache drives one-cycle pulses that an SoC can watch, e.g. to count errors or raise an interrupt.
Directory and data (including capability-tag) errors are ORed together.

| Module | Output | Pulses when |
|---|---|---|
| `cva6` | `dcache_ecc_cor_err_o` | A D$ error was corrected, or an uncorrectable error hit a clean line (recovered by refetching) |
| `cva6` | `dcache_ecc_unc_err_o` | A D$ error could not be recovered (dirty data or directory) |
| `cva6` | `icache_ecc_cor_err_o` | An I$ error was detected; the I$ is read-only, so every error is recovered and there is no uncorrectable output |
| `axi_tagctrl_top` | `ecc_cor_err_o` | As for the D$, in the root or leaf tag cache |
| `axi_tagctrl_top` | `ecc_unc_err_o` | As for the D$, in the root or leaf tag cache |

The D$ pair carries the same events as the `CSR_DCACHE` counters.
A pulse means an access detected the error, so the over-reporting rules below apply.
A permanent correctable fault pulses on every replay.
Errors found only on eviction or flush do not pulse.
The outputs are 0 without ECC, and the `cva6` ones are 0 for non-HPDcache caches.

## Uncorrectable errors in the D$ and I$
The handling depends on where the error is and whether the line is dirty.

| Error | Clean line | Dirty line (D$ only) |
|---|---|---|
| Data or user (capability tags) | Line invalidated and refetched; transparent. Counted as *correctable*. | Line written back with the bad words as **zero** and their tags cleared, then invalidated. The request gets an error. |
| Directory | D$: the request gets an error; the line is invalidated. I$: invalidated and refetched; transparent. | The request gets an error; the line is invalidated **without write-back** (its dirty data is lost). |

If a D$ user row has an uncorrectable error, all capability tags in that row read as zero, as the row-level code cannot identify which tags were affected.

How the error reaches the core (D$):
- **Loads:** exception cause 19 (`HARDWARE_ERROR`), with `tval` set to the load address.
- **Stores:** no exception. The store is **dropped silently**; only the CSR counter and `dcache_ecc_unc_err_o` record it.
- **LR, SC and AMOs:** exception cause 19 (`HARDWARE_ERROR`), with `tval` 0; the AMO does not update memory and `rd` is not written. The same happens when the access gets an AXI error (`SLVERR` or `DECERR`). The physical address of the access travels with the response (`amo_resp_t.addr`) for a future RAS error record (RERI `addr_info`), but is not reported yet.
- **Page-table walks:** the walk stops without updating the TLB and raises an access fault of the original access type (cause 1, 5 or 7), as when the PTE access fails a PMP check. The same happens when the PTE read gets an AXI error (`SLVERR` or `DECERR`).

The I$ only raises instruction access faults for bus errors; ECC errors in the I$ are always recovered by refetching.

Errors found when a dirty line is evicted or flushed are not reported: the bad words are written to memory as zeros with no exception or count.

### Over-reporting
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
`SLVERR` on a write-back from the core is ignored, so tag write errors never reach the core.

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

The tag controller has no ECC counter, status bit or interrupt; its only report is the `ecc_cor_err_o`/`ecc_unc_err_o` pulses (see Error signals for the SoC).
Its configuration error output is not connected at the top level.

## Known gaps
- Stores do not report uncorrectable errors.
- No error address is logged: loads report the virtual address in `tval`, AMOs report none.
- A directory error in a dirty line loses its data; for a tag-cache leaf line, the older copy in memory can bring back a cleared tag.
- I$ and tag-cache correctable or uncorrectable errors are not counted in a CSR, and there is no error interrupt; the SoC must watch the error signals.
- A permanent correctable fault livelocks the request.

## Experimental critical-word-first refills

The ECC configuration can enable critical-word-first independently for the I-cache, D-cache and
root/leaf tag caches with the Verilog build defines `CVA6_ICACHE_CRITICAL_WORD_FIRST`,
`CVA6_DCACHE_CRITICAL_WORD_FIRST` and `CVA6_TAG_CACHE_CRITICAL_WORD_FIRST`.
For Verilator, combine them with `+` in the Makefile's `defines` argument.
Enable these options on a memory path that supports AXI WRAP reads.

Eligible demand refills start on the access chunk containing the requested word.
On a 64-bit bus a CHERI capability takes two beats, and both beats must arrive before the
load can complete. The writable caches keep their normal buffered line fill and can return a
clean load early. Store misses keep the existing buffered response.

An early load sees bus errors in its requested chunk. A later refill error prevents installation
of the line, so a subsequent access refetches it. The early load can already have completed
when that later error arrives.

## Testing
- `verif/regress/ecc-fault-inj.sh` runs a riscv-tests benchmark (qsort by default) on the Verilator test harness with random single- and double-bit faults injected into the cache SRAMs (`HPDCACHE_FAULT_INJ`).
  It checks the error signals and the `CSR_DCACHE` counters against each other, that single faults and I$ faults are recovered, and that uncorrectable D$ and tag-cache faults end in `HARDWARE_ERROR`.
- The HPDcache testbench (`core/cache_subsystem/hpdcache/rtl/tb`) tests the caches on their own, with fault injection (`CONF_HPDCACHE_TEST_FAULT_INJ`).
