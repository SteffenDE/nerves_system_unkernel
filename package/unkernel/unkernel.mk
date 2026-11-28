################################################################################
#
# unkernel
#
################################################################################

UNKERNEL_VERSION = 0.2.0-261127-3b71fa5
UNKERNEL_SITE = https://github.com/pithings/unkernel/releases/download/v$(UNKERNEL_VERSION)
UNKERNEL_SOURCE = unkernel-up.wasm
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
define UNKERNEL_EXTRACT_CMDS
	cp $(UNKERNEL_INPUT) $(@D)/unkernel-input.wasm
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
