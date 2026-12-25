import json, os, subprocess, sys

from rich.text import Text
from textual import work
from textual.app import App
from textual.widgets import DataTable, Footer, RichLog

PM2 = sys.argv[1] if len(sys.argv) > 1 else "pm2"


def read_from(path, offset):
    """Return the new complete lines in a log file and the new offset."""
    try:
        size = os.path.getsize(path)
        if offset is None or size < offset:  # first read, or the log was rotated
            offset = max(0, size - 30000)
        with open(path, "rb") as f:
            f.seek(offset)
            data = f.read()
    except OSError:
        return [], offset
    end = data.rfind(b"\n") + 1
    return data[:end].decode(errors="replace").splitlines(), offset + end


class Monitor(App):
    CSS = "DataTable { height: auto; max-height: 40%; } RichLog { border-top: solid $accent; }"
    BINDINGS = [("q", "quit", "Quit"), ("r", "restart", "Restart app"),
                ("end", "latest", "Latest logs")]

    def compose(self):
        yield DataTable(cursor_type="row")
        yield RichLog(wrap=True, max_lines=2000)
        yield Footer()

    def on_mount(self):
        self.selected, self.files = None, {}
        table = self.query_one(DataTable)
        for name in ("App", "Status", "CPU", "Memory", "Restarts"):
            table.add_column(name, key=name, width=16 if name == "App" else 10)
        table.focus()
        self.apps = {}
        self.refresh_apps()
        self.set_interval(3, self.refresh_apps)
        self.set_interval(0.5, self.follow)

    @work(thread=True, exclusive=True, group="status")
    def refresh_apps(self):
        try:
            out = subprocess.run([PM2, "jlist"], capture_output=True, text=True, timeout=20).stdout
            line = next(l for l in reversed(out.splitlines()) if l.startswith("["))
            apps = json.loads(line)
        except (OSError, subprocess.TimeoutExpired, StopIteration, ValueError):
            self.call_from_thread(self.notify, "Can't reach pm2", severity="error")
            return
        self.call_from_thread(self.show_apps, apps)

    def show_apps(self, apps):
        table = self.query_one(DataTable)
        for a in apps:
            name, env, use = a["name"], a["pm2_env"], a.get("monit", {})
            state = env["status"]
            cells = [name, Text(state, style="green" if state == "online" else "bold red"),
                     f"{use.get('cpu', 0)}%", f"{use.get('memory', 0) / 1048576:.0f} MB",
                     str(env.get("restart_time", 0))]
            new = name not in self.apps
            self.apps[name] = (env["pm_out_log_path"], env["pm_err_log_path"])
            if new:
                table.add_row(*cells, key=name)
            else:
                for column, value in zip(("App", "Status", "CPU", "Memory", "Restarts"), cells):
                    table.update_cell(name, column, value)

    def on_data_table_row_highlighted(self, event):
        self.selected = event.row_key.value
        self.files = {}
        self.query_one(RichLog).clear()
        self.follow()

    def follow(self):
        if self.selected not in self.apps:
            return
        lines = []
        for path in self.apps[self.selected]:
            new, self.files[path] = read_from(path, self.files.get(path))
            lines += new
        if lines:
            log = self.query_one(RichLog)
            at_end = log.is_vertical_scroll_end
            for line in sorted(lines, key=lambda l: l[:19]):  # by timestamp
                log.write(Text.from_ansi(line), scroll_end=at_end)

    def action_latest(self):
        self.query_one(RichLog).scroll_end(animate=False)

    @work(thread=True)
    def action_restart(self):
        name = self.selected
        if name:
            self.call_from_thread(self.notify, f"Restarting {name}")
            subprocess.run([PM2, "restart", name], capture_output=True)


if __name__ == "__main__":
    Monitor().run()
