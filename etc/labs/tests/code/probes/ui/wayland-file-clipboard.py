#!/usr/bin/env python3
"""Native file clipboard + drag integration in a fresh private Sway seat.

Run from the repository root with --ny pointing to a built compiler. The
test never connects to the inherited display or clipboard.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ny", default="build/release/ny-full")
    parser.add_argument("--output", default="build/manager-power/finish-wayland")
    parser.add_argument("--opt", default="-O0", choices=["-O0", "-O2"])
    args = parser.parse_args()
    ny = str(Path(args.ny).resolve())
    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="run-", dir=output))
    runtime = work / "runtime"
    runtime.mkdir(mode=0o700)
    (work / "tmp").mkdir()
    (output / "cache").mkdir(exist_ok=True)
    env = os.environ.copy()
    for key in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK",
                "I3SOCK", "DBUS_SESSION_BUS_ADDRESS"):
        env.pop(key, None)
    env.update(XDG_RUNTIME_DIR=str(runtime), TMPDIR=str(work / "tmp"),
               NYTRIX_CACHE_DIR=str(output / "cache"),
               WLR_BACKENDS="headless", WLR_HEADLESS_OUTPUTS="1",
               WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1",
               NY_DRIVER_OUTPUT_W="1280", NY_DRIVER_OUTPUT_H="720")
    processes = []
    logs = []

    def spawn(command, name, extra=None):
        log = (work / (name + ".log")).open("wb")
        logs.append(log)
        p = subprocess.Popen(command, env={**env, **(extra or {})},
                             stdout=log, stderr=subprocess.STDOUT)
        processes.append((name, p))
        return p

    def run(command, *, timeout=10):
        p = subprocess.run(command, env=env, capture_output=True, timeout=timeout)
        if p.returncode:
            raise RuntimeError(f"{command}: exit {p.returncode}: {p.stderr!r}")
        return p.stdout

    def wait(predicate, label, timeout=30):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            value = predicate()
            if value:
                return value
            time.sleep(.025)
        raise AssertionError("timeout: " + label)

    def await_file(path, timeout=30):
        return wait(lambda: path if path.exists() else None, str(path), timeout)

    def read(path):
        return path.read_bytes() if path.exists() else b""

    def command(client, text):
        (client / "reply").unlink(missing_ok=True)
        (client / "command.tmp").write_text(text)
        (client / "command.tmp").rename(client / "cmd")
        await_file(client / "reply")
        # The client publishes the reply by atomic rename.
        return (client / "reply").read_bytes()

    def expect(client, text, expected):
        actual = command(client, text)
        assert actual == expected, (client.name, text, expected, actual)

    def expect_offer(client, text, expected):
        # A selection replacement is delivered asynchronously to the focused
        # wl_data_device. Data-control may see it before the app does.
        actual = b""
        def check():
            nonlocal actual
            actual = command(client, text)
            return actual == expected
        try:
            wait(check, client.name + " " + text, 10)
        except AssertionError as error:
            raise AssertionError((client.name, text, expected, actual)) from error

    def sway(command):
        result = json.loads(run(["swaymsg", "-r", command]))
        assert all(r["success"] for r in result), result

    def paste(mime, expected):
        # Wait for the compositor to process an asynchronous set_selection.
        def check():
            try:
                return run(["wl-paste", "-n", "-t", mime], timeout=2) == expected
            except (subprocess.TimeoutExpired, RuntimeError):
                return False
        wait(check, "paste " + mime)

    def external(mime, payload, name):
        data = work / (name + ".data")
        data.write_bytes(payload)
        log = (work / (name + ".log")).open("wb")
        logs.append(log)
        with data.open("rb") as f:
            p = subprocess.Popen(["wl-copy", "-f", "-t", mime], env=env,
                                 stdin=f, stdout=log, stderr=subprocess.STDOUT)
        processes.append((name, p))
        paste(mime, payload)

    cfg = work / "sway.conf"
    cfg.write_text("output * mode 1280x720 scale 1\nxwayland disable\n"
                   "focus_follows_mouse no\nseat seat0 fallback true\n")
    print("Private Wayland fixture:", work, flush=True)
    try:
        compositor = spawn(["sway", "--config", str(cfg)], "sway")
        sock = wait(lambda: next((p for p in runtime.glob("wayland-*")
                                  if p.is_socket()), None), "Wayland socket")
        ipc = wait(lambda: next(iter(runtime.glob("sway-ipc.*.sock")), None),
                   "Sway IPC socket")
        env.update(WAYLAND_DISPLAY=sock.name, SWAYSOCK=str(ipc))
        driver = [ny, "--native-only", args.opt, "--no-progress",
                  "etc/labs/ytool.ny", "--", "wayland"]
        print(run(driver + ["probe"], timeout=45).decode().strip(), flush=True)
        a, b = work / "a", work / "b"
        a.mkdir()
        b.mkdir()
        file = work / "real file # ü.txt"
        file.write_bytes(b"fixture bytes")
        bulk = work / "bulk"
        bulk.mkdir()
        large_payload = bytearray()
        count = 0
        # Cross the old fixed 64 KiB receive boundary with a real multi-file
        # offer. Every advertised URI names an existing local file.
        while len(large_payload) <= 65535:
            path = bulk / (f"{count:04}-" + "long-name-" * 12 + ".txt")
            path.write_bytes(b"fixture bytes")
            large_payload.extend(path.as_uri().encode() + b"\r\n")
            count += 1
        manifest = work / "bulk.uri"
        manifest.write_bytes(large_payload)
        url = file.as_uri().encode()
        uri_payload = url + b"\r\n"
        gnome_cut = b"cut\n" + url
        gnome_copy = b"copy\n" + url
        text_mime = "text/plain;charset=utf-8"
        uri_mime = "text/uri-list"
        gnome_mime = "x-special/gnome-copied-files"
        steps = [
            ("key-a", "key 30"),
            ("click-a", "click 240 200"),
            ("key-b", "key 30"),
            ("key-a-again", "key 30"),
            ("drag-a", "move 240 200\nsleep 0.3\ndown\nwait_file " +
             str(a / "started") + "\nsleep 0.5\nmove 840 200\nsleep 1\nup"),
            ("key-b-again", "key 30"),
            ("drag-b", "move 840 200\nsleep 0.3\ndown\nwait_file " +
             str(b / "started") + "\nsleep 0.5\nmove 240 200\nsleep 1\nup"),
            ("drag-large", "move 240 200\nsleep 0.3\ndown\nwait_file " +
             str(a / "started") + "\nsleep 0.5\nmove 840 200\nsleep 1\nup"),
            ("drag-invalid", "move 240 200\nsleep 0.3\ndown\nwait_file " +
             str(a / "started") + "\nsleep 0.5\nmove 840 200\nsleep 1\nup\nsleep 0.5\nlog invalid-drop-complete"),
            ("drag-recovery", "move 240 200\nsleep 0.3\ndown\nwait_file " +
             str(a / "started") + "\nsleep 0.5\nmove 840 200\nsleep 1\nup"),
            ("driver-done", "sleep 0.2"),
        ]
        script = work / "seat.script"
        script.write_text("\n".join("wait_file " + str(work / name) +
                                    "\n" + body for name, body in steps) + "\n")
        seat = spawn(driver + ["run", str(script)], "seat")
        apps = []
        for client, title in ((a, "Ny clipboard A"), (b, "Ny clipboard B")):
            apps.append(spawn([ny, "--native-only", args.opt, "--warn=none",
                               "etc/labs/tests/code/probes/ui/wayland-file-clipboard-client.ny"],
                              client.name, {"NY_WL_TEST_CLIENT": str(client),
                                            "NY_WL_TEST_FILE": str(file),
                                            "NY_WL_TEST_LIST": str(manifest),
                                            "NY_WL_TEST_TITLE": title}))
            await_file(client / "ready", 90)
        sway('[title="Ny clipboard A"] floating enable, resize set width 480 height 300, move position 40 80')
        sway('[title="Ny clipboard B"] floating enable, resize set width 480 height 300, move position 640 80')

        def focus(client):
            title = "Ny clipboard " + client.name.upper()
            sway(f'[title="{title}"] focus')
            wait(lambda: read(client / "focus") == b"in", "focus " + client.name)

        def trigger(name, client=None, ack=None):
            if client and ack:
                old = read(client / ack)
            (work / name).touch()
            if client and ack:
                wait(lambda: read(client / ack) != old and read(client / ack),
                     name + " input received")

        # A focus enter alone must not invent a serial or claim ownership.
        focus(a)
        expect(a, "set-text", b"false")
        trigger("key-a", a, "key")
        expect(a, "set-text", b"true")
        paste(text_mime, "Nytrix text ü".encode())
        trigger("click-a", a, "release")
        expect(a, "set-cut", b"true")
        paste(text_mime, b"Nytrix file text")
        paste(uri_mime, uri_payload)
        paste(gnome_mime, gnome_cut)
        expect(a, "try-drag", b"false")
        expect(b, "set-text", b"false")
        paste(gnome_mime, gnome_cut)
        focus(b)
        expect(a, "set-text", b"false")
        expect(b, "set-text", b"false")
        expect_offer(b, "get-text", b"Nytrix file text")
        expect_offer(b, "get-files", gnome_mime.encode() + b"\n" + gnome_cut)
        print("PASS outgoing text, URI, GNOME cut and focus serials", flush=True)

        external(text_mime, "External text ß".encode(), "external-text")
        expect_offer(b, "get-text", "External text ß".encode())
        external(uri_mime, uri_payload, "external-uri")
        expect_offer(b, "get-files", uri_mime.encode() + b"\n" + uri_payload)
        external(gnome_mime, gnome_cut, "external-cut")
        expect_offer(b, "get-files", gnome_mime.encode() + b"\n" + gnome_cut)
        trigger("key-b", b, "key")
        expect(b, "set-copy", b"true")
        paste(gnome_mime, gnome_copy)
        paste(uri_mime, uri_payload)
        print("PASS incoming text, URI, GNOME cut and replacement", flush=True)

        focus(a)
        trigger("key-a-again", a, "key")
        expect(a, "set-cut", b"true")
        paste(gnome_mime, gnome_cut)
        expect(a, "arm", b"armed")
        trigger("drag-a")
        await_file(a / "started")
        assert read(a / "started") == b"true"
        await_file(b / "drop")
        assert read(b / "drop") == uri_payload
        paste(gnome_mime, gnome_cut)
        paste(text_mime, b"Nytrix file text")
        paste(uri_mime, uri_payload)
        focus(b)
        expect_offer(b, "get-files", gnome_mime.encode() + b"\n" + gnome_cut)
        trigger("key-b-again", b, "key")
        expect(b, "set-copy", b"true")
        expect(b, "arm", b"armed")
        trigger("drag-b")
        await_file(b / "started")
        assert read(b / "started") == b"true"
        await_file(a / "drop")
        assert read(a / "drop") == uri_payload
        paste(gnome_mime, gnome_copy)
        paste(text_mime, b"Nytrix copy text")
        paste(uri_mime, uri_payload)
        print("PASS native URI drags in both directions preserve clipboard", flush=True)
        focus(a)
        (a / "started").unlink()
        (b / "drop").unlink()
        expect(b, "expect-large", b"ready")
        expect(a, "arm-large", b"armed")
        trigger("drag-large")
        await_file(a / "started")
        assert read(a / "started") == b"true"
        await_file(b / "drop")
        assert read(b / "drop") == large_payload
        paste(gnome_mime, gnome_copy)
        print(f"PASS native multi-file drag ({count} paths, {len(large_payload)} bytes)", flush=True)
        focus(a)
        (a / "started").unlink()
        (b / "drop").unlink()
        expect(a, "arm-invalid", b"armed")
        trigger("drag-invalid")
        await_file(a / "started")
        assert read(a / "started") == b"true"
        wait(lambda: b"invalid-drop-complete" in read(work / "seat.log"),
             "malformed drag completed")
        assert not (b / "drop").exists(), "remote URI must not emit a file drop"
        expect(b, "get-text", b"Nytrix copy text")
        focus(a)
        (a / "started").unlink()
        expect(a, "arm", b"armed")
        trigger("drag-recovery")
        await_file(a / "started")
        assert read(a / "started") == b"true"
        await_file(b / "drop")
        assert read(b / "drop") == uri_payload
        paste(gnome_mime, gnome_copy)
        print("PASS malformed URI rejection and next drag recovery", flush=True)
        trigger("driver-done")
        assert seat.wait(timeout=10) == 0, "virtual seat driver exit"
        # Destroying the virtual devices removes seat capabilities. Reattach
        # a new driver while both application connections stay open.
        expect_offer(a, "seat", b"--")
        expect_offer(b, "seat", b"--")
        second_script = work / "seat-reconnect.script"
        second_script.write_text("wait_file " + str(work / "reconnect-key") +
                                 "\nkey 30\nwait_file " +
                                 str(work / "reconnect-done") + "\n")
        seat2 = spawn(driver + ["run", str(second_script)], "seat-reconnect")
        expect_offer(a, "seat", b"kp")
        expect_offer(b, "seat", b"kp")
        focus(a)
        expect(a, "seat", b"kp")
        trigger("reconnect-key", a, "key")
        expect(a, "set-text", b"true")
        paste(text_mime, "Nytrix text ü".encode())
        trigger("reconnect-done")
        assert seat2.wait(timeout=10) == 0, "reconnected virtual seat driver exit"
        print("PASS virtual seat removal and reacquisition", flush=True)
        for client, app in zip((a, b), apps):
            expect(client, "quit", b"quit")
            assert app.wait(timeout=15) == 0, (client.name, "client exit")
        assert compositor.poll() is None, "private compositor survived"
        print("WAYLAND-FILE-CLIPBOARD-OK", flush=True)
    finally:
        for name, proc in reversed(processes):
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            print(f"{name}: exit {proc.returncode}", flush=True)
        for log in logs:
            log.close()


if __name__ == "__main__":
    main()
