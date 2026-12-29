WAYVNC_VERSION = v0.9.1
WAYVNC_SITE = $(call github,any1,wayvnc,$(WAYVNC_VERSION))
WAYVNC_LICENSE = ISC
WAYVNC_DEPENDENCIES = jansson neatvnc wlroots wayland libxkbcommon pixman host-pkgconf
WAYVNC_CONF_OPTS = -Dman-pages=disabled -Dtests=false
$(eval $(meson-package))
