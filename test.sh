#!/usr/bin/env bash
# test.sh —— 端到端验证：先取真实值做对照，再验证 hook 后所有读取路径都被改写
set -uo pipefail
# Baselines must not inherit an installed terminal binding's overrides.
for key in "${!SPOOF_@}" "${!DYLD_@}"; do unset "$key"; done
unset DOLOS_CONFIG
cd "$(dirname "$0")"
mkdir -p gui/build

FAKE_UUID="7E3A9C10-4B2D-4F58-9A61-0C5D2E8F1B33"
FAKE_SERIAL="C02XFAKE1234"
FAKE_MAC="02:11:22:33:44:55"
FAKE_MLB="FAKEMLB0001"
FAKE_MODEL="MacFakeXX1"
FAKE_HOSTNAME="fake.local"
FAKE_DISK_UUID="AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
ALT_MAC="02:aa:bb:cc:dd:ee"

pass=0
fail=0

ok()   { printf '  \033[32mPASS\033[0m %s\n' "$1"; pass=$((pass+1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; fail=$((fail+1)); }
check_eq() {  # check_eq 描述 实际 期望
    if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1: 期望 '$3' 实得 '$2'"; fi
}

echo "== 1. 构建 =="
make -s all >/dev/null 2>&1 || { echo "构建失败，先跑一次 make 看错误"; exit 1; }
[ -f libspoof.dylib ] && ok "libspoof.dylib 已生成" || bad "libspoof.dylib 缺失"
codesign -v libspoof.dylib 2>/dev/null && ok "libspoof.dylib 签名有效" || bad "libspoof.dylib 未签名"

echo "== 2. 真实值（无注入）=="
real=$(./probe)
echo "$real" | sed 's/^/    /'
real_uuid=$(printf '%s\n' "$real" | sed -n 's/^iokit_uuid=//p')
real_mac=$(printf '%s\n' "$real" | sed -n 's/^getifaddrs:en0=//p')
[ -n "$real_uuid" ] && ok "拿到真实 IOPlatformUUID" || bad "读不到真实 IOPlatformUUID"
[ "$real_uuid" != "$FAKE_UUID" ] && ok "真实 UUID 与伪造值不同（对照有效）" || bad "对照无效"

echo "== 3. 注入后 (spoofwrap, 全字段) =="
spoofed=$(./spoofwrap -u "$FAKE_UUID" -s "$FAKE_SERIAL" -m "$FAKE_MAC" \
                     -b "$FAKE_MLB" -o "$FAKE_MODEL" -n "$FAKE_HOSTNAME" \
                     -d "$FAKE_DISK_UUID" ./probe)
echo "$spoofed" | sed 's/^/    /'

check_eq "iokit_uuid"    "$(printf '%s\n' "$spoofed" | sed -n 's/^iokit_uuid=//p')"    "$FAKE_UUID"
check_eq "props_uuid"    "$(printf '%s\n' "$spoofed" | sed -n 's/^props_uuid=//p')"    "$FAKE_UUID"
check_eq "gethostuuid"   "$(printf '%s\n' "$spoofed" | sed -n 's/^gethostuuid=//p')"   "$FAKE_UUID"
check_eq "iokit_serial"  "$(printf '%s\n' "$spoofed" | sed -n 's/^iokit_serial=//p')"  "$FAKE_SERIAL"
check_eq "iokit_serial_raw" "$(printf '%s\n' "$spoofed" | sed -n 's/^iokit_serial_raw=//p')" "$FAKE_SERIAL"
check_eq "iokit_mlb"     "$(printf '%s\n' "$spoofed" | sed -n 's/^iokit_mlb=//p')"     "$FAKE_MLB"
check_eq "iokit_model"   "$(printf '%s\n' "$spoofed" | sed -n 's/^iokit_model=//p')"   "$FAKE_MODEL"
check_eq "hostname"      "$(printf '%s\n' "$spoofed" | sed -n 's/^hostname=//p')"      "$FAKE_HOSTNAME"
check_eq "sysctl_hw_model"  "$(printf '%s\n' "$spoofed" | sed -n 's/^sysctl_hw_model=//p')"  "$FAKE_MODEL"
check_eq "sysctl_hw_machine" "$(printf '%s\n' "$spoofed" | sed -n 's/^sysctl_hw_machine=//p')" "$FAKE_MODEL"
check_eq "sysctl_hostname"  "$(printf '%s\n' "$spoofed" | sed -n 's/^sysctl_hostname=//p')"  "$FAKE_HOSTNAME"
check_eq "vol_uuid(/)"  "$(printf '%s\n' "$spoofed" | sed -n 's/^vol_uuid(\/)=//p')"   "$FAKE_DISK_UUID"

n_disk=$(printf '%s\n' "$spoofed" | grep -c '^iomedia_uuid\[')
bad_disk=$(printf '%s\n' "$spoofed" | grep '^iomedia_uuid\[' | grep -vc "=$FAKE_DISK_UUID$")
[ "$n_disk" -gt 0 ] && [ "$bad_disk" -eq 0 ] \
    && ok "iomedia_uuid 的 $n_disk 个磁盘全部改写" \
    || bad "iomedia_uuid: 共 $n_disk 条，其中 $bad_disk 条未改写"

# IOKit MAC properties change; network API results remain byte-for-byte equal.
for src in getifaddrs sysctl3 sysctl6; do
    baseline=$(printf '%s\n' "$real" | grep "^$src:")
    actual=$(printf '%s\n' "$spoofed" | grep "^$src:")
    [ -n "$baseline" ] && [ "$baseline" = "$actual" ] \
        && ok "$src 保留原始网络 MAC（包括隐私占位值）" \
        || bad "$src 网络返回值被改动或没有覆盖"
done
python3 tests/test_mac_interfaces.py && ok "IOKit 每网卡派生、唯一性、稳定性与覆盖通过" || bad "IOKit 网卡策略验证失败"

echo "== 4. 隐私占位值保留 =="
check_eq "getifaddrs:en0 保持系统原值" \
    "$(printf '%s\n' "$spoofed" | sed -n 's/^getifaddrs:en0=//p')" "$real_mac"

echo "== 5. IOKit 单网卡覆盖 (-i)，仅配置 MAC =="
over=$(./spoofwrap -m "$FAKE_MAC" -i "en0=$ALT_MAC" ./probe)
for src in iokitmac_create iokitmac_search iokitmac_props; do
    got=$(printf '%s\n' "$over" | sed -n "s/^$src:en0:IOMACAddress=//p")
    check_eq "$src:en0 (覆盖)" "$got" "$ALT_MAC"
done
check_eq "单网卡覆盖不修改网络 API" "$(printf '%s\n' "$over" | sed -n 's/^getifaddrs:en0=//p')" "$real_mac"

echo "== 6. 调试输出 =="
dbg=$(./spoofwrap -v -u "$FAKE_UUID" -m "$FAKE_MAC" ./probe 2>&1 >/dev/null)
printf '%s\n' "$dbg" | grep -q '^\[spoof\]' && ok "SPOOF_VERBOSE 生效" || bad "没有调试输出"

echo "== 7. 未配置的项不应被改动 =="
only_uuid=$(./spoofwrap -u "$FAKE_UUID" ./probe)
got_mac=$(printf '%s\n' "$only_uuid" | sed -n 's/^getifaddrs:en0=//p')
check_eq "只设 UUID 时 en0 仍为真实值" "$got_mac" "$real_mac"
check_eq "只设 UUID 时 model 仍为真实值" \
    "$(printf '%s\n' "$only_uuid" | sed -n 's/^iokit_model=//p')" \
    "$(printf '%s\n' "$real" | sed -n 's/^iokit_model=//p')"
check_eq "只设 UUID 时磁盘 UUID 仍为真实值" \
    "$(printf '%s\n' "$only_uuid" | sed -n 's/^vol_uuid(\/)=//p')" \
    "$(printf '%s\n' "$real" | sed -n 's/^vol_uuid(\/)=//p')"
check_eq "只设 UUID 时 hostname 仍为真实值" \
    "$(printf '%s\n' "$only_uuid" | sed -n 's/^hostname=//p')" \
    "$(printf '%s\n' "$real" | sed -n 's/^hostname=//p')"

echo "== 8. 真实系统工具（ioreg）=="
# ioreg 是 arm64e 平台二进制，靠 dylib 的 arm64e slice 才能注入
ioreg_out=$(./spoofwrap -u "$FAKE_UUID" /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null)
if printf '%s\n' "$ioreg_out" | grep -qi "$FAKE_UUID"; then
    ok "ioreg 读到伪造 UUID"
else
    bad "ioreg 未被注入（检查 dylib 是否含 arm64e slice）"
fi
if printf '%s\n' "$ioreg_out" | grep -qi "$real_uuid"; then
    bad "ioreg 泄漏了真实 UUID"
else
    ok "ioreg 未泄漏真实 UUID"
fi

echo "== 9. 进程级语言与时区 =="
clang -O2 tests/region_probe.c -o gui/build/region_probe -framework CoreFoundation -framework SystemConfiguration || { echo "区域探针构建失败"; exit 1; }
region_out=$(./spoofwrap --timezone America/New_York --locale en_US --languages en-US,zh-Hans-US ./gui/build/region_probe)
check_eq "CFLocaleCopyCurrent" "$(printf '%s\n' "$region_out" | sed -n 's/^cf_locale=//p')" "en_US"
check_eq "CFPreferences AppleLocale" "$(printf '%s\n' "$region_out" | sed -n 's/^cf_pref_locale=//p')" "en_US"
printf '%s\n' "$region_out" | grep -q 'America/New_York' && ok "CFTimeZoneCopyDefault 使用指定时区" || bad "CoreFoundation 时区未覆盖"
printf '%s\n' "$region_out" | grep -q 'en-US' && printf '%s\n' "$region_out" | grep -q 'zh-Hans-US' && ok "首选语言及顺序已覆盖" || bad "首选语言未覆盖"
printf '%s\n' "$region_out" | grep -q '^posix_time=.*-0[45]00' && ok "POSIX localtime 使用指定时区" || bad "POSIX 时区未覆盖"
printf '%s\n' "$region_out" | grep -q '^system_proxy=' && ok "SystemConfiguration 代理查询不会触发偏好空指针" || bad "SystemConfiguration 代理查询失败"
printf '%s\n' "$region_out"

echo "== 9.1 系统时区文件、偏好枚举与 POSIX 回退 =="
clang -O2 tests/region_file_probe.c -o gui/build/region_file_probe -framework CoreFoundation || { echo "区域文件探针构建失败"; exit 1; }
region_files=$(./spoofwrap --timezone Asia/Tokyo --locale ja_JP --languages ja-JP -- ./gui/build/region_file_probe)
printf '%s\n' "$region_files"
failed_region_files=$(printf '%s\n' "$region_files" | grep -c '^FAIL=')
[ "$failed_region_files" -eq 0 ] && ok "readlink/realpath/open/stat/TZif/tzset 与 defaults 枚举一致" || bad "系统时区或偏好读取仍有泄漏"
python_zone=$(./spoofwrap --timezone Asia/Tokyo -- /usr/bin/python3 -c 'import os,time; os.environ.pop("TZ",None); time.tzset(); print(time.tzname, os.getenv("TZ"))')
printf '%s\n' "$python_zone" | grep -q "('JST', 'JST') None" && ok "Python 清除 TZ 后 tzset 仍使用目标时区" || bad "Python 清除 TZ 后回退真实时区"

echo "== 10. 边界与错误处理 =="
# 非法 MAC：应只警告，不影响其它 hook，进程正常退出
out=$(./spoofwrap -m "not-a-mac" -u "$FAKE_UUID" ./probe 2>/dev/null)
[ "$(printf '%s\n' "$out" | sed -n 's/^iokit_uuid=//p')" = "$FAKE_UUID" ] \
    && ok "非法 MAC 不影响 UUID 改写" || bad "非法 MAC 导致 UUID 改写失效"
[ "$(printf '%s\n' "$out" | sed -n 's/^getifaddrs:en0=//p')" = "$real_mac" ] \
    && ok "非法 MAC 时保持真实值" || bad "非法 MAC 被错误应用"

# 12 位无分隔符的 MAC 写法也要认
out=$(./spoofwrap -m 021122334455 ./probe 2>/dev/null)
expected_en0=$(python3 -c 'import hashlib; d=hashlib.sha256(b"dolos/mac/v1\0"+bytes.fromhex("021122334455")+b"en0").digest(); print(":".join(f"{b:02x}" for b in b"\x02"+d[1:6]))')
[ "$(printf '%s\n' "$out" | sed -n 's/^iokitmac_create:en0:IOMACAddress=//p')" = "$expected_en0" ] \
    && ok "支持 aabbccddeeff 写法" || bad "不支持无分隔符 MAC"

# -i 格式错误应报错退出（非 0）
./spoofwrap -i "en0" ./probe >/dev/null 2>&1
[ $? -ne 0 ] && ok "-i 格式错误时以非 0 退出" || bad "-i 格式错误却成功退出"

# -p 应明确告知不支持并退出
./spoofwrap -p 1234 >/dev/null 2>&1
[ $? -eq 2 ] && ok "-p 明确报错" || bad "-p 未正确处理"

# 未知选项 / 缺少目标程序
./spoofwrap -Z ./probe >/dev/null 2>&1; [ $? -eq 2 ] && ok "未知选项被拒绝" || bad "未知选项未拒绝"
./spoofwrap >/dev/null 2>&1;            [ $? -eq 2 ] && ok "无目标程序时打印用法" || bad "无目标程序处理错误"

# 完全不给配置：应是纯 no-op
out=$(./spoofwrap ./probe 2>/dev/null)
[ "$(printf '%s\n' "$out" | sed -n 's/^iokit_uuid=//p')" = "$real_uuid" ] \
    && ok "无配置时不做任何改写" || bad "无配置时仍改写了 UUID"

# 退出码透传
./spoofwrap -u "$FAKE_UUID" /bin/sh -c 'exit 42' 2>/dev/null
[ $? -eq 42 ] && ok "目标进程退出码正确透传" || bad "退出码未透传"

echo
printf '结果: %d 通过, %d 失败\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
