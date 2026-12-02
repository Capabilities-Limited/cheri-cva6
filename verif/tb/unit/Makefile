VERILATOR ?= verilator
ROOT := ../../..
BUILD_ROOT ?= .build
TARGET_CFG ?= cv64a6_imafdczcheri_sv39
# Packages the trigger module needs, in the order of core/Flist.cva6
TM_SRCS := $(ROOT)/core/cvfpu/src/fpnew_pkg.sv \
           $(ROOT)/core/include/config_pkg.sv \
           $(ROOT)/core/include/$(TARGET_CFG)_config_pkg.sv \
           $(ROOT)/core/include/riscv_pkg.sv \
           $(ROOT)/core/include/cva6_cheri_pkg.sv \
           $(ROOT)/core/include/ariane_pkg.sv \
           $(ROOT)/core/include/build_config_pkg.sv \
           $(ROOT)/core/include/triggers_pkg.sv \
           $(ROOT)/core/trigger_module.sv
TESTS := $(patsubst %.sv,%,$(notdir $(wildcard *_test.sv)))

.PHONY: all clean $(TESTS)

all: $(TESTS)

trigger_loadaddr_test:
	mkdir -p $(BUILD_ROOT)
	$(VERILATOR) --binary --assert --timing -Wno-fatal -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-MULTIDRIVEN --top-module $@ --Mdir $(BUILD_ROOT)/$@ $(TM_SRCS) $@.sv
	$(BUILD_ROOT)/$@/V$@

trigger_dmode_test:
	mkdir -p $(BUILD_ROOT)
	$(VERILATOR) --binary --assert --timing -Wno-fatal -Wno-WIDTHTRUNC -Wno-WIDTHEXPAND -Wno-MULTIDRIVEN --top-module $@ --Mdir $(BUILD_ROOT)/$@ $(TM_SRCS) $@.sv
	$(BUILD_ROOT)/$@/V$@

trigger_napot_test:
	mkdir -p $(BUILD_ROOT)
	$(VERILATOR) --binary --assert --timing --top-module $@ --Mdir $(BUILD_ROOT)/$@ $(ROOT)/core/include/triggers_pkg.sv $@.sv
	$(BUILD_ROOT)/$@/V$@

clean:
	rm -rf $(BUILD_ROOT)
