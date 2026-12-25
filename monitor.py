import json, os, subprocess, sys, time
from collections import deque

from rich.text import Text
from textual import work
from textual.app import App
from textual.binding import Binding
from textual.widgets import DataTable, Footer, Input, RichLog

PM2 = sys.argv[1] if len(sys.argv) > 1 else "pm2"
MARK = "=== NEW RUN ==="
COLUMNS = ("#", "App", "Status", "Uptime", "CPU", "Memory", "Restarts")


def read_from(path, offset):
    """Return the new complete lines in a log file and the new offset."""
    try:
        size = os.path.getsize(path)
        if offset is None or size < offset:  # first read, or the log was rotated
            offset = max(0, size - 200_000)
        with open(path, "rb") as f:
            f.seek(offset)
            data = f.read()
    except OSError:
        return [], offset
    end = data.rfind(b"\n") + 1
    return data[:end].decode(errors="replace").splitlines(), offset + end


def duration(seconds):
    d, s = divmod(int(max(0, seconds)), 86400)
    h, s = divmod(s, 3600)
    m, s = divmod(s, 60)
    return f"{d}d {h}h" if d else f"{h}h {m}m" if h else f"{m}m {s}s"


class Monitor(App):
    ENABLE_COMMAND_PALETTE = False
    CSS = """
    DataTable { height: auto; max-height: 35%; border: round $panel; }
    RichLog { border: round $panel; }
    DataTable:focus, RichLog:focus { border: round ansi_bright_blue; }
    Input { display: none; }
    """
    BINDINGS = [
        Binding("tab", "switch", "Apps/logs", priority=True),
        Binding("escape", "back", "Back"),
        Binding("slash", "search", "Search", key_display="/"),
        Binding("left_square_bracket", "run(-1)", "Prev run", key_display="["),
        Binding("right_square_bracket", "run(1)", "Next run", key_display="]"),
        Binding("c", "current", "This run only"),
        Binding("g", "top", "Top"), Binding("G", "bottom", "Latest"),
        Binding("j", "move(1)", show=False), Binding("k", "move(-1)", show=False),
        Binding("r", "pm2('restart')", "Restart"),
        Binding("s", "power", "Stop/start"),
        Binding("q", "quit", "Quit"),
    ] + [Binding(str(n), f"pick({n})", show=False) for n in range(1, 10)]

    def compose(self):
        yield DataTable(cursor_type="row")
        yield RichLog(wrap=True, min_width=1, max_lines=6000)
        yield Input(placeholder="Search logs (Enter to keep, Esc to clear)")
        yield Footer()

    def on_mount(self):
        # Use the terminal's own colours
        themes = self.available_themes
        self.theme = "textual-ansi" if "textual-ansi" in themes else "ansi-dark"
        self.table, self.log_view = self.query_one(DataTable), self.query_one(RichLog)
        self.selected, self.apps, self.files = None, {}, {}
        self.entries, self.only_current = deque(maxlen=3000), False
        for name in COLUMNS:
            self.table.add_column(name, key=name, width={"#": 2, "App": 16}.get(name, 9))
        self.table.focus()
        self.refresh_apps()
        self.set_interval(2, self.refresh_apps)
        self.set_interval(0.5, self.follow)

    @work(thread=True, exclusive=True, group="status")
    def refresh_apps(self):
        try:
            out = subprocess.run([PM2, "jlist"], capture_output=True, text=True, timeout=20).stdout
            apps = json.loads(next(l for l in reversed(out.splitlines()) if l.startswith("[")))
        except (OSError, subprocess.TimeoutExpired, StopIteration, ValueError):
            self.call_from_thread(self.notify, "Can't reach pm2", severity="error")
            return
        self.call_from_thread(self.show_apps, apps)

    def show_apps(self, apps):
        for a in apps:
            name, env, use = a["name"], a["pm2_env"], a.get("monit", {})
            state = env["status"]
            new = name not in self.apps
            number = len(self.apps) + 1 if new else self.apps[name]["number"]
            up = duration(time.time() - env.get("pm_uptime", 0) / 1000) if state == "online" else "-"
            cells = [str(number), name,
                     Text(state, style="green" if state == "online" else "bold red"), up,
                     f"{use.get('cpu', 0)}%", f"{use.get('memory', 0) / 1048576:.0f} MB",
                     str(env.get("restart_time", 0))]
            self.apps[name] = {"number": number, "state": state,
                               "paths": (env["pm_out_log_path"], env["pm_err_log_path"])}
            if new:
                self.table.add_row(*cells, key=name)
            else:
                for column, value in zip(COLUMNS, cells):
                    self.table.update_cell(name, column, value)

    def on_data_table_row_highlighted(self, event):
        self.selected = event.row_key.value
        self.files = {}
        self.entries.clear()
        self.log_view.border_title = f"{self.selected} logs"
        self.log_view.clear()
        self.follow()

    def on_data_table_row_selected(self, event):
        self.log_view.focus()

    def follow(self):
        if self.selected not in self.apps:
            return
        new = []
        for is_error, path in enumerate(self.apps[self.selected]["paths"]):
            lines, self.files[path] = read_from(path, self.files.get(path))
            new += [(line, bool(is_error)) for line in lines]
        if not new:
            return
        new.sort(key=lambda entry: entry[0][:19])  # by timestamp
        self.entries.extend(new)
        if self.only_current and any(MARK in line for line, _ in new):
            self.redraw()
        else:
            at_end = self.log_view.is_vertical_scroll_end
            for entry in new:
                self.write(entry, at_end)

    def write(self, entry, scroll):
        line, is_error = entry
        stamp, sep, message = line.partition(": ")
        if not (sep and len(stamp) == 19 and stamp[10] == "T"):
            stamp, message = "", line
        if MARK in message:
            width = max(20, self.log_view.scrollable_content_region.width - 4)  # room for the scrollbar
            title = f"━━ Run started {stamp.replace('T', ' ')} "
            self.log_view.write(Text(title.ljust(width, "━"), style="bold cyan",
                                    no_wrap=True, overflow="crop"), scroll_end=scroll)
            return
        query = self.query_one(Input).value.lower()
        if query and query not in message.lower():
            return
        text = Text(stamp[11:] + " ", style="dim")
        text.append("▌ " if is_error else "  ", style="red")  # red bar = stderr
        text.append_text(Text.from_ansi(message))
        if query:
            text.highlight_words([query], style="reverse", case_sensitive=False)
        self.log_view.write(text, scroll_end=scroll)

    def redraw(self):
        entries = list(self.entries)
        if self.only_current:
            starts = [i for i, (line, _) in enumerate(entries) if MARK in line]
            entries = entries[starts[-1]:] if starts else entries
        self.log_view.clear()
        for entry in entries:
            self.write(entry, True)

    def on_input_changed(self, event):
        self.redraw()

    def on_input_submitted(self, event):
        event.input.display = False
        self.log_view.focus()

    def action_search(self):
        box = self.query_one(Input)
        box.display = True
        box.focus()

    def action_back(self):
        box = self.query_one(Input)
        box.display = False
        if box.value:
            box.value = ""
        self.table.focus()

    def action_switch(self):
        (self.log_view if self.table.has_focus else self.table).focus()

    def action_move(self, step):
        if self.table.has_focus:
            self.table.move_cursor(row=self.table.cursor_row + step)
        else:
            self.log_view.scroll_relative(y=step, animate=False)

    def action_pick(self, number):
        if number <= self.table.row_count:
            self.table.move_cursor(row=number - 1)

    def action_run(self, step):
        here = int(self.log_view.scroll_y)
        marks = [i for i, l in enumerate(self.log_view.lines) if l.text.startswith("━━")]
        found = [i for i in marks if (i - here) * step > 0]
        if found:
            self.log_view.scroll_to(y=found[0] if step > 0 else found[-1], animate=False)
        elif step > 0:
            self.action_bottom()

    def action_current(self):
        self.only_current = not self.only_current
        self.redraw()
        self.notify("Showing this run only" if self.only_current else "Showing all runs")

    def action_top(self):
        self.log_view.scroll_home(animate=False)

    def action_bottom(self):
        self.log_view.scroll_end(animate=False)

    def action_power(self):
        if self.selected in self.apps:
            online = self.apps[self.selected]["state"] == "online"
            self.action_pm2("stop" if online else "restart")

    @work(thread=True)
    def action_pm2(self, command):
        name = self.selected
        if name:
            self.call_from_thread(self.notify, f"{command.title()}: {name}")
            subprocess.run([PM2, command, name], capture_output=True)


if __name__ == "__main__":
    Monitor().run()
