# SPDX-License-Identifier: BSD-2-Clause-Patent

  INF RuleOverride = DTB $(PLATFORM_DIRECTORY)/DeviceTree/Vendor.inf
  INF UniXNUPkg/Application/UniXNU/UniXNU.inf
  INF UniXNUPkg/Driver/UniXNUDxe/UniXNUDxe.inf
  INF DarwinBootPkg/Driver/DarwinBoot.inf
  INF $(PLATFORM_DIRECTORY)/Drivers/UniXNURamDiskDxe/UniXNURamDiskDxe.inf
