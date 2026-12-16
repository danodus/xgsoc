# USB host simulation: PHY + REGS + SIE against a behavioural device.
#
#   make OSS_CAD_SUITE_PATH=/path/to/oss-cad-suite/bin/ test
#
# phy.v, regs.v and sie.v use signals before declaring them, which Yosys
# accepts and Icarus does not, so each is flattened through Yosys first.
# DIFF_RX=0 exercises the single-ended receiver (IcePi Zero), DIFF_RX=1 the
# differential one (ULX3S).

YOSYS    := $(OSS_CAD_SUITE_PATH)yosys
IVERILOG := $(OSS_CAD_SUITE_PATH)iverilog
VVP      := $(OSS_CAD_SUITE_PATH)vvp

DIFF_RX ?= 0
BUILD   := build_diff$(DIFF_RX)

.PHONY: test run clean

$(BUILD)/phy_flat.v: ../phy.v
	@mkdir -p $(BUILD)
	$(YOSYS) -q -p "read_verilog -sv ../phy.v; chparam -set DIFF_RX $(DIFF_RX) PHY; \
	  hierarchy -top PHY; proc; opt_clean; rename -top PHY; write_verilog -noattr $@"

$(BUILD)/regs_flat.v: ../regs.v ../sie.v ../../bram_true2p_2clk.v
	@mkdir -p $(BUILD)
	$(YOSYS) -q -p "read_verilog -sv ../regs.v ../sie.v ../../bram_true2p_2clk.v; \
	  hierarchy -top REGS; proc; opt_clean; write_verilog -noattr $@"

# One run: make run LSV=1 SKEWV=30 NOISEV=0 FGAP=16 STRB=1
run: $(BUILD)/phy_flat.v $(BUILD)/regs_flat.v tb_usb_host.v
	$(IVERILOG) -g2012 -DLSV=$(or $(LSV),0) -DSKEWV=$(or $(SKEWV),0) \
	  -DNOISEV=$(or $(NOISEV),0) -DFGAP=$(or $(FGAP),16) -DSTRB=$(or $(STRB),1) -o $(BUILD)/sim.vvp \
	  tb_usb_host.v $(BUILD)/phy_flat.v $(BUILD)/regs_flat.v
	$(VVP) $(BUILD)/sim.vvp | grep -E "PASS|FAIL"

# Full matrix, single-ended and differential receivers. Any FAIL stops the run.
test:
	@set -e; for d in 0 1; do \
	  for cfg in "0 0 0" "0 8 0" "0 25 1" "1 0 0" "1 30 0" "1 100 1"; do \
	    set -- $$cfg; \
	    out=$$($(MAKE) -s run DIFF_RX=$$d LSV=$$1 SKEWV=$$2 NOISEV=$$3); \
	    echo "DIFF_RX=$$d $$out"; \
	    case "$$out" in *PASS*) ;; *) exit 1;; esac; \
	  done; \
	done

clean:
	rm -rf build_diff0 build_diff1
