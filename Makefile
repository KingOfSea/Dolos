CC      ?= clang
CFLAGS  ?= -O2 -Wall -Wextra -fno-omit-frame-pointer
FRAMEWORKS = -framework IOKit -framework CoreFoundation
OBJCFRAMEWORKS = -framework Foundation -framework CoreWLAN -framework StoreKit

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
BINS    = spoofwrap probe region_probe

.PHONY: all clean test

.PHONY: print-objc-undefined
print-objc-undefined:
	@printf '%s\n' '$(MDM_U)'

all: $(LIB) $(BINS)

# dylib 必须签名（哪怕 ad-hoc），否则被注入进程会拒绝加载
# spoof_objc.m 提供 CoreWLAN 6GHz/无线监管与 MDM 的 ObjC 运行时钩子。
$(LIB): spoof.c spoof_objc.m storefront.h
	$(CC) $(CFLAGS) $(ARCHS) -fPIC -dynamiclib -o $@ spoof.c spoof_objc.m $(FRAMEWORKS) $(OBJCFRAMEWORKS) $(MDM_U)
	codesign -f -s - $@
	@lipo -info $@

spoofwrap: spoofwrap.c region_locale.h storefront.h
	$(CC) $(CFLAGS) -o $@ $< -DSPOOF_LIB_DEFAULT='"$(CURDIR)/$(LIB)"'

probe: probe.c
	$(CC) $(CFLAGS) -o $@ $< $(FRAMEWORKS)

test: all
	./test.sh
	python3 tests/test_mac_policy.py

clean:
	rm -f $(LIB) $(BINS) gui/build/region_file_probe gui/build/region-tests

.PHONY: gui gui-test
gui:
	bash gui/build.sh

gui-test: gui
	bash gui/test.sh

.PHONY: storefront test-storefront
storefront:
	@test -x dist/Dolos.app/Contents/Resources/Engine/dolos-run || $(MAKE) gui
	@dist/Dolos.app/Contents/Resources/Engine/dolos-run --storefront

test-storefront: gui
	@if [ -x gui/.venv/bin/python3 ]; then \
		gui/.venv/bin/python3 tests/test_storefront.py dist/Dolos.app/Contents/Resources/Engine; \
	else \
		python3 tests/test_storefront.py dist/Dolos.app/Contents/Resources/Engine; \
	fi

region_probe: tests/region_probe.c
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation -framework SystemConfiguration

gui/build/region_file_probe: tests/region_file_probe.c
	mkdir -p gui/build
	$(CC) $(CFLAGS) -o $@ $< -framework CoreFoundation

gui/build/region-tests: tests/RegionTests.swift gui/Model.swift gui/RegionDiagnostics.swift gui/TerminalIntegration.swift region_locale.h storefront.h
	mkdir -p gui/build
	xcrun swiftc -swift-version 5 -import-objc-header region_locale.h $(filter %.swift,$^) -o $@

.PHONY: test-region
test-region: spoofwrap $(LIB) region_probe gui/build/region_file_probe gui/build/region-tests
	LANG=C LC_ALL=C ./gui/build/region-tests
	@./spoofwrap --timezone Asia/Tokyo -- /usr/bin/python3 -c 'import os, time, sys; os.environ.pop("TZ", None); time.tzset(); sys.exit(0 if time.localtime().tm_gmtoff == 32400 and time.tzname == ("JST", "JST") else "FAIL: Python tzset")'
	@echo "PASS  Python 删除 TZ 后的 tzset 与本地时间偏移"
