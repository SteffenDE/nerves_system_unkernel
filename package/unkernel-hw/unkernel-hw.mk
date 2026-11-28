################################################################################
#
# unkernel-hw
#
################################################################################

UNKERNEL_HW_VERSION = 0.1
UNKERNEL_HW_SITE = $(NERVES_DEFCONFIG_DIR)/package/unkernel-hw/src
UNKERNEL_HW_SITE_METHOD = local
UNKERNEL_HW_LICENSE = Apache-2.0

define UNKERNEL_HW_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -Wextra \
		-o $(@D)/unkernel-hw $(@D)/unkernel-hw.c
endef

define UNKERNEL_HW_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/unkernel-hw $(TARGET_DIR)/usr/bin/unkernel-hw
endef

$(eval $(generic-package))
