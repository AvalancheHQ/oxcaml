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
BENCHMARKS ?= bench_runtime bench_oxcaml bench_compiler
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

$(BUILD)/%.exe: $(BUILD)/%.cmx $(CODSPEED)
	$(OCAMLOPT) $(OCAMLOPTFLAGS) -o $@ $(CODSPEED) $<

$(BUILD)/bench_compiler.exe: $(BUILD)/bench_compiler.cmx $(CODSPEED)
	$(OCAMLOPT) $(OCAMLOPTFLAGS) $(COMPILER_LIBS) -o $@ unix.cmxa \
	  ocamlcommon.cmxa ocamlfrontend.cmxa ocamloptcomp.cmxa $(CODSPEED) $<
