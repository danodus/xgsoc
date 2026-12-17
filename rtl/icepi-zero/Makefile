YOSYS := $(OSS_CAD_SUITE_PATH)yosys
ECPPACK := $(OSS_CAD_SUITE_PATH)ecppack
NEXTPNR := $(OSS_CAD_SUITE_PATH)nextpnr-ecp5
OPENFPGALOADER := $(OSS_CAD_SUITE_PATH)openFPGALoader

VIDEO = vga
CONF = bvgkma

# 12 25 45 85
DEVICE := 25k
PACKAGE := CABGA256

PIN_DEF := icepi-zero.lpf
TOP_MODULE = icepi_zero_top
TOP_MODULE_FILE = $(TOP_MODULE).sv

FIRMWARE_DIR ?= ../../src/firmware

SRC = \
  $(TOP_MODULE_FILE) \
  pll_main.v \
  ../soc_top.sv \
  ../prom.v \
  ../cache_controller.sv \
  ../sdram_controller.sv \
  ../ps2kbd.v \
  ../ps2mouse.v \
  ../uart_rx.v \
  ../uart_tx.v \
  ../spi.v \
  ../riscv/rv32.sv \
  ../video.v \
  ../fb_expand.sv \
  ../rgb565_to_rgb888.sv \
  ../bram32bit.v \
  ../lattice/ecp5pll.sv \
  ../bram_true2p_2clk.v \
  ../vqueue.v \
  ../../external/graphite/rtl/graphite.sv \
  ../../external/graphite/rtl/graphite_command_processor.sv \
  ../../external/graphite/rtl/graphite_rasterizer.v \
  ../../external/graphite/rtl/reciprocal_lerp.v \
  ../../external/graphite/rtl/reciprocal_lut.v

DEFINES =

# CPU clock. NORMAL is 25 MHz. FAST is 50 MHz.
# SDRAM stays at 100 MHz and the USB clock stays at 60 MHz.
SPEED ?= NORMAL
ifeq ($(SPEED),FAST)
  DEFINES += -DFAST
else ifneq ($(SPEED),NORMAL)
  $(error SPEED must be NORMAL or FAST)
endif

ifneq (,$(findstring v,$(CONF)))
  DEFINES += -DVIDEO -DHDMI

  DEFINES += -DVIDEO_FB

  ifneq (,$(findstring g,$(CONF)))
    DEFINES += -DVIDEO_GRAPHITE
  endif

  ifeq ($(VIDEO),qvga)
  $(error VIDEO=qvga was removed; build VIDEO=vga and set the ZOOM register)
  endif

  ifeq ($(VIDEO),vga)
  DEFINES += -DVIDEO_VGA
  endif

  ifeq ($(VIDEO),720p)
  DEFINES += -DVIDEO_720P
  endif

  ifeq ($(VIDEO),1080p)
  DEFINES += -DVIDEO_1080P
  endif

  SRC += \
    ../hdmi_av.sv \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_audio_clk_gen.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_audio_clock_regeneration_packet.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_audio_info_frame.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_audio_sample_packet.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_auxiliary_video_information_info_frame.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_packet_assembler.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_packet_picker.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_serializer_ecp5.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_source_product_description_info_frame.v \
    ../../external/ecp5_hdmi_audio_video/rtl/hdmi_tmds_channel.v

endif

# USB host uses the PS/2 sockets. 'U' is both connectors. 'u' is connector 0
# only, so a PS/2 mouse can stay on connector 1. 'U' wins if both are set.
ifneq (,$(findstring U,$(CONF)))
  DEFINES += -DUSB -DUSB_DUAL
  SRC += ../usb/phy.v ../usb/regs.v ../usb/sie.v
else ifneq (,$(findstring u,$(CONF)))
  DEFINES += -DUSB
  SRC += ../usb/phy.v ../usb/regs.v ../usb/sie.v
  ifneq (,$(findstring m,$(CONF)))
    DEFINES += -DPS2_MOUSE
  endif
else
  ifneq (,$(findstring k,$(CONF)))
    DEFINES += -DPS2_KBD
  endif

  ifneq (,$(findstring m,$(CONF)))
    DEFINES += -DPS2_MOUSE
  endif
endif

ifneq (,$(findstring v,$(CONF)))
ifneq (,$(findstring a,$(CONF)))
  DEFINES += -DAUDIO
  SRC += ../pcm_fifo.sv
endif
endif

# C extension. RVC=1 (default) is RV32IMFC. RVC=0 is RV32IMF: compressed
# encodings are illegal and instruction addresses are word-aligned.
RVC ?= 1
ifeq ($(RVC),0)
  DEFINES += -DNO_RVC
endif

all: firmware top.bin

clean:
	rm -f *.hex *.asc *.json *.bin *.log

firmware:
	make -C $(FIRMWARE_DIR)
	cp $(FIRMWARE_DIR)/firmware.hex .

# The CPU files are pulled in by `include from rv32.sv, so list them too.
top.json: $(SRC) $(wildcard ../riscv/*.sv)
	$(YOSYS) -ql top.log -p 'verilog_defines $(DEFINES) ; read_verilog -sv $(SRC); synth_ecp5 -top $(TOP_MODULE) -json top.json -abc9'

# Placement is seed dependent and the margin is thin (CPU 25 or 50 MHz, SDRAM 100 MHz).
# A fixed seed makes the build reproducible. After any RTL change the seed may
# need to be swept again: make SEED=<n>, or SEED=random for a random seed.
SEED ?= random
ifeq ($(SEED),random)
  SEED_OPT = --randomize-seed
else
  SEED_OPT = --seed $(SEED)
endif

top.asc: top.json $(PIN_DEF)
	$(NEXTPNR) -l top_nextpnr.log --$(DEVICE) --package $(PACKAGE) --json top.json --lpf $(PIN_DEF) --textcfg top.asc $(SEED_OPT) --timing-allow-fail

top.bin: top.asc
	$(ECPPACK) --compress --input top.asc --bit top.bin

prog: firmware top.bin
	$(OPENFPGALOADER) -cft231X --pins=7:3:5:6 top.bin

flash: firmware top.bin
	$(OPENFPGALOADER) -cft231X --pins=7:3:5:6 top.bin --write-flash

.PHONY: all prog flash firmware
