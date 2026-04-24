#!/usr/bin/env python3

import os
import queue
import shutil
import subprocess
import sys
import threading
import tkinter as tk
from pathlib import Path
from tkinter import messagebox, scrolledtext


ACTIONS = [
    {"key": "start", "title": "Start MONARC", "detail": "Starting stack", "args": ["up"]},
    {
        "key": "update",
        "title": "Update MONARC",
        "detail": "Updating stack",
        "args": ["update", "--migrate-cmd", "./scripts/update-all.sh"],
    },
    {"key": "open", "title": "Open In Browser", "detail": "Opening browser", "args": ["open"]},
    {"key": "status", "title": "Display Status", "detail": "Inspecting status", "args": ["status"]},
    {
        "key": "logs",
        "title": "Display Logs",
        "detail": "Loading logs",
        "args": ["logs", "--service", "monarc-frontoffice", "--tail", "200"],
    },
    {"key": "config", "title": "Edit Config", "detail": "Opening config", "args": []},
    {"key": "help", "title": "Help", "detail": "Showing help", "args": ["help"]},
    {"key": "stop", "title": "Stop MONARC", "detail": "Stopping stack", "args": ["down"]},
]


class MonarcLinuxLauncher:
    def __init__(self) -> None:
        self.script_path = Path(__file__).resolve()
        self.script_dir = self.script_path.parent
        self.binary_path = self.script_dir / "monarc-local"
        self.compose_dir = self.script_dir / "compose"
        self.logo_path = self.compose_dir / "logo-monarc.png"

        monarc_home = Path(os.environ.get("MONARC_HOME_DIR", Path.home() / ".monarc-local"))
        self.user_compose_dir = monarc_home / "compose"
        self.user_env_file = self.user_compose_dir / ".env"

        self.user_compose_dir.mkdir(parents=True, exist_ok=True)
        env_example = self.compose_dir / ".env.example"
        if not self.user_env_file.exists() and env_example.exists():
            shutil.copy2(env_example, self.user_env_file)

        os.environ.setdefault("MONARC_COMPOSE_FILE", str(self.compose_dir / "docker-compose.release.yml"))
        os.environ.setdefault("MONARC_ENV_FILE", str(self.user_env_file))

        if len(sys.argv) > 1:
            os.execv(str(self.binary_path), [str(self.binary_path), *sys.argv[1:]])

        self.current_process = None
        self.output_queue = queue.Queue()

        self.root = tk.Tk()
        self.root.title("MONARC Local")
        self.root.configure(bg="#f8f3e8")
        self.root.geometry("860x620")
        self.root.resizable(False, False)

        self.status_var = tk.StringVar(value="Use the window buttons to control MONARC")
        self.detail_var = tk.StringVar(value="The window stays centered and streams progress for the selected action.")

        self.buttons = {}
        self.progress_var = tk.StringVar(value="")
        self.logo_image = None

        self._build_ui()
        self._center_window()
        self._render_idle_state()
        self.root.after(120, self._poll_output)

    def _build_ui(self) -> None:
        if self.logo_path.exists():
            try:
                self.logo_image = tk.PhotoImage(file=str(self.logo_path))
            except tk.TclError:
                self.logo_image = None

        if self.logo_image is not None:
            logo = tk.Label(self.root, image=self.logo_image, bg="#f8f3e8")
            logo.place(x=250, y=18, width=360, height=98)
        else:
            headline = tk.Label(
                self.root,
                text="MONARC",
                bg="#f8f3e8",
                fg="#2b261f",
                font=("Helvetica", 26, "bold"),
            )
            headline.place(x=60, y=30, width=740, height=40)

        action_label = tk.Label(
            self.root,
            textvariable=self.status_var,
            bg="#f8f3e8",
            fg="#5a431d",
            font=("Helvetica", 15, "bold"),
        )
        action_label.place(x=60, y=124, width=740, height=26)

        detail_label = tk.Label(
            self.root,
            textvariable=self.detail_var,
            bg="#f8f3e8",
            fg="#7e6a48",
            font=("Helvetica", 10),
        )
        detail_label.place(x=90, y=156, width=680, height=20)

        button_positions = [
            (60, 208),
            (250, 208),
            (440, 208),
            (630, 208),
            (60, 260),
            (250, 260),
            (440, 260),
            (630, 260),
        ]

        for action, (x_pos, y_pos) in zip(ACTIONS, button_positions):
            button = tk.Button(
                self.root,
                text=action["title"],
                command=lambda selected=action: self._run_action(selected),
                bg=self._button_color(action["key"]),
                fg="white",
                activebackground=self._button_color(action["key"]),
                activeforeground="white",
                relief="flat",
                bd=0,
                font=("Helvetica", 10, "bold"),
                cursor="hand2",
                padx=8,
                pady=4,
            )
            button.place(x=x_pos, y=y_pos, width=170, height=40)
            self.buttons[action["key"]] = button

        progress = tk.Label(
            self.root,
            textvariable=self.progress_var,
            bg="#f8f3e8",
            fg="#5a431d",
            font=("Helvetica", 9, "italic"),
        )
        progress.place(x=60, y=344, width=740, height=20)

        credentials = tk.Label(
            self.root,
            text="Default login: admin@admin.localhost    Default password: admin",
            bg="#f8f3e8",
            fg="#5a431d",
            font=("Helvetica", 10, "bold"),
        )
        credentials.place(x=60, y=314, width=740, height=20)

        self.output_box = scrolledtext.ScrolledText(
            self.root,
            wrap="none",
            bg="#211f1b",
            fg="#eee3d0",
            insertbackground="#eee3d0",
            font=("Courier New", 10),
            relief="flat",
            bd=0,
        )
        self.output_box.place(x=58, y=376, width=744, height=208)
        self.output_box.configure(state="disabled")

    def _center_window(self) -> None:
        self.root.update_idletasks()
        width = self.root.winfo_width()
        height = self.root.winfo_height()
        screen_width = self.root.winfo_screenwidth()
        screen_height = self.root.winfo_screenheight()
        x_pos = (screen_width - width) // 2
        y_pos = (screen_height - height) // 2
        self.root.geometry(f"{width}x{height}+{x_pos}+{y_pos}")

    def _render_idle_state(self) -> None:
        self._set_busy(False)
        self.status_var.set("Use the window buttons to control MONARC")
        self.detail_var.set("The window stays centered and streams progress for the selected action.")
        self._set_output(
            "MONARC is ready.\n\n"
            "Available actions:\n"
            "- Start MONARC\n"
            "- Update MONARC\n"
            "- Open In Browser\n"
            "- Display Status\n"
            "- Display Logs\n"
            "- Edit Config\n"
            "- Help\n"
            "- Stop MONARC\n\n"
            "Default login: admin@admin.localhost\n"
            "Default password: admin\n\n"
            f"Config file:\n{self.user_env_file}\n"
        )

    def _button_color(self, key: str) -> str:
        if key in {"start", "update", "open"}:
            return "#533d19"
        if key == "stop":
            return "#78281c"
        return "#84693a"

    def _set_busy(self, busy: bool) -> None:
        state = tk.DISABLED if busy else tk.NORMAL
        for button in self.buttons.values():
            button.configure(state=state)
        self.progress_var.set("Running..." if busy else "")

    def _set_output(self, text: str) -> None:
        self.output_box.configure(state="normal")
        self.output_box.delete("1.0", tk.END)
        self.output_box.insert(tk.END, text)
        self.output_box.see(tk.END)
        self.output_box.configure(state="disabled")

    def _append_output(self, text: str) -> None:
        self.output_box.configure(state="normal")
        self.output_box.insert(tk.END, text)
        self.output_box.see(tk.END)
        self.output_box.configure(state="disabled")

    def _run_action(self, action: dict) -> None:
        if self.current_process is not None:
            messagebox.showwarning("MONARC Local", "Another MONARC action is already running.")
            return

        self.status_var.set(str(action["detail"]))
        self.detail_var.set(f"Running {str(action['title']).lower()}...")
        self._set_output(f"[MONARC] {action['title']}\n")

        if action["key"] == "config":
            editor = shutil.which("xdg-open")
            if editor:
                subprocess.Popen([editor, str(self.user_env_file)])
            self.detail_var.set(f"Opened {self.user_env_file.name}.")
            self._append_output(f"Opened config: {self.user_env_file}\n")
            return

        env = os.environ.copy()
        env["MONARC_COMPOSE_FILE"] = env.get("MONARC_COMPOSE_FILE", str(self.compose_dir / "docker-compose.release.yml"))
        env["MONARC_ENV_FILE"] = env.get("MONARC_ENV_FILE", str(self.user_env_file))

        self._set_busy(True)
        self.current_process = subprocess.Popen(
            [str(self.binary_path), *action["args"]],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            env=env,
        )
        threading.Thread(target=self._read_process_output, args=(self.current_process, action), daemon=True).start()

    def _read_process_output(self, process: subprocess.Popen, action: dict) -> None:
        assert process.stdout is not None
        for line in process.stdout:
            self.output_queue.put(("output", line))
        process.wait()
        self.output_queue.put(("done", (process.returncode, action["key"])))

    def _poll_output(self) -> None:
        while True:
            try:
                kind, payload = self.output_queue.get_nowait()
            except queue.Empty:
                break

            if kind == "output":
                self._append_output(str(payload))
            elif kind == "done":
                exit_code, action_key = payload
                self.current_process = None
                self._set_busy(False)
                self.detail_var.set(self._completion_text(str(action_key), int(exit_code)))
                if exit_code != 0:
                    self.root.bell()

        self.root.after(120, self._poll_output)

    def _completion_text(self, action_key: str, exit_code: int) -> str:
        if exit_code != 0:
            return "Action failed."
        if action_key == "open":
            return "Browser opened."
        if action_key == "start":
            return "MONARC started."
        if action_key == "update":
            return "MONARC updated."
        if action_key == "stop":
            return "MONARC stopped."
        return "Completed."

    def run(self) -> None:
        self.root.mainloop()


def main() -> int:
    launcher = MonarcLinuxLauncher()
    launcher.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
