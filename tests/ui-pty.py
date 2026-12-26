"""Real pseudo-terminal width and color detection; no host operations."""
import errno
import fcntl
import os
import pty
import re
import select
import struct
import subprocess
import tempfile
import termios
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SGR = re.compile(r"\x1b\[[0-9;]*m")
SCRIPT = r'''
source ./vpsmenu.sh
set -e
clear() { :; }
UI_HOST=very-long-hostname-for-layout-testing.example.invalid
OS_PRETTY="Ubuntu 24.04 LTS"
header "Длинное название раздела"
ui_section "Очень длинный заголовок диагностического раздела без потери информации"
menu_item 1 "Очень длинный пункт меню с переносом текста"
menu_item 16 "VPS Doctor — диагностика сервера"
menu_item 0 "Назад"
ui_kv "Служба" "$(badge ok 'Работает')" 12
ui_meter "RAM" 82 "Доступная память и длинное описание"
ui_line bad "Ошибка"
ui_line warn "Предупреждение"
ui_line unknown "Не подтверждено"
ui_line ok "Готово"
printf 'WIDTH=%s KEYS=%s\n' "$UI_W" "${UI_MENU_ITEMS[*]}"
status_panel() { ui_kv "SSH" "$(badge ok 'root запрещён')"; }
main_menu_render
printf 'MAINKEYS=%s\n' "${#UI_MENU_ITEMS[@]}"
[[ "${UI_MENU_ITEMS[*]}" == 'd s a n m l 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 0' ]]
'''
for width in (24, 32, 48, 64, 78):
    for term, no_color, color, extended in (
        ("xterm-256color", None, True, True),
        ("xterm", None, True, False),
        ("xterm-256color", "1", False, False),
        ("xterm-256color", "", False, False),
        ("dumb", None, False, False),
    ):
        with tempfile.TemporaryDirectory() as tmp:
            env = os.environ.copy()
            env.update(TERM=term, LC_ALL="C.UTF-8", VPSMENU_SOURCE_ONLY="1",
                       VPSMENU_LOG_FILE=tmp+"/log", VPSMENU_CONF_FILE=tmp+"/conf",
                       VPSMENU_STATE_DIR=tmp+"/state")
            env.pop("COLUMNS", None)
            env.pop("LINES", None)
            env.pop("COLORTERM", None)
            if no_color is None:
                env.pop("NO_COLOR", None)
            else:
                env["NO_COLOR"] = no_color
            master, slave = pty.openpty()
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, width, 0, 0))
            proc = subprocess.Popen(["bash", "-c", SCRIPT], cwd=ROOT, env=env,
                                    stdin=subprocess.DEVNULL, stdout=slave, stderr=slave)
            os.close(slave)
            data = bytearray()
            try:
                while True:
                    ready, _, _ = select.select([master], [], [], 10)
                    if not ready:
                        raise TimeoutError("terminal render timed out")
                    try:
                        part = os.read(master, 65536)
                    except OSError as exc:
                        if exc.errno == errno.EIO:
                            break
                        raise
                    if not part:
                        break
                    data.extend(part)
                assert proc.wait(timeout=5) == 0, data
            finally:
                os.close(master)
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
            output = data.decode("utf-8")
            assert bool(SGR.search(output)) == color, (width, color, output)
            if extended:
                for tone in (183, 246, 114, 179, 203, 109):
                    assert f"38;5;{tone}m" in output, (width, tone, output)
            else:
                assert "38;5;" not in output, (width, term, output)
                if color:
                    assert "\x1b[35m" in output and "\x1b[33m" in output
            plain = SGR.sub("", output)
            assert f"WIDTH={width} KEYS=1 16 0" in plain, plain
            assert "MAINKEYS=23" in plain, plain
            assert "без потери информации" in " ".join(line.strip() for line in plain.splitlines()), plain
            assert "Диагностика" in plain
            assert "bad array subscript" not in plain, plain
            for line in plain.splitlines():
                assert len(line) <= width, (width, line)
print("PTY layout and palette: 25 cases OK")

# Execute real navigation from the main entry with only host probes/handlers
# stubbed. This exercises the input parser and keeps the machine untouched.
with tempfile.TemporaryDirectory() as tmp:
    env = os.environ.copy()
    env.update(TERM="xterm-256color", LC_ALL="C.UTF-8", VPSMENU_SOURCE_ONLY="1",
               VPSMENU_LOG_FILE=tmp+"/log", VPSMENU_CONF_FILE=tmp+"/conf",
               VPSMENU_STATE_DIR=tmp+"/state")
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 48, 0, 0))
    proc = subprocess.Popen(["bash", "-c", r"""
source ./vpsmenu.sh
clear() { :; }
status_panel() { :; }
menu_doctor() { echo DOCTOR_SELECTED; }
mod_dashboard() { echo DASHBOARD_SELECTED; }
main_menu
"""], cwd=ROOT, env=env, stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    data = bytearray()
    def wait_for(marker):
        offset = len(data)
        while marker not in data[offset:]:
            ready, _, _ = select.select([master], [], [], 10)
            if not ready:
                raise TimeoutError((marker, data.decode("utf-8", "replace")))
            data.extend(os.read(master, 65536))
    try:
        wait_for("❯".encode())
        os.write(master, b"16")
        wait_for(b"DOCTOR_SELECTED")
        # The next prompt may already be in the same read.
        ready_data = bytes(data).split(b"DOCTOR_SELECTED", 1)[1]
        if "❯".encode() not in ready_data:
            wait_for("❯".encode())
        os.write(master, b"d")
        wait_for(b"DASHBOARD_SELECTED")
        ready_data = bytes(data).split(b"DASHBOARD_SELECTED", 1)[1]
        if "❯".encode() not in ready_data:
            wait_for("❯".encode())
        os.write(master, b"q")
        assert proc.wait(timeout=10) == 0
    finally:
        os.close(master)
        if proc.poll() is None:
            proc.kill()
            proc.wait()
print("PTY navigation: 16 → Doctor, d → Dashboard, q → exit OK")
