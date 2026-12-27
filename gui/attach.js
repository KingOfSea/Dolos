'use strict';
let installed = [];
let attachedLibrary = null;
let logCallback = null;
let logStorage = null;
rpc.exports = {
    configure(libraryPath, configuration, pairs) {
        if (installed.length) throw new Error('Already attached');
        const library = Module.load(libraryPath);
        attachedLibrary = library;
        logCallback = new NativeCallback(message => send({type: 'log', text: message.readUtf8String()}), 'void', ['pointer']);
        logStorage = library.getExportByName('gui_log_callback');
        logStorage.writePointer(logCallback);
        const reset = new NativeFunction(library.getExportByName('gui_reset'), 'void', []);
        const setValue = new NativeFunction(library.getExportByName('gui_set_value'), 'int', ['pointer', 'pointer']);
        const initialize = new NativeFunction(library.getExportByName('gui_initialize'), 'void', []);
        const byAddress = new Map();
        const asmExports = {
            open_nocancel: 'open$NOCANCEL', openat_nocancel: 'openat$NOCANCEL',
            fopen: 'fopen$DARWIN_EXTSN', fopen_legacy: 'fopen',
            realpath: 'realpath$DARWIN_EXTSN', realpath_legacy: 'realpath'
        };
        for (const [replacement, cName] of pairs) {
            const runtimeName = asmExports[cName] || cName;
            const target = Module.findGlobalExportByName(runtimeName);
            if (target === null) continue;
            const key = target.toString();
            if (!byAddress.has(key)) byAddress.set(key, {
                name: runtimeName, target, replacement: library.getExportByName(replacement), aliases: []
            });
            // Different C names may resolve to one implementation. Each alias
            // must receive the same original function/trampoline pointer.
            byAddress.get(key).aliases.push(library.getExportByName('gui_original_' + cName));
        }
        const targets = [...byAddress.values()];
        reset();
        for (const [key, value] of Object.entries(configuration)) {
            if (!key.startsWith('SPOOF_') || typeof value !== 'string') throw new Error('Invalid configuration');
            if (!setValue(Memory.allocUtf8String(key), Memory.allocUtf8String(value))) throw new Error('Configuration allocation failed');
        }
        initialize();
        const swiftGetter = Module.findGlobalExportByName('$s8StoreKit10StorefrontV11countryCodeSSvg');
        if (swiftGetter) {
            const replacement = library.getExportByName('spoof_storefront_swift_country_code');
            try {
                const original = Interceptor.replaceFast(swiftGetter, replacement);
                library.getExportByName('orig_storefront_swift_country_code').writePointer(original);
                installed.push(swiftGetter);
            } catch (fastError) {
                Interceptor.replace(swiftGetter, replacement);
                library.getExportByName('orig_storefront_swift_country_code').writePointer(swiftGetter);
                installed.push(swiftGetter);
            }
        }
        for (const item of targets) {
            try {
                const original = Interceptor.replaceFast(item.target, item.replacement);
                for (const storage of item.aliases) storage.writePointer(original);
            } catch (fastError) {
                // Short syscall wrappers need the regular interceptor. Frida's
                // replacement dispatch preserves direct original call-through.
                Interceptor.replace(item.target, item.replacement);
                for (const storage of item.aliases) storage.writePointer(item.target);
            }
            installed.push(item.target);
        }
        Interceptor.flush();
        return targets.length;
    },
    detach() {
        const uninstall = attachedLibrary.getExportByName('spoof_uninstall_storefront');
        new NativeFunction(uninstall, 'void', [])();
        for (const address of installed.reverse()) Interceptor.revert(address);
        installed = [];
        Interceptor.flush();
        if (logStorage) logStorage.writePointer(ptr(0));
        logCallback = null;
        attachedLibrary = null;
    }
};
