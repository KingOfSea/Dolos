'use strict';
let installed = [];
let logCallback = null;
let logStorage = null;
rpc.exports = {
    configure(libraryPath, configuration, pairs) {
        if (installed.length) throw new Error('Already attached');
        const library = Module.load(libraryPath);
        logCallback = new NativeCallback(message => send({type: 'log', text: message.readUtf8String()}), 'void', ['pointer']);
        logStorage = library.getExportByName('gui_log_callback');
        logStorage.writePointer(logCallback);
        const reset = new NativeFunction(library.getExportByName('gui_reset'), 'void', []);
        const setValue = new NativeFunction(library.getExportByName('gui_set_value'), 'int', ['pointer', 'pointer']);
        const initialize = new NativeFunction(library.getExportByName('gui_initialize'), 'void', []);
        // Resolve every required export before installing anything.
        const targets = pairs.map(([replacement, original]) => ({
            name: original,
            target: Module.getGlobalExportByName(original),
            replacement: library.getExportByName(replacement),
            storage: library.getExportByName('gui_original_' + original)
        }));
        reset();
        for (const [key, value] of Object.entries(configuration)) {
            if (!key.startsWith('SPOOF_') || typeof value !== 'string') throw new Error('Invalid configuration');
            if (!setValue(Memory.allocUtf8String(key), Memory.allocUtf8String(value))) throw new Error('Configuration allocation failed');
        }
        initialize();
        try {
            for (const item of targets) {
                try {
                    const original = Interceptor.replaceFast(item.target, item.replacement);
                    item.storage.writePointer(original);
                } catch (fastError) {
                    // Short syscall stubs may require Gum's regular trampoline.
                    try {
                        Interceptor.replace(item.target, item.replacement);
                        item.storage.writePointer(item.target);
                    } catch (error) {
                        throw new Error(item.name + ': ' + error.message);
                    }
                }
                installed.push(item.target);
            }
            Interceptor.flush();
        } catch (error) {
            for (const address of installed.reverse()) Interceptor.revert(address);
            installed = [];
            Interceptor.flush();
            logStorage.writePointer(ptr(0));
            throw error;
        }
        return installed.length;
    },
    detach() {
        for (const address of installed.reverse()) Interceptor.revert(address);
        installed = [];
        Interceptor.flush();
        if (logStorage) logStorage.writePointer(ptr(0));
        logCallback = null;
    }
};
