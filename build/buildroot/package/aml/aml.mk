AML_VERSION = v0.3.0
AML_SITE = $(call github,any1,aml,$(AML_VERSION))
AML_LICENSE = ISC
AML_DEPENDENCIES = host-pkgconf
AML_INSTALL_STAGING = YES
$(eval $(meson-package))
