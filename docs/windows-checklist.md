# The Windows 11 checklist

CI can't check these steps: its Windows Server runners already have Windows Terminal and WSL, its test hosts don't install the desktop apps, and Windows Server can't put the taskbar on another edge ([design: Testing](design.md#testing)). Run the checklist on a clean Windows 11 machine before relying on a change to how Windows hosts are set up, and record the results in a GitHub issue. The commands use `<you>/<repo>` for your copy of this repo.

Use a virtual machine with a clean Windows 11 install and no WSL, signed in as your own user. UAC prompts are fine. The machine uses the `test-win11` set, whose own feature is [`conf.d/test/mise.wsl-host-test-win11.toml`](../conf.d/test/mise.wsl-host-test-win11.toml).

1. **Before starting,** record the commit being tested: the last commit on `main`.
2. **Install the apps.** `irm https://mise.run/powershell | iex` installs mise, and `mise --version` works in a new terminal. Then `~\.local\bin\mise.exe -E test-win11 bootstrap --adopt <you>/<repo> --save-env` installs Git for Windows, WSL, Windows Terminal and VS Code through WinGet. For a private copy, the clone first opens a browser to sign in to GitHub, through Git Credential Manager. Once `~\.config\mise` exists, `git -C ~\.config\mise rev-parse HEAD` prints the recorded commit.
3. **Get WSL set up.** If WSL needs a reboot, the `wsl-distro` task stops and says so. After a reboot, `mise bootstrap` carries on, and WSL works with no `wsl --install` by hand.
4. **Create and provision a distro.** `mise bootstrap` creates `test-distro` with no prompt inside the distro, and `wsl -d test-distro -- whoami` prints `tester`. Inside `test-distro`, `git -C ~/.config/mise rev-parse HEAD` prints the recorded commit, and `mise bootstrap status --missing` exits 0.
5. **Check the desktop.** The theme is dark, the taskbar is on the screen's left edge with its icons centered, and the desktop is the solid color `#3b3a75`: the settings `test-win11` asks for. On a build older than 26300.8493, the bootstrap says it can't move the taskbar, and the taskbar stays where it was.

## Recording the results

Record the commit you tested and each item's result. When an item doesn't match what it expects, or a failure stops `~\.config\mise` or `test-distro` from existing, include the error and your decision. A recorded decision is enough for that item.
