# NovaC build (D-002).
#
#   make                 build the compiler: build/release-<cc>/ncc
#   make test            build with sanitizers and run every test suite
#   make test-all        `make test` with both CC=gcc and CC=clang
#   make test LIBNOVAC_SRC=../libnovac   also test x86_64-novaris against LibNovaC
#   make check-docs      documentation consistency checks
#   make novarisos-test NOVARISOS_SRC=../novarisos   boot NovarisOS with NovaC kernel modules
#   make fuzz            build the libFuzzer harness (Clang only)
#   make fuzz-run FUZZ_SECONDS=1800   run it on the test corpus
#   make install         install ncc and its library under $(DESTDIR)$(PREFIX)
#   make install-test    install into build/install-test and compile with it
#   make clean
#
# Variables: CC, DEBUG=1 (sanitizers), UPDATE=1 (rewrite golden files),
# PYTHON, PREFIX (default /usr/local) and DESTDIR for `make install`,
# LLVM_RPATH (empty when libLLVM is on the loader's default path, as in a
# distribution package).

PYTHON ?= python3
CCNAME := $(notdir $(firstword $(CC)))

# LLVM (D-003): located with llvm-config; override with LLVM_CONFIG=...
LLVM_CONFIG ?= $(shell command -v llvm-config-18 2>/dev/null || command -v llvm-config 2>/dev/null)
ifeq ($(LLVM_CONFIG),)
$(error llvm-config not found: install LLVM 18 development files (e.g. llvm-18-dev) or set LLVM_CONFIG)
endif
LLVM_INCLUDE := $(shell $(LLVM_CONFIG) --includedir)
LLVM_LIBDIR := $(shell $(LLVM_CONFIG) --libdir)
LLVM_RPATH ?= -Wl,-rpath,$(LLVM_LIBDIR)
LLVM_LIBS := -L$(LLVM_LIBDIR) $(LLVM_RPATH) $(shell $(LLVM_CONFIG) --libs) $(shell $(LLVM_CONFIG) --system-libs)

WARN := -Wall -Wextra -Werror -Wshadow -Wstrict-prototypes -Wmissing-prototypes \
        -Wpointer-arith -Wformat=2 -Wno-format-nonliteral
LLVM_MAJOR := $(firstword $(subst ., ,$(shell $(LLVM_CONFIG) --version)))
# Where -fprofile-generate finds compiler-rt's profile runtime (D-073).
BASE_CFLAGS := -std=c11 $(WARN) -Isrc -isystem $(LLVM_INCLUDE) -MMD -MP \
               -DNC_CLANG_RT_DIR='"$(LLVM_LIBDIR)/clang/$(LLVM_MAJOR)/lib/linux"'

ifeq ($(DEBUG),1)
CONFIG := debug
OPT_CFLAGS := -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all
OPT_LDFLAGS := -fsanitize=address,undefined
else
CONFIG := release
OPT_CFLAGS := -O2 -g
OPT_LDFLAGS :=
endif

BUILD ?= build/$(CONFIG)-$(CCNAME)
ALL_CFLAGS = $(BASE_CFLAGS) $(OPT_CFLAGS) $(CFLAGS)
ALL_LDFLAGS = $(OPT_LDFLAGS) $(LDFLAGS)

# Every compiler source except the driver's main() forms a library that the
# driver, the unit tests and the fuzzer link.
LIB_SRC := $(filter-out src/driver/main.c,$(wildcard src/*/*.c))
LIB_OBJ := $(LIB_SRC:%.c=$(BUILD)/%.o)
UNIT_SRC := $(wildcard tests/unit/*.c)
UNIT_OBJ := $(UNIT_SRC:%.c=$(BUILD)/%.o)

.PHONY: all test test-here test-all check check-docs unit fuzz fuzz-run clean help libnovac novarisos-test \
	install install-test

all: $(BUILD)/ncc

$(BUILD)/%.o: %.c
	@mkdir -p $(dir $@)
	$(CC) $(ALL_CFLAGS) -c $< -o $@

$(BUILD)/libncc.a: $(LIB_OBJ)
	@rm -f $@
	ar rcs $@ $^

$(BUILD)/ncc: $(BUILD)/src/driver/main.o $(BUILD)/libncc.a
	$(CC) $(ALL_LDFLAGS) -o $@ $^ $(LLVM_LIBS) -lm

$(BUILD)/unit_tests: $(UNIT_OBJ) $(BUILD)/libncc.a
	$(CC) $(ALL_LDFLAGS) -o $@ $^ $(LLVM_LIBS) -lm

unit: $(BUILD)/unit_tests
	$(BUILD)/unit_tests

# `make test` always uses the sanitizer configuration
# (NOVAC_COMPILER_ARCHITECTURE.md §2).
test:
	$(MAKE) DEBUG=1 test-here

# LIBNOVAC_SRC=<LibNovaC checkout> also runs tests/run and tests/abi for
# x86_64-novaris, against a LibNovaC built out of tree in build/libnovac.
LIBNOVAC_SRC ?=
LIBNOVAC_BUILD := $(abspath build/libnovac)
ifneq ($(LIBNOVAC_SRC),)
TEST_ENV := NOVAC_LIBNOVAC=$(LIBNOVAC_BUILD)/target
LIBNOVAC_DEP := libnovac
endif

libnovac:
	@test -n "$(LIBNOVAC_SRC)" || { echo "set LIBNOVAC_SRC to a LibNovaC checkout"; exit 1; }
	$(MAKE) -C $(LIBNOVAC_SRC) BUILD=$(LIBNOVAC_BUILD) lib

test-here: $(BUILD)/ncc $(BUILD)/unit_tests $(LIBNOVAC_DEP)
	$(BUILD)/unit_tests
	$(TEST_ENV) $(PYTHON) tests/run_tests.py --ncc $(BUILD)/ncc $(if $(filter 1,$(UPDATE)),--update)
	$(PYTHON) tests/run_tests.py --ncc $(BUILD)/ncc --selftest
	$(PYTHON) tests/abi/gen.py --check
	$(PYTHON) tools/check_docs.py

test-all:
	$(MAKE) CC=gcc test
	$(MAKE) CC=clang test

check: test

check-docs:
	$(PYTHON) tools/check_docs.py

# Builds NovarisOS with the kernel modules in tests/novarisos/kernel in
# NovaC and runs its amd64 boot test under QEMU (docs/NOVARISOS_MIGRATION.md).
novarisos-test: $(BUILD)/ncc
	@test -n "$(NOVARISOS_SRC)" || { echo "set NOVARISOS_SRC to a NovarisOS checkout"; exit 2; }
	tests/novarisos/run.sh $(NOVARISOS_SRC) $(BUILD)/ncc

# ---- fuzzing (NOVAC_ROADMAP.md step 2.8) ----
FUZZ_BUILD := build/fuzz
FUZZ_CFLAGS := -std=c11 $(WARN) -Isrc -isystem $(LLVM_INCLUDE) -MMD -MP -O1 -g -fsanitize=fuzzer-no-link,address,undefined -fno-sanitize-recover=all
FUZZ_LIB_OBJ := $(LIB_SRC:%.c=$(FUZZ_BUILD)/%.o)
FUZZ_SECONDS ?= 60

$(FUZZ_BUILD)/%.o: %.c
	@mkdir -p $(dir $@)
	clang $(FUZZ_CFLAGS) -c $< -o $@

fuzz: $(FUZZ_BUILD)/fuzz_frontend

$(FUZZ_BUILD)/fuzz_frontend: $(FUZZ_BUILD)/tests/fuzz/fuzz_frontend.o $(FUZZ_LIB_OBJ)
	clang -fsanitize=fuzzer,address,undefined -o $@ $^ $(LLVM_LIBS) -lm

fuzz-run: fuzz
	@mkdir -p $(FUZZ_BUILD)/corpus
	cp tests/*/*.nc $(FUZZ_BUILD)/corpus/ 2>/dev/null || true
	$(FUZZ_BUILD)/fuzz_frontend -max_total_time=$(FUZZ_SECONDS) -max_len=4096 \
	    -dict=tests/fuzz/novac.dict -artifact_prefix=$(FUZZ_BUILD)/ $(FUZZ_BUILD)/corpus

-include $(wildcard $(FUZZ_BUILD)/*/*.d $(FUZZ_BUILD)/*/*/*.d)

# ---- installation (D-096) ----
# ncc finds its library at <bindir>/../lib/novac (D-066), so the two are
# installed under one prefix. Files are installed with fixed modes, sorted,
# so that two installs of the same build are identical.
PREFIX ?= /usr/local
LIB_FILES := $(sort $(shell find lib/core lib/alloc lib/std -type f -name '*.nc'))

install: $(BUILD)/ncc
	install -d $(DESTDIR)$(PREFIX)/bin
	install -m 0755 $(BUILD)/ncc $(DESTDIR)$(PREFIX)/bin/ncc
	@set -e; for f in $(LIB_FILES); do \
	    d=$(DESTDIR)$(PREFIX)/lib/novac/$${f#lib/}; \
	    install -d "$${d%/*}"; install -m 0644 "$$f" "$$d"; \
	done
	install -d $(DESTDIR)$(PREFIX)/share/man/man1
	install -m 0644 docs/ncc.1 $(DESTDIR)$(PREFIX)/share/man/man1/ncc.1
	@echo "installed ncc and $(words $(LIB_FILES)) library files under $(DESTDIR)$(PREFIX)"

# Installs into a scratch prefix and checks the installed compiler: it must
# find its library without NOVAC_LIB, compile and run a program, and fail
# cleanly when the library is missing.
install-test: $(BUILD)/ncc
	sh tests/install/run.sh $(BUILD) $(abspath build/install-test)

clean:
	rm -rf build

help:
	@sed -n '3,14p' Makefile

-include $(LIB_OBJ:.o=.d) $(UNIT_OBJ:.o=.d) $(BUILD)/src/driver/main.d
