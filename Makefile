FILES = $(shell find source_files/hdl -name "*.vhdl") $(shell find source_files/hdl -name "*.vhd")
BUILD_DIR = ./build

RED = \033[31m
GREEN = \033[32m
YELLOW = \033[33m
BLUE = \033[34m
RESET = \033[0m

TOP_LEVEL = top_test
TOP_LEVEL_SYNTH = space_mri_top

CCF ?= evb.ccf
USE_DUMMY_ACC ?= false

PRFLAGS += -ccf gatemate.ccf -cCP +uCIO
GHDL_FLAGS = -fsynopsys --std=08 -frelaxed --workdir=$(BUILD_DIR) 

all:
  # analyze vhdl
	$(MAKE) analyze
	
  # Synthesize
	$(MAKE) synth_vhdl
	$(MAKE) impl

analyze:
	ghdl -i $(GHDL_FLAGS) $(FILES) 
	ghdl -m -f $(GHDL_FLAGS) $(TOP_LEVEL_SYNTH) 

synth_vhdl: $(VHDL_SRC)
	yosys -v 2 -m ghdl -p 'ghdl --warn-no-binding -C --workdir=$(BUILD_DIR) -fsynopsys --std=08 -frelaxed -gLED_ACTIVE_LOW=true -gUSE_DUMMY_ACC=$(USE_DUMMY_ACC) $(TOP_LEVEL_SYNTH); synth_gatemate -luttree -nomx8 -vlog $(BUILD_DIR)/synth.v; write_json $(BUILD_DIR)/netlist.json; stat'

stats: 
	$(MAKE) analyze

	yosys -m ghdl -p "ghdl --warn-no-binding -C --workdir=$(BUILD_DIR) -fsynopsys --std=08 -frelaxed -gLED_ACTIVE_LOW=true -gUSE_DUMMY_ACC=$(USE_DUMMY_ACC) $(TOP_LEVEL_SYNTH); \
	synth_gatemate -noflatten -nomx8 -vlog $(BUILD_DIR)/synth.v; \
	stat -top $(TOP_LEVEL_SYNTH)"

risa:
	$(MAKE) all CCF=risa.ccf

evb:
	$(MAKE) all CCF=evb.ccf

olimex:
	$(MAKE) all CCF=olimex_space_mri_top.ccf

olimex-dummy:
	$(MAKE) all CCF=olimex_space_mri_top.ccf USE_DUMMY_ACC=true

impl:
	nextpnr-himbaechel --device=CCGM1A1 --vopt fpga_mode=speed --vopt time_mode=best --json $(BUILD_DIR)/netlist.json -o ccf=$(CCF) \
	--router router2 --vopt allow-unconstrained --parallel-refine --report timing.json \
	--threads 12 -o out=$(BUILD_DIR)/impl.txt \
	--placer heap \
	--freq 10 --tmg-ripup

	gmpack $(BUILD_DIR)/impl.txt $(BUILD_DIR)/config_00.cfg.bit

burn-evb:
	openFPGALoader $(OFLFLAGS) -b gatemate_evb_spi -f --verify $(BUILD_DIR)/config_00.cfg.bit

load-evb:
	openFPGALoader $(OFLFLAGS) -b gatemate_evb_spi --verify $(BUILD_DIR)/config_00.cfg.bit

burn-olimex:
	openFPGALoader $(OFLFLAGS) -b olimex_gatemateevb -f --verify $(BUILD_DIR)/config_00.cfg.bit

load-olimex:
	openFPGALoader $(OFLFLAGS) -b olimex_gatemateevb --verify $(BUILD_DIR)/config_00.cfg.bit

burn-risa:
	openFPGALoader -c gatemate_pgm -f --verify $(BUILD_DIR)/config_00.cfg.bit

load-risa:
	openFPGALoader -c gatemate_pgm --verify $(BUILD_DIR)/config_00.cfg.bit

elaborate:
	ghdl -e $(GHDL_FLAGS) $(TOP_LEVEL)

run:
	@echo -e "$(GREEN)"
	ghdl -r $(GHDL_FLAGS)  $(TOP_LEVEL) --max-stack-alloc=1024 --wave=$(BUILD_DIR)/waveform.ghw --vcd=$(BUILD_DIR)/waveform.vcd
	@echo -e "$(RESET)"

sim:
	ghdl -i $(GHDL_FLAGS) $(FILES)
	ghdl -m $(GHDL_FLAGS) $(TOP_LEVEL)
	make elaborate
	make run
	make clean

clean:
	rm -rf result.asc result.bin synth.json $(BUILD_DIR)/*.o *.cf *.o

.PHONY: sim
