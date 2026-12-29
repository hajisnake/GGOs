LABWC_VERSION = 0.8.3
LABWC_SITE = $(call github,labwc,labwc,$(LABWC_VERSION))
LABWC_LICENSE = GPL-2.0
LABWC_DEPENDENCIES = wlroots wayland libxkbcommon libxml2 cairo pango libglib2 libinput libdrm mesa3d host-pkgconf
LABWC_CONF_OPTS = -Dxwayland=disabled -Dnls=disabled -Dman-pages=disabled -Dsvg=disabled -Dicon=disabled
$(eval $(meson-package))
