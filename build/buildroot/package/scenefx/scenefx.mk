SCENEFX_VERSION = 0.4.1
SCENEFX_SITE = $(call github,wlrfx,scenefx,$(SCENEFX_VERSION))
SCENEFX_LICENSE = MIT
SCENEFX_DEPENDENCIES = wlroots wayland pixman libdrm mesa3d host-pkgconf
SCENEFX_CONF_OPTS = -Dexamples=false
$(eval $(meson-package))
