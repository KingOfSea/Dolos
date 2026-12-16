"""Control a Frida session through stdin. EOF detaches, never terminates the target."""
import json
import pathlib
import sys
import threading
import select
import os

def main():
    try:
        import frida
    except ImportError:
        print("ERROR: 当前 Python 未安装 frida。运行 gui/setup-frida.sh，然后在 UI 中选择 gui/.venv/bin/python3。", flush=True)
        return 2
    session = script = None
    stopped = threading.Event()
    target_detached = threading.Event()
    try:
        request = json.loads(sys.stdin.readline())
        session = frida.get_local_device().attach(int(request["pid"]))
        def detached(reason, crash=None):
            print("DETACHED: " + reason, flush=True)
            target_detached.set()
            stopped.set()
        session.on("detached", detached)
        script_path = pathlib.Path(request["script"])
        script = session.create_script(script_path.read_text())
        script.on("message", lambda message, data: print(json.dumps(message, ensure_ascii=False), flush=True))
        script.load()
        pairs = json.loads(script_path.with_name("attach_engine.json").read_text())
        count = script.exports_sync.configure(request["library"], request["config"], pairs)
        print(f"READY: 已连接 PID {request['pid']}，安装 {count} 个读取拦截。", flush=True)
        while not stopped.is_set():
            readable, _, _ = select.select([sys.stdin], [], [], 0.1)
            if readable:
                os.read(sys.stdin.fileno(), 1)
                stopped.set()
        if not target_detached.is_set():
            script.exports_sync.detach()
            print("STOPPED: 已恢复原读取函数，目标进程继续运行。", flush=True)
        return 0
    except Exception as error:
        print("ERROR: " + str(error), flush=True)
        return 1
    finally:
        if script:
            try:
                script.unload()
            except Exception:
                pass
        if session:
            try:
                session.detach()
            except Exception:
                pass

if __name__ == "__main__":
    sys.exit(main())
