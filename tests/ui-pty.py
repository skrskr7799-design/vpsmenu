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
menu_item 1 "Очень длинный пункт меню с переносом текста"
menu_item 16 "VPS Doctor — диагностика сервера"
menu_item 0 "Назад"
ui_kv "Служба" "$(badge ok 'Работает')" 12
ui_meter "RAM" 82 "Доступная память и длинное описание"
printf 'WIDTH=%s KEYS=%s\n' "$UI_W" "${UI_MENU_ITEMS[*]}"
'''
for width in (24, 32, 48, 64, 78):
    for color in (True, False):
        with tempfile.TemporaryDirectory() as tmp:
            env = os.environ.copy()
            env.update(TERM="xterm", LC_ALL="C.UTF-8", VPSMENU_SOURCE_ONLY="1",
                       VPSMENU_LOG_FILE=tmp+"/log", VPSMENU_CONF_FILE=tmp+"/conf",
                       VPSMENU_STATE_DIR=tmp+"/state")
            env.pop("COLUMNS", None)
            env.pop("LINES", None)
            if color:
                env.pop("NO_COLOR", None)
            else:
                env["NO_COLOR"] = "1"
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
            plain = SGR.sub("", output)
            assert f"WIDTH={width} KEYS=1 16 0" in plain, plain
            assert "bad array subscript" not in plain, plain
            for line in plain.splitlines():
                assert len(line) <= width, (width, line)
print("PTY layout: 10 cases OK")
