# Design

How this config works, and why. The [README](../README.md) says how to use it, and [`AGENTS.md`](../AGENTS.md) how to work on it. Keep this document current: a change to the design changes it in the same pull request.

## What it supports

- The newest Fedora release and the newest Ubuntu LTS, on amd64.
- Windows 11 on x64, as a host for WSL distros, set up by an admin account. UAC prompts during setup are fine.
- WSL distros made from the images WSL offers for those releases.

macOS, Windows on Arm, other Linux distros, older releases, Linux on arm64 and standard-user Windows accounts aren't supported. The locks still record arm64 downloads, so an arm64 machine can install the tools, untested.

## mise does the work

There's no program of its own. A machine installs mise with mise's installer, and `mise -E <set> bootstrap --adopt <you>/<repo> --save-env` clones your copy of this repo as `~/.config/mise` and sets the machine up: packages from apt, dnf and WinGet, files, dotfiles, the login shell, Git settings and tools. `mise bootstrap --self-update --update` keeps it up to date.

What mise can't declare is a hook, kept small and safe to run again: here, the login shell change on an unattended run, pointing Git at the distro's gh, the machine set check, and the Windows desktop settings. A package repository mise has no section for, such as a dnf one, or the installer of an app that updates itself, would be a hook too. The one thing that needs real scripts is creating a WSL distro and giving it its first setup, which is a mise task, `wsl-distro` (see "WSL distros").

Removing something uses mise's own commands: `mise bootstrap unapply <feature>`, `mise prune`, or a declaration with `state = "absent"`. Packages stay installed when their declaration goes. Nothing keeps backups of the files mise replaces.

mise's `plan` doesn't cover dotfiles, tools or the login shell, so the check that nothing is left to do is `mise bootstrap status --missing`.

## Layout: topics, features, roles and machines

The config is organized by topic, in `conf.d/<topic>/` folders such as `git/`, `shell/` and `devtools/`, each with the files it deploys beside its config. mise loads every folder directly in `conf.d/`, but no folder inside those. In a folder, `mise.toml` loads on every machine, `mise.linux.toml` and `mise.windows.toml` on that platform (`auto_env`), and `mise.<feature>.toml` on machines whose set includes `<feature>` (`env_conf_d`), so one feature can have a file in each topic it touches.

What every machine, or every Linux machine, gets is in `conf.d/base/`. What only one machine gets is in `conf.d/machines/`, as the machine's own feature, `mise.<machine>.toml`, with its files in `conf.d/machines/<machine>/`; no topic holds anything about a single machine. The test machines' config is in `conf.d/test/`. The root `config.toml` holds only the settings every machine shares.

`miserc.toml` builds machines out of features, in three layers:

- A **feature** is one piece of optional setup: a mise config environment, with a file in each topic it touches.
- A **role** is a set of features for a kind of machine (`linux-dev`, `wsl-dev`, `windows-dev`). A new machine can start with its role, and a Windows host creates its distros with `wsl-dev`.
- A **machine** has a set named after it: its role's features, in the same order, then its own feature if it has one. A machine is set up, and known in its saved set, by its own name. mise can't build one set out of another, so a machine's set repeats its role's features, and the `sets` check fails when they differ.

A set's kind is in its name: roles start with `linux-`, `wsl-` or `windows-`, the test machines' sets with `test-`, and every other set is a machine's. A Windows host's set has a feature whose name starts with `wsl-host`; that's how the machine set check, `lock` and `bump` tell Windows sets from Linux sets.

Later features in a set win when two set the same key, so a machine's own feature, which comes last, can set `[vars]` that other topics read, or replace the `wsl-host` feature's `[tasks.bootstrap]` with its own list of distros. It can't take away what an earlier file declares, so anything not on every machine of a platform goes in a feature.

With `auto_env` and a machine's features saved globally, mise also loads matching `mise.linux.toml`, `mise.windows.toml` and `mise.<feature>.toml` files in every project. So features are named after their subject, as mise's own docs name theirs (`devtools`, `wsl-guest`, `wsl-host`), never like a project's environments (`dev`, `test`, `ci`, ...), and the `sets` check refuses those names. For the same reason, `~/.config/mise` is the global config on every machine, so nothing goes in a root `tasks/` folder, or in a topic's `mise.toml`, unless every machine should load it.

The locks are one file per feature at the repo root, such as `mise.devtools.lock`, whichever topic declares the tools, and the `pypi:` tools' uv lock files are in `locks/`.

**Not chosen:**

- One config file per role's optional piece: a topic such as Git ends up spread over several files.
- Roles only, with a set of its own only for a machine that has something of its own: people think of a machine by its name, not its role, and its saved set then says which machine it is.
- A prefix on every feature to keep a project's environments from matching: features read like roles, and refusing projects' environment names does the same job.

## The machine set check

When the name given to `-E` isn't a set, mise treats it as a plain environment, finds no files for it, and applies only the base config, without a warning. A host's set chosen inside a distro, or the other way round, would set a machine up wrongly in the same quiet way. So a `pre-packages` hook in `conf.d/base/mise.toml`, which every machine loads, stops the bootstrap unless:

1. every feature of at least one set for the machine's platform is active, and
2. every active feature belongs to some set for the machine's platform.

The second rule catches a misspelled extra feature, and another platform's feature, such as `devtools` on Windows. Its message names the active environments and what's wrong, lists the sets for the platform, and says to run `mise -E <set> bootstrap --save-env` with one of them.

mise doesn't pass `MISE_ENV` to hooks, but it renders a hook's command as a template first, where `{{ mise_env }}` holds the active environments with sets expanded. The check is that template: it reads the sets with `read_toml()` and stops with `throw()` before any command runs, the same on both platforms. It's in a base `mise.toml`, so it runs before every platform or feature file's `pre-packages` hook, such as the ones that add package repositories. `dev/linux/guard-test.sh` tests it with `mise bootstrap --dry-run`, which renders it and changes nothing.

An extra feature for one run, such as `-E <set>,<feature>`, works only when some set for the platform names that feature. A failed run with `--save-env` has still saved the name, so the fix is to run again with the right set and `--save-env`. Files with `phase = "pre-packages"` and accounts are applied before the hook runs, so the config declares neither.

## Versions and updates

**Tools.** Every tool in `[tools]` is a fuzzy request, as `mise use` writes it, and committed locks pin the exact version or build every machine installs. A language follows its line (Node.js as `"24"`, Go as `"1.27"`, Java as `temurin-25`), and every other tool `"latest"`. `settings.locked = true` makes mise refuse a tool the locks don't cover. The `pins` check fails on an exact version, which the bump would never move: it compares each request with the version its lock records, since `1.27` (a line) and `36.2` (exact) look alike. Moving a language to its next line is a deliberate edit, then `mise -C dev run lock`.

**The weekly bump.** Every Monday a workflow runs `mise -C dev run bump`: `mise lock --bump` moves each lock to its tools' newest releases within their requests, and `jactionlint update` moves the workflows' actions to their newest releases at least a week old, pinned to commits. It opens a pull request, which CI tests before you merge it.

**Python.** The system Python is the distro's `python3` package, kept up to date by the distro and never locked, and mise doesn't put a Python of its own in `[tools]`, so shells run the distro's. Each Python tool names its own interpreter with the `python` option, as a minor version, and mise installs that interpreter privately for the tool, with its build in the lock. So distro upgrades don't break the tools, and tool updates don't touch the system Python. A tool whose dependencies have no wheels for the newest Python yet names an older one. Moving a tool to another minor version is a deliberate edit. In shells that use mise's shims, `python3` goes through a shim that hands off to the distro's.

**Apps that update themselves,** such as JetBrains Toolbox or Zed, are best installed once, at their newest release, outside the locks, and then left to update themselves: from WinGet on Windows, and on Linux from a hook that runs the app's own installer only when the app is missing. Two machines set up on different days can start with different versions of these.

**mise itself.** `mise bootstrap --self-update` skips mise releases younger than 7 days (`self_update.minimum_release_age` in `config.toml`), and `min_version` names the oldest mise the config works with. CI always uses the newest release, however new: the workflows set `MISE_MINIMUM_RELEASE_AGE=0s`, and pass it to the test containers and WSL guests, so a release that breaks the config usually fails CI before machines take it. A release that comes out just after a weekly run can still reach machines untested, if nothing runs CI in the week they wait. A fresh install gets the installer's own 24-hour default, so on the day `min_version` is raised to a brand-new release, new machines can't load the config until it's a day old.


**Not chosen:**

- Following `"latest"` with `mise bootstrap --upgrade` and no locks: versions would change on machines without review, and machines synced on different days would differ.
- Exact versions in the config as well as the locks: a second copy of what the locks record.
- `"latest"` for languages: the bump would move Node.js or Go to a new major or minor version, which changes the language, as readily as it moves a CLI.
- Pinning one mise version everywhere: each mise release would need a config change, and old versions break as registries and APIs change.
- Pinning an app that updates itself: it replaces itself with its newest release anyway.
- A Python in `[tools]`, pinned or `"latest"`: shells would run mise's Python instead of the distro's, and one version would have to suit every tool.
- SDKMAN, nvm, pyenv or another version manager beside mise: a second tool manager owning tools mise already installs.

## Your copy, and signing in

Each person makes their own copy of this repo, from the template, and their machines adopt it. A public copy needs no sign-in. A private one, which suits a personal config, needs each kind of machine to sign in to GitHub before its first bootstrap, with what its platform already has. Secrets stay out of the repo either way, in `~/secrets.sh` on each machine.

- **Windows hosts** sign in through Git for Windows' Git Credential Manager. `mise bootstrap --adopt` installs Git for Windows when it's missing, and the first clone opens a browser; later updates reuse that sign-in.
- **Linux machines** sign in with the GitHub CLI before the first bootstrap: `mise x gh@latest -- gh auth login`, then `gh auth setup-git`, which makes that gh Git's credential helper and needs Git installed from the distro first. The config then installs the distro's own gh, and once gh is signed in, a hook points Git's helper at `/usr/bin/gh`, which stays valid when gh is updated.
- **WSL distros a host sets up** don't sign in. They adopt the host's own checkout through `/mnt`, on the host's branch, and a host's bootstrap updates its own checkout before its distros, so each distro gets the host's commit.
- **A WSL distro set up by hand** signs in like any Linux machine. Git also reaches its host's Git Credential Manager (see "WSL distros"), which covers everything gh doesn't.

A ruleset on `main` can require a pull request, a passing `ci` check and a branch up to date with `main`. GitHub Free doesn't enforce rulesets on private repositories, so on a private copy, merge a pull request only when `ci` has passed and the branch is up to date. Secret scanning's push protection doesn't apply to a private repo on GitHub Free either.

A private copy's CI draws on GitHub Free's included compute, where Windows minutes count double, which is why pull requests run only the tests they need, and the full run is weekly (see "Testing"). A public copy's CI is free.

**Not chosen:**

- A public repo with a private one beside it: two repos to keep in step, and a second checkout on every machine.
- A personal access token on each machine: one more secret per machine to create, store and renew, where the browser and the GitHub CLI's one-time code need none.
- An SSH key for each Linux machine: one more key per machine, and an adopt command that differs by platform.
- Distros adopting from GitHub with the host's credentials: CI can't test a sign-in, and each distro would fetch on its own.

## WSL distros

Distros stay close to WSL's defaults:

- `/etc/wsl.conf` turns systemd on and sets the default user.
- The user has passwordless sudo, the same rule every Linux machine's user gets, and no password: WSL signs it in, and sudo doesn't ask. Set one with `wsl -d <distro> -u root passwd <user>` if needed.
- Windows' PATH stays on, so a distro can run Windows programs by name.
- There's no wslu, which is discontinued, and so no `BROWSER` setting.
- Git signs in through the host's Git Credential Manager, from Git for Windows 2.56 or newer, which keeps it in its `ucrt64` folder. `mise bootstrap` installs Git for Windows when it's missing, but doesn't upgrade it, so an older one is upgraded by hand on the host. For GitHub, the distro's own gh takes over once it's signed in.
- Editors run on the Windows side, such as VS Code with its WSL extension, and open projects inside the distro, so the distro needs no desktop apps.
- The Linux user is the `wsl_user` variable, by default the Windows user name in lowercase, with dots and spaces turned into underscores. A machine's own feature can set another.

The `wsl-host` feature's `[tasks.bootstrap]` lists the distros a host has, and each step runs the `wsl-distro` task with the distro's name, an image from `wsl --list --online`, the Linux user, the set the distro uses and, with `--default`, that it becomes WSL's default. A host's own feature can replace that list with its own. WSL itself is WinGet's `Microsoft.WSL` package, which mise installs before the task runs. The task:

- says so, and stops, when WSL needs a reboot first; the next `mise bootstrap` carries on;
- creates the distro, then runs `guest-root.sh` as root (the user, the sudo rule, `wsl.conf`) and `guest-user.sh` as the user (mise, then `mise bootstrap` with the distro's set, adopting the host's checkout);
- on later runs, runs `guest-user.sh` again in each distro it created, so `mise bootstrap --self-update --update` on the host updates its distros too;
- finishes a distro whose setup failed on the next run, and leaves alone a distro it didn't create, which is set up and updated from inside;
- sets the distros up in the order listed, and stops at the first that fails.

It runs in Windows PowerShell 5.1, in ASCII, and passes every value to `wsl.exe` and the guest scripts as a separate argument, never inside a command string.

**Not chosen:**

- Turning off Windows' PATH inside distros (`appendWindowsPath=false`): WSL's default lets a distro run Windows programs, such as `code .`, by name.
- wslu, for opening links from a distro: discontinued, and Ubuntu no longer packages it.

## Windows desktop settings

A Windows machine's own feature asks for its desktop as `[vars]`: `desktop_theme` (`light` or `dark`), `desktop_taskbar_position` (`bottom`, `top`, `left` or `right`), `desktop_taskbar_alignment` (`center` or `left`), and either `desktop_wallpaper`, an image under `conf.d/`, or `desktop_background`, a `#RRGGBB` color. A setting it doesn't ask for is left alone; there are no shared defaults. A hook in `conf.d/windows-desktop/mise.windows.toml` runs `desktop.ps1` with the settings the machine asks for, each as its own argument, and doesn't start PowerShell when it asks for none.

Each setting is a value in the user's own registry hive, so it needs no admin rights:

- The theme: `AppsUseLightTheme` and `SystemUsesLightTheme` under `Themes\Personalize`.
- The taskbar's icons: `TaskbarAl` under `Explorer\Advanced`, 0 for left and 1 for centered.
- The taskbar's edge: byte 12 of the binary `Settings` value under `Explorer\StuckRects3`, 0 for left, 1 top, 2 right and 3 bottom. Microsoft doesn't document the byte, and Windows 11 honours it only from build 26300.8493.
- The background: `Wallpaper`, `WallpaperStyle` and `TileWallpaper` under `Control Panel\Desktop`, `Background` under `Control Panel\Colors` for a solid color, and `BackgroundType` under `Explorer\Wallpapers`, which says which of the two is shown.

`desktop.ps1` checks every argument before it changes anything, writes only the values that differ, and shows the change at once: the theme and background through Windows' own calls, and the taskbar by restarting Explorer, once, only when it changed, which closes File Explorer's windows. On a build older than 26300.8493, where Explorer puts the taskbar's edge back, it leaves the edge alone and says so, rather than rewriting it and restarting Explorer on every bootstrap. Until Explorer has saved its taskbar settings once, there's no byte to change: the script says so, and the next bootstrap moves the taskbar. The wallpaper is copied under `%LOCALAPPDATA%\mise-config\desktop`, named after its contents, so a changed image is set again even when its file keeps its name. Images live in the repo, which Git treats as binary, and stay in its history for good. A work machine's Group Policy may set the wallpaper or theme over the machine's own; the next bootstrap sets them back.

**Not chosen:**

- WinGet Configuration with Microsoft's developer resources: they cover the taskbar's alignment and the theme, but not its edge or the background.
- A mise settings plugin for Windows: experimental, and a plugin to write and maintain for five settings.
- Shared defaults, overridden per machine: every machine would change whether it asked to or not.
- Downloading images from a URL: a second place to keep them.

## Testing

Each script has one test, and the config one fresh-machine run per supported system. Nothing tests the docs or the dev tasks themselves; lint and `lock --check` run those tasks for real.

- **Linux:** each supported release is set up from scratch in a podman container from the distro's official image, with only the commands a new machine runs, then set up again, and updated to a new commit. A new WSL distro's first setup and update run in containers made from the images WSL installs. `guest-root.sh` and the machine set check have tests of their own.
- **Windows:** a `windows-2025` runner sets up a host with real WSL from the Ubuntu image the `wsl-host` feature uses, sets it up again, which updates its distro, and updates it to a new commit, which brings the distro along. The host asks for every desktop setting, and the test checks the registry after the first bootstrap and after the update, which changes the theme and swaps the wallpaper for a color. Windows Server 2025 is older than build 26300.8493, so CI only checks that the bootstrap says it can't move the taskbar there. Pester tests cover `wsl-distro.ps1`, `desktop.ps1` and `winget.ps1` with stand-ins for `wsl.exe`, the registry, mise and WinGet, including a distro whose setup failed.
- **WinGet:** before the Windows test, CI makes sure WinGet works for the runner's user, registering it, then repairing it with `Microsoft.WinGet.Client` if needed, and fails if it still doesn't work, since mise would otherwise skip every `winget:` package and the test would pass without checking anything. The test checks, through mise, that WinGet reports `Git.Git` installed. The desktop apps stay out of CI: the runner already has Terminal and WSL, and reinstalling WSL could break it.
- **Windows Terminal:** CI checks that mise sets its keys in `settings.json` and keeps the others. It doesn't check comments, which Terminal itself removes when it saves.

A pull request runs only the tests its changes need (`mise -C dev run ci:changes`): none for the docs, the Linux tests for files only Linux machines load, the Windows test for files only Windows hosts load, and both for the rest. A weekly run on Thursdays, a run by hand, and each Monday bump test everything, with the newest mise release. One job, `ci`, passes when every other job passed or was skipped, and it's the check the `main` ruleset requires. `make check` runs locally what a pull request would, except the Windows test.

CI can't show WSL being installed or needing a reboot, Terminal being installed, a real Windows 11 desktop, or a machine signing in to GitHub. A clean Windows 11 machine is checked by hand with [the Windows 11 checklist](windows-checklist.md).

**Not chosen:**

- A self-hosted Hyper-V runner for a clean Windows 11 install: a Windows machine of its own, kept running for CI. GitHub has no hosted Windows 11 x64 runner, and WSL doesn't work on its Arm64 runner.
- Only local tests: the Windows host test can only run in CI, and the weekly run with the newest mise doesn't depend on a machine being on.
