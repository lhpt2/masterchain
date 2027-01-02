# ---------------------------------------------------------------------------
# MasterChain for macOS: the app bundle, its Rust foundation, tests.
#
# Name, version, paths, architectures and signing live in config.mk - edit that file, not
# this one.
#
#   make              release build -> build/MasterChain.app (optimized as a whole module)
#   make debug        debug build of the app (also DEBUG=1): Swift unoptimized and incremental
#                     (quick: only what a change affects is compiled again), the Rust audio
#                     engine optimized (no dropouts); RUST_DEBUG=1 as well: the engine too
#   make debug install / make debug run   the same with the debug build
#   make timing       which Swift functions and expressions take longest to compile
#   make UNIVERSAL=1  Apple silicon and Intel in one app
#   make EDITION=minimal|basic|full   which edition (full by default; see Features.swift)
#   make JSFX=0 AUDIO_UNITS=0 CLAP=0 OWN_STREAMS=0 MULTICHANNEL=0   single parts left out (config.mk)
#   make rust         only the Rust foundation (build/rust/libmasterchain.a)
#   make test         Rust and Swift tests
#   make run          build and open the app
#   make dist         release downloads: build/dist/MasterChain-<version>.dmg and .zip (universal;
#                     DIST_EDITIONS="full basic minimal" for each edition, named -Basic, -Minimal)
#   make install      install it to PREFIX (/Applications by default), quitting the running
#                     one, and the masterchain command to BINDIR (/usr/local/bin)
#   make clean        remove this mode's build output; make wipe: everything built
#   make options / help
#
# Needs the Xcode Command Line Tools (they bring this make, swift and the macOS tools used
# below) and Rust (https://rustup.rs). Written for the GNU Make 3.81 and the BSD tools that
# come with macOS.
# ---------------------------------------------------------------------------

include config.mk

# install/uninstall/clean remove "$(PREFIX)/$(NAME).app" and $(BUILD): never with these empty.
ifeq ($(strip $(NAME)),)
  $(error NAME is empty - set it in config.mk)
endif
ifeq ($(strip $(BUILD)),)
  $(error BUILD is empty - set it in config.mk)
endif

.DEFAULT_GOAL := all

# ---------------------------------------------------------------------------
# Color output - off when stdout isn't a terminal, or with NO_COLOR set
# (https://no-color.org).
# ---------------------------------------------------------------------------

ifeq ($(NO_COLOR),)
  ifeq ($(shell test -t 1 && echo yes),yes)
    BOLD   := \033[1m
    GREEN  := \033[32m
    RED    := \033[31m
    YELLOW := \033[33m
    BLUE   := \033[34m
    RESET  := \033[0m
  endif
endif

# ---------------------------------------------------------------------------
# Mode and architectures
# ---------------------------------------------------------------------------

# DEBUG: Swift unoptimized and incremental; the Rust engine stays optimized (unoptimized DSP
# drops out), unless RUST_DEBUG is set too. MODE is the Rust library's: switching DEBUG on and
# off doesn't build it again.
# `make debug …`: the debug build (with other goals: for them, e.g. `make debug install`).
ifneq ($(filter debug,$(MAKECMDGOALS)),)
  DEBUG := 1
endif
ifdef DEBUG
  SWIFT_CONFIG  := debug
else
  SWIFT_CONFIG  := release
endif
ifdef RUST_DEBUG
  MODE          := debug
  CARGO_PROFILE :=
  CARGO_OUT     := debug
else
  MODE          := release
  CARGO_PROFILE := --release
  CARGO_OUT     := release
endif

# A release without whole-module optimization (SWIFT_WMO=0): incremental like a debug build, optimized
# per file (the audio path is the Rust engine's; the Swift code loses little).
# (Only with the native build system: swiftbuild expects the whole-module build's files.)
ifeq ($(SWIFT_WMO)-$(SWIFT_CONFIG),0-release)
  SWIFT_WMO_FLAGS := -Xswiftc -no-whole-module-optimization
endif
ifeq ($(SWIFT_WMO)-$(SWIFT_CONFIG),1-release)
  SWIFT_WMO_FLAGS := $(if $(SWIFT_THREADS),-Xswiftc -num-threads -Xswiftc $(SWIFT_THREADS))
endif
ifeq ($(SWIFT_CONFIG),release)
  SWIFT_WMO_FLAGS += $(if $(SWIFT_OPT),-Xswiftc $(SWIFT_OPT))
endif
# ... which needs the native build system: chosen for it unless another one is asked for.
ifeq ($(SWIFT_WMO)-$(SWIFT_CONFIG)-$(SWIFT_BUILD_SYSTEM),0-release-)
  SWIFT_BUILD_SYSTEM := native
endif

HOST_ARCH := $(shell uname -m)
ifeq ($(UNIVERSAL),1)
  RUST_TARGETS := aarch64-apple-darwin x86_64-apple-darwin
  SWIFT_ARCHS  := --arch arm64 --arch x86_64
  ARCH_NAME    := universal
else
  ifeq ($(HOST_ARCH),arm64)
    RUST_TARGETS := aarch64-apple-darwin
  else
    RUST_TARGETS := x86_64-apple-darwin
  endif
  # Named: a build system that builds release for both by default (swiftbuild) would else want
  # an Intel half of the Rust library, which is only built for this Mac.
  SWIFT_ARCHS := --arch $(HOST_ARCH)
  ARCH_NAME   := $(HOST_ARCH)
endif

export MACOSX_DEPLOYMENT_TARGET

# --build-system only where SwiftPM knows it (Swift 6 on).
ifneq ($(SWIFT_BUILD_SYSTEM),)
  SWIFT_SYSTEM := $(shell $(SWIFT) build --help 2>/dev/null | grep -q -- '--build-system' && echo --build-system $(SWIFT_BUILD_SYSTEM))
endif

# The edition for Package.swift; each one builds in a place of its own (SwiftPM keeps what it
# read from Package.swift there).
export MASTERCHAIN_EDITION := $(EDITION)
export MASTERCHAIN_JSFX := $(JSFX)
export MASTERCHAIN_AUDIO_UNITS := $(AUDIO_UNITS)
export MASTERCHAIN_CLAP := $(CLAP)
export MASTERCHAIN_OWN_STREAMS := $(OWN_STREAMS)
export MASTERCHAIN_MULTICHANNEL := $(MULTICHANNEL)
PARTS_TAG := $(JSFX)$(AUDIO_UNITS)$(CLAP)$(OWN_STREAMS)$(MULTICHANNEL)
# The Rust library's parts: its cargo features.
RUST_FEATURES := $(if $(filter 1,$(JSFX)),jsfx) $(if $(filter 1,$(CLAP)),clap) $(if $(filter 1,$(OWN_STREAMS)),own-streams)
RUST_FEATURE_FLAGS := --no-default-features $(if $(strip $(RUST_FEATURES)),--features "$(strip $(RUST_FEATURES))")
# The per-file release (SWIFT_WMO=0) in a place of its own: its build system is another one
# (switching in one place would mix their files).
SWIFT_SCRATCH = --scratch-path .build/$(EDITION)-$(PARTS_TAG)$(if $(filter 0-release,$(SWIFT_WMO)-$(SWIFT_CONFIG)),-files)
SWIFT_BUILD = $(SWIFT) build -c $(SWIFT_CONFIG) $(SWIFT_ARCHS) $(SWIFT_SYSTEM) $(SWIFT_SCRATCH) $(SWIFT_WMO_FLAGS) $(SWIFTFLAGS)

APP         := $(BUILD)/$(NAME).app
RUST_LIBRARY := $(BUILD)/rust/libmasterchain.a
RUST_OUT    := $(BUILD)/rust
# Which mode and architectures the library was last built for: another combination
# rebuilds it, the same one only when a Rust source changed.
RUST_STAMP  := $(RUST_OUT)/.built-$(MODE)-$(ARCH_NAME)-$(JSFX)$(CLAP)$(OWN_STREAMS)
RUST_SRC    := $(shell find $(RUST_DIRS) \( -name '*.rs' -o -name Cargo.toml -o -name '*.h' \) 2>/dev/null) \
               Cargo.toml Cargo.lock
RUST_LIBS   := $(foreach t,$(RUST_TARGETS),target/$(t)/$(CARGO_OUT)/lib$(RUST_LIB).a)

# ---------------------------------------------------------------------------
# Targets
# ---------------------------------------------------------------------------

.PHONY: all app debug rust swift submodules test timing run install uninstall clean wipe help options dist

all: app ## Build the app (default target)

# Alone: the debug app; with other goals only the switch for them (`make debug install`).
debug: $(if $(filter-out debug,$(MAKECMDGOALS)),,app) ## Debug build (incremental); `make debug install|run` too
	@:

# --- Rust foundation -----------------------------------------------------------------------

rust: $(RUST_STAMP) ## Build only the Rust foundation (build/rust/libmasterchain.a)

# The ysfx sources (a submodule) must be there: the library contains ysfx.
$(RUST_STAMP): $(RUST_SRC) | $(if $(filter 1,$(JSFX)),submodules)
	@command -v $(CARGO) >/dev/null 2>&1 || { \
		printf "$(RED)==>$(RESET) Rust is missing: install it from https://rustup.rs, then run make again\n"; exit 1; }
	@printf "$(BLUE)==>$(RESET) building the Rust foundation ($(MODE), $(RUST_TARGETS))\n"
	@for target in $(RUST_TARGETS); do \
		rustup target add $$target >/dev/null 2>&1 || true; \
		$(CARGO) build -p $(RUST_CRATE) $(CARGO_PROFILE) --target $$target $(RUST_FEATURE_FLAGS) $(CARGOFLAGS) || exit 1; \
	done
	@rm -rf $(RUST_OUT) $(BUILD)/MasterChainRust.xcframework
	@mkdir -p $(RUST_OUT)
	@# The Swift package's C module MasterChainRust (Sources/MasterChainRust) links it from here.
	lipo -create $(RUST_LIBS) -output $(RUST_OUT)/lib$(RUST_LIB).a
	@touch $@
	@printf "$(GREEN)==>$(RESET) built $(BOLD)$(BLUE)%s$(RESET)\n" $(RUST_OUT)/lib$(RUST_LIB).a

# --- Swift ---------------------------------------------------------------------------------

# The JSFX host (ysfx) is a git submodule; fetched (with its dr_libs) if missing. Only the
# parts needed for building.
submodules: ## Fetch the git submodules the build needs
	@if [ -f .gitmodules ] && { [ ! -f ThirdParty/ysfx/include/ysfx.h ] || \
	     [ ! -f ThirdParty/ysfx/thirdparty/dr_libs/dr_wav.h ]; }; then \
		printf "$(BLUE)==>$(RESET) fetching submodules\n"; \
		git submodule update --init ThirdParty/ysfx && \
		git -C ThirdParty/ysfx submodule update --init thirdparty/dr_libs; \
	fi

# Swift tracks its own dependencies, so this always asks it (a quick no-op when nothing changed).
swift: rust submodules
	@printf "$(BLUE)==>$(RESET) building the app ($(SWIFT_CONFIG), $(ARCH_NAME))\n"
	$(SWIFT_BUILD)

# --- the app bundle ------------------------------------------------------------------------

app: swift ## Build build/MasterChain.app
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	@cp "$$($(SWIFT_BUILD) --show-bin-path)/$(NAME)" $(APP)/Contents/MacOS/$(NAME)
	@cp Resources/Info.plist $(APP)/Contents/Info.plist
	@/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" $(APP)/Contents/Info.plist 2>/dev/null \
		|| /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $(VERSION)" $(APP)/Contents/Info.plist
	@# Which commit and branch this build is from (shown in "About").
	@/usr/libexec/PlistBuddy -c "Add :MasterChainCommit string $$(git rev-parse --short HEAD 2>/dev/null)" $(APP)/Contents/Info.plist
	@/usr/libexec/PlistBuddy -c "Add :MasterChainBranch string $$(git rev-parse --abbrev-ref HEAD 2>/dev/null)" $(APP)/Contents/Info.plist
	@cp -R Resources/*.lproj $(APP)/Contents/Resources/
	@cp LICENSE $(APP)/Contents/Resources/LICENSE.txt
	@cp CHANGELOG.md $(APP)/Contents/Resources/CHANGELOG.md
	@# Command-line tool (install.sh links it to /usr/local/bin/masterchain).
	@cp Tools/masterchain $(APP)/Contents/Resources/masterchain
	@chmod +x $(APP)/Contents/Resources/masterchain
	@$(MAKE) --no-print-directory icon
	@# Licenses of bundled third-party code.
	@if [ -d ThirdParty/ysfx ]; then \
		mkdir -p $(APP)/Contents/Resources/ThirdPartyLicenses && \
		cp ThirdParty/ysfx/LICENSE $(APP)/Contents/Resources/ThirdPartyLicenses/ysfx-LICENSE.txt && \
		cp ThirdParty/ysfx/thirdparty/WDL/LICENSE.txt $(APP)/Contents/Resources/ThirdPartyLicenses/WDL-EEL2-LICENSE.txt && \
		cp ThirdParty/ysfx/thirdparty/dr_libs/LICENSE $(APP)/Contents/Resources/ThirdPartyLicenses/dr_libs-LICENSE.txt && \
		cp ThirdParty/ysfx/thirdparty/stb/LICENSE $(APP)/Contents/Resources/ThirdPartyLicenses/stb-LICENSE.txt; \
	fi
	@# Signed, so macOS can attach the "System Audio Recording" permission to the app.
	codesign --force --sign "$(SIGN_IDENTITY)" $(APP)
	@printf "$(GREEN)==>$(RESET) built $(BOLD)$(BLUE)%s$(RESET)\n" $(APP)

# App icon: Resources/AppIcon.svg (or AppIcon.png, ideally 1024×1024) becomes AppIcon.icns.
# Quick Look renders the SVG (macOS has no other SVG converter built in).
ICON_SRC := $(firstword $(wildcard Resources/AppIcon.svg Resources/AppIcon.png))

.PHONY: icon
icon:
ifneq ($(ICON_SRC),)
	@work=$$(mktemp -d) && \
	case "$(ICON_SRC)" in \
		*.svg) qlmanage -t -s 1024 -o "$$work" "$(ICON_SRC)" >/dev/null 2>&1; base="$$work/$$(basename $(ICON_SRC)).png" ;; \
		*) base="$(ICON_SRC)" ;; \
	esac && \
	if [ -f "$$base" ]; then \
		mkdir -p "$$work/AppIcon.iconset" && \
		for size in 16 32 128 256 512; do \
			sips -z $$size $$size "$$base" --out "$$work/AppIcon.iconset/icon_$${size}x$${size}.png" >/dev/null && \
			sips -z $$((size * 2)) $$((size * 2)) "$$base" --out "$$work/AppIcon.iconset/icon_$${size}x$${size}@2x.png" >/dev/null; \
		done && \
		iconutil -c icns "$$work/AppIcon.iconset" -o $(APP)/Contents/Resources/AppIcon.icns && \
		{ /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" $(APP)/Contents/Info.plist 2>/dev/null || \
		  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" $(APP)/Contents/Info.plist; }; \
	else \
		printf "$(YELLOW)==>$(RESET) could not render $(ICON_SRC); building without an icon\n"; \
	fi; \
	rm -rf "$$work"
endif

# --- tests ---------------------------------------------------------------------------------

test: rust submodules ## Run the Rust and the Swift tests
	@printf "$(BLUE)==>$(RESET) Rust tests\n"
	$(CARGO) test $(foreach c,$(RUST_TESTS),-p $(c)) $(CARGOFLAGS)
	@printf "$(BLUE)==>$(RESET) Swift tests\n"
	$(SWIFT) test $(SWIFT_SYSTEM) $(SWIFT_SCRATCH) $(SWIFTFLAGS)

# The app's code compiled anew (debug) with the compiler's timings: the slowest function
# bodies and the expressions over 100 ms to type-check, in build/swift-timing.txt.
TIMING_FLAGS = -Xswiftc -Xfrontend -Xswiftc -debug-time-function-bodies \
               -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=100 \
               -Xswiftc -diagnostic-style=llvm
timing: rust submodules ## Which Swift code takes longest to compile (build/swift-timing.txt)
	@printf "$(BLUE)==>$(RESET) compiling the app anew with the compiler's timings\n"
	@mkdir -p $(BUILD)
	@find Sources -name '*.swift' -exec touch {} +
	@$(SWIFT) build -c debug $(SWIFT_SYSTEM) $(SWIFT_SCRATCH) $(TIMING_FLAGS) $(SWIFTFLAGS) > $(BUILD)/swift-timing.log 2>&1; \
		status=$$?; \
		{ echo "Slowest function bodies (ms, file:line, what):"; \
		  grep -E '^[0-9]+\.[0-9]+ms' $(BUILD)/swift-timing.log | sort -rn | awk '!seen[$$0]++' | head -40; \
		  echo; echo "Expressions over 100 ms to type-check:"; \
		  perl -pe 's/\e\[[0-9;]*m//g' $(BUILD)/swift-timing.log \
		    | perl -ne 'print "$$2 ms\t$$1\n" if m{^(/\S+): warning: expression took (\d+)ms}' | sort -rn | uniq | head -40; } > $(BUILD)/swift-timing.txt; \
		cat $(BUILD)/swift-timing.txt; \
		[ $$status -eq 0 ] || { printf "$(RED)==>$(RESET) the build failed, see $(BUILD)/swift-timing.log\n"; exit $$status; }
	@printf "$(GREEN)==>$(RESET) timings in $(BOLD)%s$(RESET)\n" $(BUILD)/swift-timing.txt

run: app ## Build and open the app
	@printf "$(BLUE)==>$(RESET) opening $(BOLD)%s$(RESET)\n" $(APP)
	@open $(APP)

# --- install -------------------------------------------------------------------------------

INSTALLED := $(DESTDIR)$(PREFIX)/$(NAME).app
# "sudo" where a folder isn't writable (e.g. /Applications for a standard user), else nothing.
AS_NEEDED = $$( [ -w "$(1)" ] || echo sudo )

install: app ## Install the app to PREFIX (quitting the running one), the command to BINDIR
	@if pgrep -x "$(NAME)" >/dev/null 2>&1; then \
		printf "$(BLUE)==>$(RESET) quitting the running $(NAME)\n"; \
		osascript -e 'tell application id "$(BUNDLE_ID)" to quit' >/dev/null 2>&1 || true; \
		for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x "$(NAME)" >/dev/null 2>&1 || break; sleep 0.5; done; \
		pkill -x "$(NAME)" 2>/dev/null || true; \
	fi
	@mkdir -p "$(DESTDIR)$(PREFIX)" 2>/dev/null || sudo mkdir -p "$(DESTDIR)$(PREFIX)"
	@[ -w "$(DESTDIR)$(PREFIX)" ] || printf "$(YELLOW)==>$(RESET) administrator password needed to write to %s (or: make install PREFIX=~/Applications)\n" "$(DESTDIR)$(PREFIX)"
	@$(call AS_NEEDED,$(DESTDIR)$(PREFIX)) rm -rf "$(INSTALLED)"
	$(call AS_NEEDED,$(DESTDIR)$(PREFIX)) ditto $(APP) "$(INSTALLED)"
	@# Built here, so no quarantine flag is expected; removed just in case.
	@$(call AS_NEEDED,$(DESTDIR)$(PREFIX)) xattr -dr com.apple.quarantine "$(INSTALLED)" 2>/dev/null || true
	@if [ -n "$(BINDIR)" ]; then \
		mkdir -p "$(DESTDIR)$(BINDIR)" 2>/dev/null || sudo mkdir -p "$(DESTDIR)$(BINDIR)"; \
		$(call AS_NEEDED,$(DESTDIR)$(BINDIR)) ln -sf "$(INSTALLED)/Contents/Resources/masterchain" "$(DESTDIR)$(BINDIR)/masterchain" \
			|| printf "$(YELLOW)==>$(RESET) skipped the command-line tool (link it yourself if you want it)\n"; \
	fi
	@printf "$(GREEN)==>$(RESET) installed $(BOLD)$(BLUE)%s$(RESET)\n" "$(INSTALLED)"
	@echo "Command line: masterchain scene <name> | chain <output> <name> | start | stop | list scenes"
	@echo "On the first start, macOS asks for permission to record system audio – allow it."
	@echo "(Volume keys additionally need Accessibility access, if you turn them on.)"
	@if [ "$(OPEN)" = 1 ] && [ -z "$(DESTDIR)" ]; then open "$(INSTALLED)"; fi

uninstall: ## Remove what `install` installed
	$(call AS_NEEDED,$(DESTDIR)$(PREFIX)) rm -rf "$(INSTALLED)"
	@if [ -n "$(BINDIR)" ] && [ -L "$(DESTDIR)$(BINDIR)/masterchain" ]; then \
		$(call AS_NEEDED,$(DESTDIR)$(BINDIR)) rm -f "$(DESTDIR)$(BINDIR)/masterchain"; \
	fi

# --- housekeeping --------------------------------------------------------------------------

# --- release downloads -----------------------------------------------------------------------

# Each edition built (universal unless DIST_UNIVERSAL is empty) and packed right after: they all
# build into the same build/MasterChain.app. The DMG holds the app and a link to /Applications;
# with a Developer ID identity it is signed too (ad-hoc signing a disk image does nothing).
DIST         = $(BUILD)/dist
DIST_STAGE   = $(BUILD)/dist-stage

dist: ## Build the release downloads (DMG and ZIP) into build/dist
	@mkdir -p $(DIST)
	@set -e; for edition in $(DIST_EDITIONS); do \
		case $$edition in \
			full) suffix= ;; \
			basic) suffix=-Basic ;; \
			minimal) suffix=-Minimal ;; \
			*) echo "unknown edition: $$edition" >&2; exit 1 ;; \
		esac; \
		base="$(DIST)/$(NAME)-$(VERSION)$$suffix"; \
		printf "$(GREEN)==>$(RESET) dist $(BOLD)%s$(RESET) (%s)\n" "$$edition" "$${base##*/}"; \
		$(MAKE) --no-print-directory app EDITION=$$edition UNIVERSAL=$(DIST_UNIVERSAL); \
		rm -f "$$base.zip" "$$base.dmg"; \
		ditto -c -k --keepParent $(APP) "$$base.zip"; \
		rm -rf "$(DIST_STAGE)"; mkdir -p "$(DIST_STAGE)"; \
		ditto $(APP) "$(DIST_STAGE)/$(NAME).app"; \
		ln -s /Applications "$(DIST_STAGE)/Applications"; \
		hdiutil create -quiet -volname "$(NAME) $(VERSION)" -srcfolder "$(DIST_STAGE)" \
			-fs HFS+ -format UDZO -ov "$$base.dmg"; \
		rm -rf "$(DIST_STAGE)"; \
		if [ "$(SIGN_IDENTITY)" != "-" ]; then codesign --force --sign "$(SIGN_IDENTITY)" "$$base.dmg"; fi; \
	done
	@cd $(DIST) && shasum -a 256 *.dmg *.zip > SHA256SUMS.txt
	@printf "$(GREEN)==>$(RESET) downloads in $(BOLD)$(BLUE)%s$(RESET):\n" $(DIST)
	@ls -lh $(DIST) | awk 'NR>1 {print "    " $$5 "  " $$9}'

clean: ## Remove the app and the Rust library (the compilers' caches stay)
	@printf "$(RED)==>$(RESET) clean $(BOLD)%s$(RESET)\n" "$(APP) $(RUST_OUT)"
	@rm -rf $(APP) $(BUILD)/MasterChainRust.xcframework $(RUST_OUT)

wipe: ## Remove everything built: build/, .build/ (Swift) and target/ (Rust)
	@printf "$(RED)==>$(RESET) wipe $(BOLD)$(BUILD)/ .build/ target/$(RESET)\n"
	@rm -rf $(BUILD) .build target

# --- help ----------------------------------------------------------------------------------

help: ## Show this help
	@printf "$(BOLD)$(NAME) - available targets$(RESET)\n\n"
	@awk 'BEGIN {FS = ":.*## "}; /^[a-zA-Z_.-]+:.*## / { \
		printf "  $(BLUE)%-12s$(RESET) %s\n", $$1, $$2 \
	}' $(MAKEFILE_LIST)
	@printf "\n$(BOLD)variables$(RESET) (combine freely; defaults in config.mk):\n"
	@printf "  %-14s %s\n" "DEBUG=1"      "debug build: Swift unoptimized, the Rust engine optimized"
	@printf "  %-14s %s\n" "RUST_DEBUG=1" "the Rust engine unoptimized too"
	@printf "  %-14s %s\n" "SWIFT_WMO=0"  "release optimized per file (parallel, incremental; native build system)"
	@printf "  %-14s %s\n" "SWIFT_THREADS=n" "threads for the release's machine code (default: every core; empty: SwiftPM's)"
	@printf "  %-14s %s\n" "SWIFT_OPT=" "release with -O instead of -Osize (the default)"
	@printf "  %-14s %s\n" "UNIVERSAL=1"  "Apple silicon and Intel"
	@printf "  %-14s %s\n" "DIST_EDITIONS=..." "editions make dist builds (default: full; e.g. \"full basic minimal\")"
	@printf "  %-14s %s\n" "DIST_UNIVERSAL=" "make dist for this Mac's architecture only"
	@printf "  %-14s %s\n" "PREFIX=dir"   "where install puts the app"
	@printf "  %-14s %s\n" "OPEN=0"       "don't open the app after install"
	@printf "  %-14s %s\n" "NO_COLOR=1"   "no colored output"
	@printf "\n$(BOLD)quickest builds$(RESET) (any edition): DEBUG=1 to try things out; SWIFT_WMO=0 optimized and\n"
	@printf "  incremental; without UNIVERSAL=1 one architecture only (make dist builds both by itself)\n"

options: ## Print the resolved build configuration
	@printf "$(BOLD)$(NAME) $(VERSION)$(RESET) (Swift: %s, Rust: %s, architectures: %s)\n\n" "$(SWIFT_CONFIG)" "$(MODE)" "$(ARCH_NAME)"
	@printf "  %-16s %s\n" "EDITION"       "$(EDITION)"
	@printf "  %-16s %s\n" "PARTS"         "JSFX=$(JSFX) AUDIO_UNITS=$(AUDIO_UNITS) CLAP=$(CLAP) OWN_STREAMS=$(OWN_STREAMS) MULTICHANNEL=$(MULTICHANNEL)"
	@printf "  %-16s %s\n" "SWIFT_BUILD"   "$(SWIFT_BUILD)"
	@printf "  %-16s %s\n" "CARGO"         "$(CARGO) build -p $(RUST_CRATE) $(CARGO_PROFILE) $(CARGOFLAGS)"
	@printf "  %-16s %s\n" "RUST_TARGETS"  "$(RUST_TARGETS)"
	@printf "  %-16s %s\n" "MACOSX_DEPLOYMENT_TARGET" "$(MACOSX_DEPLOYMENT_TARGET)"
	@printf "  %-16s %s\n" "APP"           "$(APP)"
	@printf "  %-16s %s\n" "RUST_LIBRARY"  "$(RUST_LIBRARY)"
	@printf "  %-16s %s\n" "SIGN_IDENTITY" "$(SIGN_IDENTITY)"
	@printf "  %-16s %s\n" "PREFIX"        "$(PREFIX)  (install destination)"
