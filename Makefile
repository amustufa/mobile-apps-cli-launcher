#!/usr/bin/make -f

# Defaults (override via: make assemble PLATFORM=flutter PROJECT_DIR=/path ... FLAVOR=prod TYPE=release DOCKER=1)
PLATFORM ?= android   # android | flutter
FLAVOR ?= dev
TYPE ?= debug
AVD ?= emu-api32
SYSTEM_IMAGE ?= system-images;android-32;google_apis;x86_64
DOCKER ?= 0
VERBOSE ?= 0
DRY_RUN ?= 0

ifeq ($(PLATFORM),flutter)
  CLI := ./flutter-cli.sh
else
  CLI := ./android-cli.sh
endif

# Optional: pass project directory to CLIs
PROJECT_DIR ?=

# Common flags; CLIs gracefully ignore irrelevant flags
COMMON_FLAGS := -f $(FLAVOR) -t $(TYPE) -n $(AVD) --system-image "$(SYSTEM_IMAGE)"
ifeq ($(DOCKER),1)
  COMMON_FLAGS += --docker
endif
ifeq ($(VERBOSE),1)
  COMMON_FLAGS += -v
endif
ifeq ($(DRY_RUN),1)
  COMMON_FLAGS += --dry-run
endif
ifneq ($(strip $(PROJECT_DIR)),)
  COMMON_FLAGS += --project-dir $(PROJECT_DIR)
endif

.PHONY: assemble install bundle clean avd-create avd-start dry-run

assemble:
	$(CLI) assemble $(COMMON_FLAGS)

install:
	$(CLI) install $(COMMON_FLAGS) --create-avd

bundle:
	$(CLI) bundle $(COMMON_FLAGS)

clean:
	$(CLI) clean $(COMMON_FLAGS)

avd-create:
	$(CLI) emulator-create $(COMMON_FLAGS)

avd-start:
	$(CLI) emulator-start $(COMMON_FLAGS)

dry-run:
	$(CLI) install $(COMMON_FLAGS) --create-avd --dry-run

# Convenience aliases that pin PLATFORM
.PHONY: android-assemble android-install android-bundle android-clean android-doctor flutter-assemble flutter-install flutter-bundle flutter-clean flutter-doctor
android-assemble:
	$(MAKE) assemble PLATFORM=android $(MAKEFLAGS)
android-install:
	$(MAKE) install PLATFORM=android $(MAKEFLAGS)
android-bundle:
	$(MAKE) bundle PLATFORM=android $(MAKEFLAGS)
android-clean:
	$(MAKE) clean PLATFORM=android $(MAKEFLAGS)
android-doctor:
	$(MAKE) doctor PLATFORM=android $(MAKEFLAGS)

flutter-assemble:
	$(MAKE) assemble PLATFORM=flutter $(MAKEFLAGS)
flutter-install:
	$(MAKE) install PLATFORM=flutter $(MAKEFLAGS)
flutter-bundle:
	$(MAKE) bundle PLATFORM=flutter $(MAKEFLAGS)
flutter-clean:
	$(MAKE) clean PLATFORM=flutter $(MAKEFLAGS)
flutter-doctor:
	$(MAKE) doctor PLATFORM=flutter $(MAKEFLAGS)
