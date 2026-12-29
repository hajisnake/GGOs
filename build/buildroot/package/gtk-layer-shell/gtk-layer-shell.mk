GTK_LAYER_SHELL_VERSION = v0.9.2
GTK_LAYER_SHELL_SITE = $(call github,wmww,gtk-layer-shell,$(GTK_LAYER_SHELL_VERSION))
GTK_LAYER_SHELL_LICENSE = LGPL-3.0
GTK_LAYER_SHELL_DEPENDENCIES = libgtk3 wayland wayland-protocols host-pkgconf
GTK_LAYER_SHELL_CONF_OPTS = -Dexamples=false -Ddocs=false -Dtests=false -Dintrospection=false -Dvapi=false
GTK_LAYER_SHELL_INSTALL_STAGING = YES
$(eval $(meson-package))
