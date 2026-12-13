## @file
#
#  Copyright (c) 2014-2018, Linaro Limited. All rights reserved.
#  Copyright (c) 2023-2024, Mario Bălănică <mariobalanica02@gmail.com>
#
#  SPDX-License-Identifier: BSD-2-Clause-Patent
#
##

[Defines]
  PLATFORM_NAME                  = TaishanPi4MUniXNURamDisk
  PLATFORM_VENDOR                = Lckfb
  PLATFORM_GUID                  = 8c77cc35-7c6d-4ea5-a28b-a73162ddf693
  PLATFORM_VERSION               = 0.1
  DSC_SPECIFICATION              = 0x00010019
  OUTPUT_DIRECTORY               = Build/$(PLATFORM_NAME)
  VENDOR_DIRECTORY               = Platform/$(PLATFORM_VENDOR)
  PLATFORM_DIRECTORY             = $(VENDOR_DIRECTORY)/TaishanPi4M
  SUPPORTED_ARCHITECTURES        = AARCH64
  BUILD_TARGETS                  = DEBUG|RELEASE
  SKUID_IDENTIFIER               = DEFAULT
  FLASH_DEFINITION               = Silicon/Rockchip/RK3588/RK3588.fdf
  RK_PLATFORM_FVMAIN_MODULES     = $(PLATFORM_DIRECTORY)/TaishanPi4MUniXNURamDisk.Modules.fdf.inc

  DEFINE RK3588_GMAC_ENABLE      = FALSE
  DEFINE RK3588_PCIE_ENABLE      = FALSE
  DEFINE RK_RTC8563_ENABLE       = FALSE

!include Silicon/Rockchip/RK3588/RK3588Platform.dsc.inc

[LibraryClasses.common]
  RockchipPlatformLib|$(PLATFORM_DIRECTORY)/Library/RockchipPlatformLib/RockchipPlatformLib.inf

  ArmPlatformLib|$(PLATFORM_DIRECTORY)/Library/UniXNUPlatformLib/UniXNUPlatformLib.inf
  UniXNULib|UniXNUPkg/Library/UniXNULib/UniXNULib.inf

[PcdsFixedAtBuild.common]
  gUniXNUPkgTokenSpaceGuid.PcdUniXNUDeviceModel|"LCKFB Taishan Pi 4M V1"

  gRockchipTokenSpaceGuid.PcdPlatformName|"LCKFB Taishan Pi 4M V1"
  gRockchipTokenSpaceGuid.PcdPlatformVendorName|"LCKFB"
  gRockchipTokenSpaceGuid.PcdFamilyName|"Taishan Pi 4"
  gRockchipTokenSpaceGuid.PcdDeviceTreeName|"rk3588-lckfb-tspi-4m"

  gRK3588TokenSpaceGuid.PcdCPULClusterClockPresetDefault|$(CPU_PERF_CLUSTER_CLOCK_PRESET_BOOTDEFAULT)
  gRK3588TokenSpaceGuid.PcdCPUB01ClusterClockPresetDefault|$(CPU_PERF_CLUSTER_CLOCK_PRESET_BOOTDEFAULT)
  gRK3588TokenSpaceGuid.PcdCPUB23ClusterClockPresetDefault|$(CPU_PERF_CLUSTER_CLOCK_PRESET_BOOTDEFAULT)
  gRK3588TokenSpaceGuid.PcdPcie30Supported|FALSE
  gRK3588TokenSpaceGuid.PcdConfigTableModeDefault|$(CONFIG_TABLE_MODE_FDT)
  gRK3588TokenSpaceGuid.PcdFdtCompatModeDefault|$(FDT_COMPAT_MODE_VENDOR)
  gRK3588TokenSpaceGuid.PcdDisplayConnectors|{CODE({
    VOP_OUTPUT_IF_HDMI0,
    VOP_OUTPUT_IF_HDMI1
  })}

[Components.common]
  $(PLATFORM_DIRECTORY)/DeviceTree/Vendor.inf

  UniXNUPkg/Application/UniXNU/UniXNU.inf {
    <LibraryClasses>
      DebugLib|MdePkg/Library/UefiDebugLibStdErr/UefiDebugLibStdErr.inf
  }

  UniXNUPkg/Driver/UniXNUDxe/UniXNUDxe.inf {
    <LibraryClasses>
      DebugLib|MdePkg/Library/UefiDebugLibStdErr/UefiDebugLibStdErr.inf
  }

  DarwinBootPkg/Driver/DarwinBoot.inf {
    <LibraryClasses>
      DebugLib|MdePkg/Library/UefiDebugLibStdErr/UefiDebugLibStdErr.inf
  }

  $(PLATFORM_DIRECTORY)/Drivers/UniXNURamDiskDxe/UniXNURamDiskDxe.inf {
    <LibraryClasses>
      DebugLib|MdePkg/Library/UefiDebugLibStdErr/UefiDebugLibStdErr.inf
  }
