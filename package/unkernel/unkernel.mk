################################################################################
#
# unkernel
#
################################################################################

# The kernel bundle built from the `unkernel` submodule with
# unkernel-patches/ (scripts/unkernel.sh), pinned by unkernel.lock: the
# GitHub release unkernel-<key> of this repository. Without unkernel.lock,
# the upstream release the submodule started from.
UNKERNEL_LOCK = $(NERVES_DEFCONFIG_DIR)/unkernel.lock
UNKERNEL_KEY = $(shell sed -n 's/^key=//p' $(UNKERNEL_LOCK) 2>/dev/null)
UNKERNEL_SHA256 = $(shell sed -n 's/^wasm_sha256=//p' $(UNKERNEL_LOCK) 2>/dev/null)
ifneq ($(UNKERNEL_KEY),)
UNKERNEL_VERSION = $(UNKERNEL_KEY)
UNKERNEL_SITE = https://github.com/SteffenDE/nerves_system_unkernel/releases/download/unkernel-$(UNKERNEL_VERSION)
UNKERNEL_SOURCE = unkernel-$(UNKERNEL_VERSION).wasm
# Built in CI, so its hash cannot be in unkernel.hash. EXTRACT_CMDS checks
# it against unkernel.lock's wasm_sha256 instead.
BR_NO_CHECK_HASH_FOR += $(UNKERNEL_SOURCE)
else
UNKERNEL_VERSION = 0.2.0-261127-3b71fa5
UNKERNEL_SITE = https://github.com/pithings/unkernel/releases/download/v$(UNKERNEL_VERSION)
UNKERNEL_SOURCE = unkernel-up.wasm
endif
UNKERNEL_LICENSE = GPL-2.0-only (Linux and kernel patches), GPL-2.0-or-later (kwemu)
UNKERNEL_INSTALL_TARGET = YES
UNKERNEL_INSTALL_IMAGES = YES

UNKERNEL_CUSTOM_WASM = $(call qstrip,$(BR2_PACKAGE_UNKERNEL_CUSTOM_WASM))
ifneq ($(UNKERNEL_CUSTOM_WASM),)
UNKERNEL_INPUT = $(UNKERNEL_CUSTOM_WASM)
else
UNKERNEL_INPUT = $(UNKERNEL_DL_DIR)/$(UNKERNEL_SOURCE)
endif

# The download is a single .wasm file, not an archive.
# unkernel.lock records the bundle's SHA-256 (the asset is built in CI, so
# it cannot be in unkernel.hash).
define UNKERNEL_EXTRACT_CMDS
	cp $(UNKERNEL_INPUT) $(@D)/unkernel-input.wasm
	if [ -n "$(UNKERNEL_SHA256)" ] && [ -z "$(UNKERNEL_CUSTOM_WASM)" ]; then \
		echo "$(UNKERNEL_SHA256)  $(@D)/unkernel-input.wasm" | sha256sum -c -; \
	fi
endef

define UNKERNEL_BUILD_CMDS
	python3 $(NERVES_DEFCONFIG_DIR)/scripts/mkunkernelimg.py \
		$(@D)/unkernel-input.wasm $(@D)/unkernel.img \
		--wasm-out $(@D)/unkernel.wasm \
		--kwbox-out $(@D)/kwbox
endef

# kwbox: unkernel's guest agent and tools, from the same bundle as the kernel.
define UNKERNEL_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/kwbox $(TARGET_DIR)/usr/bin/kwbox
endef

define UNKERNEL_INSTALL_IMAGES_CMDS
	$(INSTALL) -D -m 0644 $(@D)/unkernel.wasm $(BINARIES_DIR)/unkernel.wasm
	$(INSTALL) -D -m 0644 $(@D)/unkernel.img $(BINARIES_DIR)/unkernel.img
endef

$(eval $(generic-package))
