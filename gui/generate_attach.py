"""Build an attach-only variant of the existing C engine; original source is unchanged."""
import json
import pathlib
import re
import sys

source = pathlib.Path(sys.argv[1]).read_text()
output = pathlib.Path(sys.argv[2])
objc_output = output.with_name("attach_objc.m")
# Interposed functions are static in the launch build. Keep the same symbols
# in the attach library even when its original-function pointers start NULL;
# the runtime supplies those pointers after resolving optional private APIs.
source = re.sub(r"^static ((?:[A-Za-z_]\w*\s+)+(?:\*+\s*)?)(my_\w+)\(", r"\1\2(", source, flags=re.M)
pairs = re.findall(r"^DYLD_INTERPOSE\((\w+),\s*([^\s)]+)\)", source, re.M)
if not pairs:
    raise SystemExit("No interpose functions found; refusing to build an empty attach engine.")
source, count = re.subn(
    r"#define DYLD_INTERPOSE[\s\S]*?(?=/\* -+ 调用日志)",
    "", source, count=1)
if count != 1:
    raise SystemExit("The C interpose declaration changed; update generate_attach.py.")
source = re.sub(r"^DYLD_INTERPOSE\(.*$", "", source, flags=re.M)
prefix = [
    "#include <stdarg.h>",
    "const char *gui_getenv(const char *key);",
    "#define getenv gui_getenv",
    "int gui_fprintf(FILE *stream, const char *format, ...);",
    "#define fprintf gui_fprintf",
    "extern void spoof_install_storefront(void) __attribute__((weak_import));",
]
for replacement, original in pairs:
    prefix += [
        f"__typeof__(&{original}) gui_original_{original} = NULL;",
        f"#define {original} (*gui_original_{original})",
    ]
marker = re.search(r"/\* -+ 调用日志", source)
source = source[:marker.start()] + "\n".join(prefix) + "\n\n" + source[marker.start():]
source += r"""
/* Private configuration: never modifies the target process environment. */
static struct { char *key; char *value; } gui_values[64];
static int gui_count;
void (*gui_log_callback)(const char *) = NULL;
int gui_fprintf(FILE *stream, const char *format, ...) {
    (void)stream;
    char buffer[2048];
    va_list args;
    va_start(args, format);
    int length = vsnprintf(buffer, sizeof(buffer), format, args);
    va_end(args);
    if (gui_log_callback) gui_log_callback(buffer);
    return length;
}
const char *gui_getenv(const char *key) {
    for (int i = 0; i < gui_count; ++i)
        if (strcmp(gui_values[i].key, key) == 0) return gui_values[i].value;
    return NULL;
}
void gui_reset(void) {
    for (int i = 0; i < gui_count; ++i) {
        free(gui_values[i].key); free(gui_values[i].value);
    }
    gui_count = 0;
    memset(&g_cfg, 0, sizeof(g_cfg));
}
int gui_set_value(const char *key, const char *value) {
    if (gui_count >= 64 || !key || !value) return 0;
    char *k = strdup(key), *v = strdup(value);
    if (!k || !v) { free(k); free(v); return 0; }
    gui_values[gui_count].key = k;
    gui_values[gui_count++].value = v;
    return 1;
}
void gui_initialize(void) {
    spoof_init();
    load_cfg();
    /* Module.load runs before attach.js supplies the private configuration.
     * Install Objective-C hooks only after gui_getenv has the selected region. */
    if (spoof_install_storefront) spoof_install_storefront();
}
"""
output.write_text(source)
output.with_suffix(".json").write_text(json.dumps(pairs))
objc_source = (output.parent.parent.parent / "spoof_objc.m").read_text()
objc_source = '#define getenv gui_getenv\n#define fprintf gui_fprintf\n' + objc_source
objc_output.write_text(objc_source)
