#**************************************************************************
#*                                                                        *
#*                                 OCaml                                  *
#*                                                                        *
#*   All rights reserved.  This file is distributed under the terms of    *
#*   the GNU Lesser General Public License version 2.1, with the          *
#*   special exception on linking described in the file LICENSE.          *
#*                                                                        *
#**************************************************************************

# CodSpeed benchmarks, built with the compiler installed in ../_install by
# `make install` (or with OCAMLOPT).
#
#   make -C bench          builds the benchmarks
#   make -C bench run      runs each benchmark once, to check it
#
# Under the CodSpeed runner, `make -C bench run` measures the benchmarks:
#   codspeed run --mode simulation -- make -C bench run
#   codspeed run --mode walltime -- make -C bench run
# The arguments in BENCH_FILTER select the benchmarks by name.

ROOTDIR := $(abspath $(CURDIR)/..)
OCAMLOPT ?= $(ROOTDIR)/_install/bin/ocamlopt.opt
OCAMLOPTFLAGS ?= -g
BENCHMARKS ?= bench_runtime bench_oxcaml bench_libraries bench_compiler
BENCH_FILTER ?=

BUILD := _build
OCAML_CC := $(shell $(OCAMLOPT) -config-var c_compiler)
OCAML_WHERE := $(shell $(OCAMLOPT) -where)
INSTRUMENT_HOOKS := codspeed/instrument-hooks

# Warnings of the generated instrument-hooks library are harmless.
INSTRUMENT_HOOKS_CFLAGS := -Wno-maybe-uninitialized -Wno-unused-variable \
  -Wno-unused-parameter -Wno-unused-but-set-variable -Wno-type-limits \
  -Wno-format -Wno-format-security
CFLAGS := -O2 -fPIC -I$(OCAML_WHERE) -I$(INSTRUMENT_HOOKS)/includes

CODSPEED := $(BUILD)/core.o $(BUILD)/codspeed_stubs.o $(BUILD)/codspeed.cmx
EXES := $(BENCHMARKS:%=$(BUILD)/%.exe)

.PHONY: all run clean
.SECONDARY:
all: $(EXES)

# Each benchmark runs in its own process, so that the state a benchmark
# leaves behind (such as memory the compiler retains) cannot affect others.
run: $(EXES)
	@for exe in $(EXES); do \
	  for uri in $$($$exe --list $(BENCH_FILTER)); do \
	    $$exe "$$uri" || exit 1; \
	  done; \
	done

clean:
	rm -rf $(BUILD)

$(BUILD):
	mkdir -p $@

$(INSTRUMENT_HOOKS)/dist/core.c:
	@echo "Missing $@: run git submodule update --init $(INSTRUMENT_HOOKS)"
	@false

$(BUILD)/core.o: $(INSTRUMENT_HOOKS)/dist/core.c | $(BUILD)
	$(OCAML_CC) $(CFLAGS) $(INSTRUMENT_HOOKS_CFLAGS) -c $< -o $@

$(BUILD)/codspeed_stubs.o: codspeed/codspeed_stubs.c \
  $(INSTRUMENT_HOOKS)/dist/core.c | $(BUILD)
	$(OCAML_CC) $(CFLAGS) -c $< -o $@

# OCaml sources are compiled from the root of the repository: benchmarks are
# identified by the path of their source file there.
COMPILE = cd $(ROOTDIR) && $(OCAMLOPT) $(OCAMLOPTFLAGS) -I $(CURDIR)/$(BUILD)

$(BUILD)/codspeed.cmi: codspeed/codspeed.mli | $(BUILD)
	$(COMPILE) -c -o $(CURDIR)/$@ bench/$<

$(BUILD)/codspeed.cmx: codspeed/codspeed.ml $(BUILD)/codspeed.cmi
	$(COMPILE) -c -o $(CURDIR)/$@ bench/$<

$(BUILD)/%.cmx: runtime/%.ml $(BUILD)/codspeed.cmx
	$(COMPILE) -c -o $(CURDIR)/$@ bench/$<

COMPILER_LIBS = -I +compiler-libs -I +unix

$(BUILD)/bench_compiler.cmx: compiler/bench_compiler.ml $(BUILD)/codspeed.cmx
	$(COMPILE) $(COMPILER_LIBS) -c -o $(CURDIR)/$@ bench/$<

# Real libraries vendored in the repository, built from their sources at -O3,
# as Jane Street builds its programs. The modules of a library are listed so
# that every implementation comes after those whose .cmx it reads.
LIBRARY_FLAGS = $(OCAMLOPTFLAGS) -O3 -w -a -alert -all
OWEE_FILES := unix_intf.ml owee_buf.mli owee_buf.ml owee_form.mli \
  owee_form.ml owee_debug_line.mli owee_debug_line.ml owee_interval_map.mli \
  owee_interval_map.ml owee_elf_relocation.mli owee_elf_relocation.ml \
  owee_elf.mli owee_elf.ml
MEMTRACE_FILES := buf.mli buf.ml geometric_sampler.mli geometric_sampler.ml \
  backtrace_codec.mli backtrace_codec.ml location_codec.mli \
  location_codec.ml trace.mli trace.ml memprof_tracer.mli memprof_tracer.ml \
  memtrace.mli memtrace.ml

$(BUILD)/owee/owee.cmxa: $(OWEE_FILES:%=$(ROOTDIR)/external/owee/%) | $(BUILD)
	mkdir -p $(@D)
	cp $^ $(@D)
	cd $(@D) && $(OCAMLOPT) $(LIBRARY_FLAGS) -a -o owee.cmxa $(OWEE_FILES)

$(BUILD)/owee_stubs.o: $(ROOTDIR)/external/owee/owee_stubs.c | $(BUILD)
	$(OCAML_CC) $(CFLAGS) -c $< -o $@

$(BUILD)/memtrace/memtrace.cmxa: \
  $(MEMTRACE_FILES:%=$(ROOTDIR)/external/memtrace/src/%) | $(BUILD)
	mkdir -p $(@D)
	cp $^ $(@D)
	cd $(@D) && $(OCAMLOPT) $(LIBRARY_FLAGS) -I +unix -a -o memtrace.cmxa \
	  $(MEMTRACE_FILES)

# The ELF object read by the owee benchmarks: the instrument-hooks library,
# which is pinned, so that the input does not change with the compiler.
$(BUILD)/elf_input.o: $(INSTRUMENT_HOOKS)/dist/core.c | $(BUILD)
	$(OCAML_CC) $(CFLAGS) $(INSTRUMENT_HOOKS_CFLAGS) -g -c $< -o $@

LIBRARIES = -I $(CURDIR)/$(BUILD)/owee -I $(CURDIR)/$(BUILD)/memtrace \
  -I +unix -I +str

$(BUILD)/bench_libraries.cmx: runtime/bench_libraries.ml \
  $(BUILD)/codspeed.cmx $(BUILD)/owee/owee.cmxa $(BUILD)/memtrace/memtrace.cmxa
	$(COMPILE) -O3 $(LIBRARIES) -c -o $(CURDIR)/$@ bench/$<

$(BUILD)/bench_libraries.exe: $(BUILD)/bench_libraries.cmx $(CODSPEED) \
  $(BUILD)/owee_stubs.o $(BUILD)/elf_input.o
	$(OCAMLOPT) $(OCAMLOPTFLAGS) $(LIBRARIES) -o $@ unix.cmxa str.cmxa \
	  $(BUILD)/owee/owee.cmxa $(BUILD)/owee_stubs.o \
	  $(BUILD)/memtrace/memtrace.cmxa $(CODSPEED) $<

$(BUILD)/%.exe: $(BUILD)/%.cmx $(CODSPEED)
	$(OCAMLOPT) $(OCAMLOPTFLAGS) -o $@ $(CODSPEED) $<

$(BUILD)/bench_compiler.exe: $(BUILD)/bench_compiler.cmx $(CODSPEED)
	$(OCAMLOPT) $(OCAMLOPTFLAGS) $(COMPILER_LIBS) -o $@ unix.cmxa \
	  ocamlcommon.cmxa ocamlfrontend.cmxa ocamloptcomp.cmxa $(CODSPEED) $<
