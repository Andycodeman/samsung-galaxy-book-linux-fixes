KVER ?= $(shell uname -r)
KDIR ?= /lib/modules/$(KVER)/build
LLVM_FLAG := $(shell grep -q CONFIG_CC_IS_CLANG=y $(KDIR)/.config 2>/dev/null && echo LLVM=1)
WQ_HDR := $(if $(srctree),$(srctree),$(KDIR))/include/linux/workqueue.h

obj-m += battery_rescan.o
ifeq ($(shell grep -q 'system_dfl_wq' $(WQ_HDR) 2>/dev/null && echo y),y)
ccflags-y += -DHAVE_SYSTEM_DFL_WQ
endif

all:
	$(MAKE) $(LLVM_FLAG) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) $(LLVM_FLAG) -C $(KDIR) M=$(CURDIR) clean

install:
	$(MAKE) $(LLVM_FLAG) -C $(KDIR) M=$(CURDIR) modules_install
	depmod -a $(KVER)
