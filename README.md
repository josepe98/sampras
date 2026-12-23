# Sampras

A lightweight macOS menu bar app for monitoring and launching local development servers.

## What it does

Sampras lives in your menu bar and gives you at-a-glance visibility into whether your local backend and frontend servers are running. It polls a set of predefined ports every few seconds and shows you which ones are active, which process is running on each, and lets you start or stop servers with a single click — without ever opening a terminal.

### Features

- **Apps menu** — one click opens a local app in your browser, starting it first if it is not running (see [Apps menu](#apps-menu))
- **Live port monitoring** — watches backend ports (8000–8005) and frontend ports (5173–5178), plus port 8080, and updates the menu bar icon to reflect the current state
- **Process identification** — detects which project is running on each port and displays its name in the menu
- **One-click start/stop/restart** — start, stop, or restart a server by selecting it from a discovered list of local projects
- **Auto app discovery** — scans your home directory for projects with a Python/uvicorn backend or a Node/Vite frontend and surfaces them as launch options
- **Failure detection** — when a server exits unexpectedly, Sampras captures the exit code and the last 20 lines of its log, displays them in an alert, and marks the port as failed in the menu
- **Log access** — open the log file for any running server directly from the menu
- **Open in browser** — a submenu lists all active apps (frontend and backend) so you can open any of them in your default browser
- **Restart Sampras** — restart the app itself from the menu without quitting
- **Auto-start on login** — optional launch agent (`scripts/com.erikjosephson.sampras.plist`) starts Sampras itself at login; edit its `ProgramArguments` path to match where your `Sampras.app` is installed before loading it

The monitored ports and discovery logic can be tailored to track any apps running on those ports — making Sampras adaptable to your own local development setup.

## Apps menu

The top of the menu lists the apps named in `~/.config/sampras/apps.json`. Clicking one opens its URL; if nothing is listening on that URL's port, Sampras starts the app, waits for the port (up to 45 seconds), then opens it. Choose **Edit Apps…** to create or edit the file; changes are picked up within a few seconds.

```json
{
  "apps": [
    {
      "name": "my-launchd-app",
      "url": "http://localhost:8001",
      "launchd": ["com.example.my-launchd-app"]
    },
    {
      "name": "my-vite-app",
      "url": "http://localhost:5183",
      "dir": "~/my-vite-app",
      "command": "npm run dev"
    }
  ]
}
```

- `name`, `url` — required. The URL must include the port; that is the port Sampras watches.
- `launchd` — launchd job labels to `kickstart` when the app is down.
- `command` / `dir` — shell command and working directory used when `launchd` is absent. Output goes to `/tmp/sampras-<name>.log`.

Apps started from a `command` can be stopped from the **Stop App** submenu. launchd-managed apps are not offered there, since `KeepAlive` would restart them. If a start fails or times out, Sampras shows an alert with the reason and the last log lines.

## Requirements

- **Building**: Xcode 16.0+, Swift 6.0
- **Runtime**: macOS 14 (Sonoma) or later
- **Backend apps**: Python project with a `venv` containing `uvicorn`
- **Frontend apps**: Node project with a `frontend/package.json` and `npm run dev` support

## Building

Requires [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen generate
./build.sh
```

This builds the app and installs it to `~/Applications/Sampras.app`.
