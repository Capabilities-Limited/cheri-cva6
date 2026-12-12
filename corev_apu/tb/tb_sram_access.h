// Copyright 2026 Capabilities Limited.
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
//
// Access to the contents of the test harness's main memory (i_sram) from the C++ testbenches.
//
// The memory model (common/local/util/sram.sv) is made of 64-bit wide cuts: with a bus wider than
// 64 bits, consecutive 64-bit words of the address space are in consecutive cuts (word i is word
// i / cuts of cut i % cuts). The number of cuts is found at compile time from the members that
// Verilator generates.

#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <type_traits>

#define TB_SRAM_CUT(k)                                                                             \
  ariane_testharness__DOT__i_sram__DOT__gen_cut__BRA__##k##__KET____DOT__i_tc_sram_wrapper__DOT__i_tc_sram__DOT__sram

#define TB_SRAM_HAS_CUT(k)                                                                         \
  template <typename T, typename = void> struct tb_sram_has_cut##k : std::false_type {};          \
  template <typename T>                                                                            \
  struct tb_sram_has_cut##k<T, std::void_t<decltype(&T::TB_SRAM_CUT(k))>> : std::true_type {};
TB_SRAM_HAS_CUT(1)
TB_SRAM_HAS_CUT(2)
TB_SRAM_HAS_CUT(3)
#undef TB_SRAM_HAS_CUT

// Number of 64-bit cuts of the memory (1, 2 or 4)
template <typename R> constexpr size_t tb_sram_cuts() {
  return tb_sram_has_cut3<R>::value ? 4 : tb_sram_has_cut1<R>::value ? 2 : 1;
}

#if (VERILATOR_VERSION_INTEGER >= 5000000)
#define TB_SRAM_STORAGE(r, k) ((r)->TB_SRAM_CUT(k).m_storage)
#else
#define TB_SRAM_STORAGE(r, k) ((r)->TB_SRAM_CUT(k))
#endif

// Number of 64-bit words of each cut
template <typename R> size_t tb_sram_cut_words(R *r) {
  return sizeof(TB_SRAM_STORAGE(r, 0)) / sizeof(TB_SRAM_STORAGE(r, 0)[0]);
}

template <typename R> void tb_sram_store(R *r, size_t cut, size_t word, uint64_t v) {
  if constexpr (tb_sram_cuts<R>() >= 4) {
    if (cut == 3) { TB_SRAM_STORAGE(r, 3)[word] = v; return; }
    if (cut == 2) { TB_SRAM_STORAGE(r, 2)[word] = v; return; }
  }
  if constexpr (tb_sram_cuts<R>() >= 2) {
    if (cut == 1) { TB_SRAM_STORAGE(r, 1)[word] = v; return; }
  }
  TB_SRAM_STORAGE(r, 0)[word] = v;
}

// Writes bytes (a multiple of 8) at the start of the memory
template <typename R> void tb_sram_load(R *r, const void *buf, size_t bytes) {
  constexpr size_t cuts = tb_sram_cuts<R>();
  const size_t words = bytes / 8, max_words = cuts * tb_sram_cut_words(r);
  for (size_t i = 0; i < words && i < max_words; i++) {
    uint64_t v;
    memcpy(&v, static_cast<const uint8_t *>(buf) + 8 * i, 8);
    tb_sram_store(r, i % cuts, i / cuts, v);
  }
}

template <typename R> void tb_sram_clear(R *r) {
  constexpr size_t cuts = tb_sram_cuts<R>();
  const size_t words = tb_sram_cut_words(r);
  for (size_t c = 0; c < cuts; c++)
    for (size_t w = 0; w < words; w++)
      tb_sram_store(r, c, w, 0);
}
