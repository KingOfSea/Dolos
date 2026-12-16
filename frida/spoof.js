/*
 * Standalone Frida example: change IOKit UUID/serial/MAC properties only.
 * Network API MACs and privacy placeholders remain unchanged.
 * For per-interface overrides and the full field set, use Dolos's
 * attach mode, which shares the C engine with spoofwrap.
 */
'use strict';
const CFG = {
    uuid: '7E3A9C10-4B2D-4F58-9A61-0C5D2E8F1B33',
    serial: 'C02XFAKE1234',
    mac: '02:11:22:33:44:55', // Stable seed, not a shared address.
    macPrefixLength: 1,
    verbose: true
};
function setConfig(patch) { Object.assign(CFG, patch); }
function exported(name) {
    if (typeof Module.getGlobalExportByName === 'function') return Module.getGlobalExportByName(name);
    return Module.getExportByName(null, name);
}
function native(name, result, args) {
    const call = new NativeFunction(exported(name), result, args);
    // Frida represents native long/ulong as Int64/UInt64 on some runtimes.
    return result === 'long' || result === 'ulong' ? (...values) => Number(call(...values).toString()) : call;
}
const CF = {
    type: native('CFGetTypeID', 'ulong', ['pointer']),
    stringType: native('CFStringGetTypeID', 'ulong', []),
    dataType: native('CFDataGetTypeID', 'ulong', []),
    dictionaryType: native('CFDictionaryGetTypeID', 'ulong', []),
    string: native('CFStringGetCString', 'bool', ['pointer', 'pointer', 'long', 'uint']),
    createString: native('CFStringCreateWithCString', 'pointer', ['pointer', 'pointer', 'uint']),
    dataLength: native('CFDataGetLength', 'long', ['pointer']),
    dataBytes: native('CFDataGetBytePtr', 'pointer', ['pointer']),
    createData: native('CFDataCreate', 'pointer', ['pointer', 'pointer', 'long']),
    count: native('CFDictionaryGetCount', 'long', ['pointer']),
    items: native('CFDictionaryGetKeysAndValues', 'void', ['pointer', 'pointer', 'pointer']),
    set: native('CFDictionarySetValue', 'void', ['pointer', 'pointer', 'pointer']),
    release: native('CFRelease', 'void', ['pointer'])
};
function cfString(value) {
    if (value.isNull() || CF.type(value) !== CF.stringType()) return null;
    const buffer = Memory.alloc(512);
    return CF.string(value, buffer, 512, 0x08000100) ? buffer.readUtf8String() : null;
}
function macBytes(text) {
    if (!text || !/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/i.test(text)) return null;
    return text.split(':').map(x => parseInt(x, 16));
}
function protectedMAC(bytes) {
    return (bytes[0] === 2 && bytes.slice(1).every(x => x === 0)) ||
        bytes.every(x => x === 0) || bytes.every(x => x === 255);
}

let originalDepth = 0;
const IO = {
    property: native('IORegistryEntryCreateCFProperty', 'pointer', ['uint', 'pointer', 'pointer', 'uint']),
    search: native('IORegistryEntrySearchCFProperty', 'pointer', ['uint', 'pointer', 'pointer', 'pointer', 'uint']),
    matching: native('IOServiceMatching', 'pointer', ['pointer']),
    services: native('IOServiceGetMatchingServices', 'int', ['uint', 'pointer', 'pointer']),
    next: native('IOIteratorNext', 'uint', ['uint']),
    release: native('IOObjectRelease', 'int', ['uint'])
};
const sha256 = native('CC_SHA256', 'pointer', ['pointer','uint','pointer']);
function originalCall(call) {
    originalDepth++;
    try { return call(); } finally { originalDepth--; }
}
function stringConstant(text) { return CF.createString(ptr(0), Memory.allocUtf8String(text), 0x08000100); }
function bsdName(entry) {
    if (!entry) return null;
    const key = stringConstant('BSD Name');
    let value = ptr(0);
    try {
        value = originalCall(() => IO.property(entry, key, ptr(0), 0));
        return cfString(value);
    } finally {
        CF.release(key);
        if (!value.isNull()) CF.release(value);
    }
}
function dataMAC(value) {
    if (value.isNull() || CF.type(value) !== CF.dataType()) return null;
    const length = CF.dataLength(value);
    if (length !== 6 && length !== 8) return null;
    const bytes = Array.from(new Uint8Array(CF.dataBytes(value).readByteArray(length)));
    if (length === 8 && (bytes[0] !== 6 || bytes[7] !== 0)) return null;
    return bytes.slice(length === 8 ? 1 : 0, length === 8 ? 7 : 6);
}
function interfaceName(entry, key, value) {
    const own = bsdName(entry);
    if (own) return own;
    const wanted = dataMAC(value);
    if (!wanted) return null;
    const iterator = Memory.alloc(4); iterator.writeU32(0);
    if (IO.services(0, IO.matching(Memory.allocUtf8String('IONetworkInterface')), iterator) !== 0) return null;
    const handle = iterator.readU32();
    let match = null, ambiguous = false;
    const extra = [stringConstant('IOMACAddress'), stringConstant('local-mac-address')];
    try {
        let item;
        while ((item = IO.next(handle))) {
            try {
                const name = bsdName(item);
                if (!name) continue;
                for (const candidate of [key, ...extra]) {
                    const source = originalCall(() => IO.search(item, Memory.allocUtf8String('IOService'), candidate, ptr(0), 3));
                    if (source.isNull()) continue;
                    let bytes;
                    try { bytes = dataMAC(source); } finally { CF.release(source); }
                    if (bytes && bytes.every((b,i) => b === wanted[i])) {
                        if (match && match !== name) ambiguous = true;
                        else match = name;
                        break;
                    }
                }
            } finally { IO.release(item); }
        }
    } finally { IO.release(handle); extra.forEach(key => CF.release(key)); }
    return ambiguous ? null : match;
}
function derivedMAC(name) {
    const seed = macBytes(CFG.mac);
    if (!seed || !name) return null;
    const prefix = CFG.macPrefixLength;
    if (!Number.isInteger(prefix) || prefix < 1 || prefix > 5) return null;
    const bytes = [...'dolos/mac/v1'].map(x => x.charCodeAt(0)).concat([0], seed, [...name].map(x => x.charCodeAt(0)));
    const input = Memory.alloc(bytes.length), output = Memory.alloc(32);
    input.writeByteArray(bytes); sha256(input, bytes.length, output);
    const digest = Array.from(new Uint8Array(output.readByteArray(32)));
    const result = seed.slice(0,prefix).concat(digest.slice(prefix,6));
    result[0] = (result[0] | 2) & 254;
    return result;
}
function macReplacement(interfaceName, key, value, allocator) {
    const mac = derivedMAC(interfaceName);
    if (!mac) return value;
    const length = CF.dataLength(value);
    if (length !== 6 && length !== 8) return value;
    const bytes = Array.from(new Uint8Array(CF.dataBytes(value).readByteArray(length)));
    let offset = 0;
    if (length === 8) {
        if (key === 'local-mac-address' || bytes[0] !== 6 || bytes[7] !== 0) return value;
        offset = 1;
    }
    if (protectedMAC(bytes.slice(offset,offset+6))) return value;
    bytes.splice(offset,6,...mac);
    const storage = Memory.alloc(length); storage.writeByteArray(bytes);
    const replacement = CF.createData(allocator,storage,length);
    return replacement.isNull() ? value : replacement;
}
function rewrite(key, value, allocator, entry) {
    if (value.isNull()) return value;
    const name = cfString(key);
    if (!name) return value;
    let replacement = value;
    const text = name === 'IOPlatformUUID' ? CFG.uuid : name === 'IOPlatformSerialNumber' ? CFG.serial : null;
    if (text && CF.type(value) === CF.stringType()) {
        replacement = CF.createString(allocator, Memory.allocUtf8String(text), 0x08000100);
    } else if (['local-mac-address', 'IOMACAddress', 'kIOMACAddress'].includes(name) &&
               CF.type(value) === CF.dataType()) {
        const bytes = dataMAC(value);
        if (!bytes || protectedMAC(bytes)) return value;
        replacement = macReplacement(interfaceName(entry, key, value), name, value, allocator);
    }
    if (replacement.isNull()) return value;
    if (!replacement.equals(value) && CFG.verbose) console.log('[spoof] IOKit property: ' + name);
    return replacement;
}
function hookProperty(name, keyIndex, allocatorIndex) {
    Interceptor.attach(exported(name), {
        onEnter(args) { this.ignore = originalDepth > 0; this.entry = args[0].toUInt32(); this.key = args[keyIndex]; this.allocator = args[allocatorIndex]; },
        onLeave(value) {
            if (this.ignore) return;
            const next = rewrite(this.key, value, this.allocator, this.entry);
            if (!next.equals(value)) {
                CF.release(value); // Both APIs return a retained object.
                value.replace(next);
            }
        }
    });
}
hookProperty('IORegistryEntryCreateCFProperty', 1, 2);
hookProperty('IORegistryEntrySearchCFProperty', 2, 3);
Interceptor.attach(exported('IORegistryEntryCreateCFProperties'), {
    onEnter(args) { this.ignore = originalDepth > 0; this.entry = args[0].toUInt32(); this.output = args[1]; this.allocator = args[2]; },
    onLeave(status) {
        if (this.ignore || status.toInt32() !== 0 || this.output.isNull()) return;
        const dictionary = this.output.readPointer();
        if (dictionary.isNull() || CF.type(dictionary) !== CF.dictionaryType()) return;
        const count = CF.count(dictionary);
        if (count <= 0) return;
        const keys = Memory.alloc(count * Process.pointerSize);
        const values = Memory.alloc(count * Process.pointerSize);
        CF.items(dictionary, keys, values);
        for (let i = 0; i < count; ++i) {
            const key = keys.add(i * Process.pointerSize).readPointer();
            const value = values.add(i * Process.pointerSize).readPointer();
            const next = rewrite(key, value, this.allocator, this.entry);
            if (!next.equals(value)) { CF.set(dictionary, key, next); CF.release(next); }
        }
    }
});
console.log('[spoof] IOKit hooks installed; network MAC APIs unchanged');
