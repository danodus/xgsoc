PROGRAM = ../../src/test_graphite/program.hex

VERILATOR = verilator

LDFLAGS := -LDFLAGS "$(shell sdl2-config --libs)"
CFLAGS := -CFLAGS "-std=c++14 $(shell sdl2-config --cflags)"

FIRMWARE_DIR ?= ../../src/firmware

# C extension. RVC=1 (default) matches an XGSoC build. RVC=0 matches XGStation.
RVC ?= 1
ifeq ($(RVC),0)
  RVC_DEF = -DNO_RVC
endif

SRC = bram32bit.v \
	prom.v \
	uart_tx.v \
	uart_rx.v \
	bram_true2p_2clk.v \
	ps2kbd.v \
	ps2mouse.v \
	spi.v \
	cache_controller.sv \
	sdram_controller.sv \
	soc_top.sv \
	video.v \
	fb_expand.sv \
	vqueue.v \
	rgb565_to_rgb888.sv \
  	rv32.sv \
	graphite.sv \
	graphite_command_processor.sv \
	graphite_rasterizer.v \
	reciprocal_lerp.v \
	reciprocal_lut.v \
	usb/phy.v \
	usb/regs.v \
	usb/sie.v

all: sim

clean:
	rm -rf obj_dir obj_tb_sdram obj_tb_clear
	rm -f firmware.hex
	rm -f program.hex

firmware:
	make -C $(FIRMWARE_DIR)
	ln -f -s $(FIRMWARE_DIR)/firmware.hex .

sim: top.sv sim_main.cpp sdram_model.h $(PROGRAM)
	$(VERILATOR) -cc --exe $(CFLAGS) $(LDFLAGS) --trace --top-module top -DVIDEO -DVIDEO_FB -DVIDEO_GRAPHITE $(RVC_DEF) top.sv sdl_ps2.cpp sim_main.cpp -I.. -I../riscv -I../usb -I../../external/graphite/rtl $(SRC) -Wno-PINMISSING -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-TIMESCALEMOD -Wno-NULLPORT -Wno-MULTIDRIVEN -Wno-UNOPTFLAT
	$(MAKE) -j 4 -C obj_dir -f Vtop.mk

run: firmware sim
	ln -f -s $(PROGRAM) .
	obj_dir/Vtop

# Randomized test of the SDRAM controller alone (see tb_sdram.cpp).
test_sdram: ../sdram_controller.sv tb_sdram.cpp sdram_model.h
	$(VERILATOR) -cc --exe --build -j 4 --top-module sdram_controller -Mdir obj_tb_sdram -CFLAGS "-std=c++17 -O2" -I. ../sdram_controller.sv tb_sdram.cpp -Wno-fatal
	obj_tb_sdram/Vsdram_controller

# One VGA frame after the cube has painted something, then exit.
dump: firmware sim
	ln -f -s $(PROGRAM) .
	obj_dir/Vtop --headless

# Command-processor clear beats plus the cache line-install path.
test_clear:
	$(VERILATOR) -cc --exe --build -j 4 --top-module tb_fast_clear -Mdir obj_tb_clear \
		-CFLAGS "-std=c++17 -O2" \
		-I.. -I../../external/graphite/rtl \
		tb_fast_clear.sv tb_fast_clear.cpp \
		../cache_controller.sv ../bram32bit.v ../bram_true2p_2clk.v \
		../../external/graphite/rtl/graphite_command_processor.sv \
		-Wno-PINMISSING -Wno-UNUSED -Wno-UNUSEDSIGNAL -Wno-WIDTH -Wno-TIMESCALEMOD
	obj_tb_clear/Vtb_fast_clear

.PHONY: all clean firmware sim run dump test_sdram test_clear
