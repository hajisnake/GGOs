NEATVNC_VERSION = v0.9.4
NEATVNC_SITE = $(call github,any1,neatvnc,$(NEATVNC_VERSION))
NEATVNC_LICENSE = ISC
NEATVNC_DEPENDENCIES = aml pixman libdrm gnutls libxkbcommon host-pkgconf
NEATVNC_CONF_OPTS = -Dexamples=false -Dbenchmarks=false -Dh264=disabled
NEATVNC_INSTALL_STAGING = YES
$(eval $(meson-package))
