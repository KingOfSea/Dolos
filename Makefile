CC      ?= clang
CFLAGS  ?= -O2 -Wall -Wextra -fno-omit-frame-pointer
FRAMEWORKS = -framework IOKit -framework CoreFoundation
OBJCFRAMEWORKS = -framework Foundation -framework CoreWLAN

# MDM/DEP 谓词在 ConfigurationProfiles（dyld 共享缓存）里，没有默认
# 链接库；这里声明为「链接期动态解析」，注入未加载该框架的进程不会报缺失。
MDM_U = -Wl,-U,_CP_IsEnrolledWithMDMv1 \
        -Wl,-U,_CP_IsEnrolledWithRemoteManagement \
        -Wl,-U,_CP_DeviceIsSupervised \
        -Wl,-U,_CP_DeviceIsEnrolledViaDEP \
        -Wl,-U,_CP_DeviceIsUserEnrolled \
        -Wl,-U,_CP_IsAwaitingConfiguration \
        -Wl,-U,_CP_IsAccountManaged \
        -Wl,-U,_CP_HasBootstrapTokenBeenReceivedByMDM \
        -Wl,-U,_CP_SupportsBootstrapToken \
        -Wl,-U,_CPHasActivationRecord \
        -Wl,-U,_Apple80211Get \
        -Wl,-U,_Apple80211CopyValue

# 系统自带的 /usr/bin、/usr/sbin 里的工具是 arm64e，注入的 dylib 同理
# 必须带 arm64e slice，否则 dyld 直接报 "incompatible architecture"。
ARCHS   = -arch arm64 -arch arm64e

LIB     = libspoof.dylib
BINS    = spoofwrap probe

.PHONY: all clean test

all: $(LIB) $(BINS)

# dylib 必须签名（哪怕 ad-hoc），否则被注入进程会拒绝加载
# spoof_objc.m 提供 CoreWLAN 6GHz/无线监管与 MDM 的 ObjC 运行时钩子。
$(LIB): spoof.c spoof_objc.m
	$(CC) $(CFLAGS) $(ARCHS) -fPIC -dynamiclib -o $@ spoof.c spoof_objc.m $(FRAMEWORKS) $(OBJCFRAMEWORKS) $(MDM_U)
	codesign -f -s - $@
	@lipo -info $@

spoofwrap: spoofwrap.c
	$(CC) $(CFLAGS) -o $@ $< -DSPOOF_LIB_DEFAULT='"$(CURDIR)/$(LIB)"'

probe: probe.c
	$(CC) $(CFLAGS) -o $@ $< $(FRAMEWORKS)

test: all
	./test.sh
	python3 tests/test_mac_policy.py

clean:
	rm -f $(LIB) $(BINS)

.PHONY: gui gui-test
gui:
	bash gui/build.sh

gui-test: gui
	bash gui/test.sh
