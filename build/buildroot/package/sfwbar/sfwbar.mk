SFWBAR_VERSION = v1.0_beta15
SFWBAR_SITE = $(call github,LBCrion,sfwbar,$(SFWBAR_VERSION))
SFWBAR_LICENSE = GPL-3.0
SFWBAR_DEPENDENCIES = libgtk3 wayland wayland-protocols libxkbcommon json-c gtk-layer-shell host-pkgconf
SFWBAR_CONF_OPTS = -Dmpd=disabled -Dpulse=disabled -Dalsa=disabled -Dbluez=disabled -Dnetwork=disabled -Diwd=disabled -Dnm=disabled -Didleinhibit=disabled -Dbuild-docs=disabled
# beta15 wlr-layer-shell xml references xdg_popup_interface; generate
# xdg-shell protocol too (wayland-protocols 1.39 in Buildroot 2025.02)
define SFWBAR_XDG_SHELL_FIX
	cp $(STAGING_DIR)/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml \
		$(@D)/protocols/xdg-shell.xml
	sed -i "s/'wlr-layer-shell-unstable-v1'/'wlr-layer-shell-unstable-v1', 'xdg-shell'/" \
		$(@D)/meson.build
endef
SFWBAR_POST_EXTRACT_HOOKS += SFWBAR_XDG_SHELL_FIX
$(eval $(meson-package))
