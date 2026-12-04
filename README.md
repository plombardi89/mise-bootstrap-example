# mise-bootstrap-example

An example [mise](https://mise.jdx.dev) global config that sets up developer machines with [`mise bootstrap`](https://mise.jdx.dev/bootstrap.html): native Linux (Fedora or Ubuntu), and Windows 11 as a host for a WSL distro. Make your own copy, make it yours, and each of your machines adopts your copy as `~/.config/mise`. One command then sets a machine up, and one keeps it up to date.

[`docs/design.md`](docs/design.md) explains how it works, and why.

## What it sets up

Each machine has a set of features in [`miserc.toml`](miserc.toml). The example has three roles, one per kind of machine:

| Role | For | Gets |
| --- | --- | --- |
| `linux-dev` | Fedora or Ubuntu, on a laptop, desktop, VM or server | Command-line packages, Git and the GitHub CLI; zsh with oh-my-zsh, and bash, each with mise activated; Node.js, ripgrep, fd, uv and codespell, at locked versions; passwordless sudo for your user; SSH client settings |
| `windows-dev` | Windows 11, as a host for WSL | WSL, Windows Terminal, VS Code and Git for Windows, from WinGet; an Ubuntu 26.04 distro, `ubuntu-dev`, which it creates and sets up as `wsl-dev`; Terminal opening `ubuntu-dev`; optionally, its theme, taskbar and desktop background |
| `wsl-dev` | A WSL distro | Everything `linux-dev` gets, plus WSL's settings, and Git signing in through the Windows host |

The example machines, `example-laptop` and `example-workstation`, show how a machine adds something of its own. The tools and apps are examples too: replace them with yours.

## Make your copy

1. **Create your own repo from this one:** "Use this template" on GitHub, then "Create a new repository". Make it private if it will hold anything you'd rather not share; your machines sign in to GitHub to clone it (see "Set up a machine"). Never put secrets in it either way: they go in `~/secrets.sh` on each machine.
2. **Clone it** where you edit code, and open it.
3. **Make it yours:**
   - Your Git identity: uncomment `[bootstrap.settings.git.user]` in [`conf.d/git/mise.toml`](conf.d/git/mise.toml), with your name and email.
   - Your tools: [`conf.d/devtools/mise.devtools.toml`](conf.d/devtools/mise.devtools.toml) (see "Add a tool").
   - Your Windows apps: [`conf.d/windows-desktop/mise.windows-desktop.toml`](conf.d/windows-desktop/mise.windows-desktop.toml), by WinGet ID (`winget search <name>`).
   - Your machines: replace the two examples in `miserc.toml` and `conf.d/machines/` with yours (see "Add a machine"), or use a role's set as it is.
4. **Run `mise -C dev run lock`** after changing tools, then **`make check`**, and push. mise asks you to `mise trust dev` the first time.
5. **Let the weekly bump open pull requests:** in your repo's settings, under Actions → General → Workflow permissions, tick "Allow GitHub Actions to create and approve pull requests".

The commands below use `<you>/<repo>` for your copy, such as `jdoe/mise-config`.

## Set up a machine

Use your machine's set, or its role's, as `<set>` below. A name that isn't a set in `miserc.toml`, or a set for the other platform, stops the bootstrap before it changes anything.

**On Linux,** including a WSL distro you set up yourself. For a private copy, sign in with the GitHub CLI first, which mise runs without installing it; `gh auth login` prints a one-time code to enter at the URL it shows, and `gh auth setup-git`, which needs Git, makes it Git's sign-in to GitHub:

```sh
sudo dnf install -y git    # on Ubuntu: sudo apt install -y git
curl -fsSL https://mise.run | sh
# Only for a private copy:
~/.local/bin/mise x gh@latest -- gh auth login --hostname github.com --git-protocol https --web
~/.local/bin/mise x gh@latest -- gh auth setup-git --hostname github.com
# Then:
~/.local/bin/mise -E <set> bootstrap --adopt <you>/<repo> --save-env
```

The bootstrap installs the distro's own `gh` and makes it Git's sign-in to GitHub from then on. It also gives your user passwordless sudo, so later bootstraps run without asking for a password.

**On Windows,** in PowerShell, as your normal user:

```powershell
irm https://mise.run/powershell | iex
~\.local\bin\mise.exe -E <set> bootstrap --adopt <you>/<repo> --save-env
```

For a private copy, the clone opens a browser to sign in to GitHub, through Git Credential Manager, which comes with Git for Windows; later updates reuse that sign-in. The bootstrap then creates the WSL distro and sets it up. The distro adopts the host's own checkout, so it doesn't sign in itself. If WSL needs a reboot first, reboot and run `mise bootstrap` again.

The distro's Linux user is your Windows user name, in lowercase. To use another, set `wsl_user` in your machine's own feature, as [`conf.d/machines/mise.example-workstation.toml`](conf.d/machines/mise.example-workstation.toml) shows. The user has no password: WSL signs it in, and sudo doesn't ask.

**Inside a WSL distro,** Git also signs in through the host's Git Credential Manager. That needs Git for Windows 2.56 or newer on the host; if it's older, upgrade it there with `winget upgrade --id Git.Git --exact`.

mise shows what it will change and asks first; add `--yes` to skip the questions. Open a new terminal afterwards.

**If a Windows package fails to install,** the bootstrap stops there, and nothing after it runs. mise installs WinGet packages silently, so WinGet reports only the installer's exit code, such as `0x8a150006`. Install the package once with the installer's own window, which shows what went wrong, then run `mise bootstrap` again; it finds the package installed and carries on:

```powershell
winget install --id <id> --exact --interactive
```

## Keep a machine up to date

```sh
mise bootstrap --self-update --update
```

On Linux, `mup` is short for it. It updates mise itself, fast-forwards `~/.config/mise` to your repo's newest commit, and applies whatever changed. On a Windows host it also updates the WSL distros the host created; a distro it didn't create is updated from inside, with the same command. Push any local commits first: it only fast-forwards.

mise waits a week before taking a new release of itself. Tools change only when the locks do, through the weekly bump's pull request.

## How it's organized

`conf.d/` is mise's drop-in folder: mise loads every folder in it. Its folders are:

- **topics**, such as `base/`, `shell/`, `git/` and `devtools/`: the config machines share, by subject;
- **`machines/`**: what only one machine gets, as one file per machine;
- **`test/`**: the test machines', which only the tests under `dev/` use.

Which files in a folder load depends on their names:

| File | Loads on |
| --- | --- |
| `mise.toml` | every machine |
| `mise.linux.toml`, `mise.windows.toml` | every machine of that platform |
| `mise.<feature>.toml` | machines whose set includes `<feature>` |

A folder's other files, such as a dotfile's source, sit beside its config.

`miserc.toml` builds machines out of features, in three layers:

| Layer | What it is | Examples |
| --- | --- | --- |
| features | one piece of optional setup, a mise config environment, with a file in each topic it touches | `devtools`, `wsl-guest`, `windows-desktop`, `wsl-host` |
| roles | a set of features for a kind of machine | `linux-dev`, `wsl-dev`, `windows-dev` |
| machines | a role's features, then the machine's own feature if it has one | `example-laptop`, `example-workstation` |

A machine's features are active in every folder on it, so a project's own `mise.<feature>.toml` would load too. So features are named after their subject, and never like a project's environments, such as `dev`, `test` or `ci`: the lint refuses those.

## Change the config

Push a change, then update each machine. Run `make check` before you push; [`AGENTS.md`](AGENTS.md) has the details.

### Add a tool

1. Add it to a topic file as `"latest"`, such as `kubectl = "latest"`. A language follows its line instead (`node = "24"`, `go = "1.27"`, `java = "temurin-25"`), and a Python tool names its interpreter (`"pypi:codespell" = { version = "latest", python = "3.15" }`). [mise's registry](https://mise.jdx.dev/registry.html) lists the tools it knows by name.
2. Run `mise -C dev run lock`. The lock records the exact version every machine installs.

`mise -C dev run bump` moves every lock to its tools' newest releases, within each request, and the workflows' actions to their newest releases at least a week old. A weekly workflow runs it and opens a pull request. To move a language to its next line, such as Node.js 26, edit its request and run `mise -C dev run lock`.

### Add a package

Add it to a topic's `[bootstrap.packages]` under every package manager it applies to: `apt:` and `dnf:` for Linux, `winget:` for Windows. mise skips a manager the machine doesn't have. Names can differ between distros, such as `apt:shellcheck` and `dnf:ShellCheck`.

### Add a machine

1. Add a set named after it to the machines in `miserc.toml`, with its role's features, copied in the same order. Its name mustn't start with `linux-`, `wsl-`, `windows-` or `test-`, which are for roles and test machines.
2. If it has something of its own, see "Customize one machine".
3. Run `mise -C dev run lock`, then `make check`. Its lint fails if a machine's set isn't its role's features, plus its own.

When a role changes, change its machines' sets the same way; the lint says which ones still differ.

### Customize one machine

There are three places for what only one machine needs, from the quickest to the most shared.

**On the machine itself.** These aren't in the repo, and mise leaves them alone:

- zsh reads `~/.config/zsh/conf.d/*.zsh` after oh-my-zsh, for aliases, functions and exports, and `~/.config/zsh/pre.d/*.zsh` before it. A `pre.d` snippet can set `ZSH_THEME` or `plugins`, which replace the defaults.
- bash reads `~/.config/bash/conf.d/*.sh`.
- Every shell reads `~/secrets.sh`, for tokens and other secrets.
- `~/.config/mise/config.local.toml` holds mise config that only this machine loads, such as a package or a dotfile. Git ignores it, like every `*.local.toml`.

**In the repo, for one machine.** Its config goes in `conf.d/machines/`, with its files in a folder named after it:

1. Write its own feature, `conf.d/machines/mise.<machine>.toml`, named after the machine. [`conf.d/machines/mise.example-laptop.toml`](conf.d/machines/mise.example-laptop.toml) adds a package and a shell snippet, from `conf.d/machines/example-laptop/`.
2. Add the feature at the end of the machine's set in `miserc.toml`, as `example-laptop = ["devtools", "example-laptop"]` does.
3. Run `mise -C dev run lock` if you added a tool, then `make check`. Push, then update the machine.

**For several machines.** Make it a feature: put `mise.<feature>.toml` in each topic folder it touches, and add `<feature>` to those machines' sets, or to a role and its machines.

A machine's own feature adds to what the topics declare, and its `[vars]` and tasks replace theirs, but it can't take something away. If only some machines should get something a topic declares, move it into a feature of its own.

### Set a Windows machine's desktop

A Windows machine's own feature can set its theme, its taskbar and its desktop background, as `[vars]`. Each one is optional: what a machine doesn't set, the bootstrap leaves as it is.

```toml
# conf.d/machines/mise.example-workstation.toml
[vars]
desktop_theme = "dark"                  # light or dark
desktop_taskbar_position = "bottom"     # the screen edge: bottom, top, left or right
desktop_taskbar_alignment = "left"      # Start and the icons: center or left
desktop_background = "#1e3a5f"          # a solid color...
# desktop_wallpaper = "machines/example-workstation/desktop.jpg"  # ...or an image under conf.d/
```

Put an image beside the machine's file, in `conf.d/machines/<machine>/`; it can be a `.jpg`, `.jpeg`, `.png` or `.bmp`. The next bootstrap shows the changes at once. A taskbar change restarts Explorer, which closes File Explorer's windows. Moving the taskbar to another edge needs Windows 11 build 26300.8493 or newer; on an older build, the bootstrap says so and leaves it where it is.

### Add a WSL distro

Add a step to `[tasks.bootstrap]` in [`conf.d/wsl-host/mise.wsl-host.toml`](conf.d/wsl-host/mise.wsl-host.toml), then update each host:

```toml
{ task = "wsl-distro", args = ["fedora-dev", "--image", "FedoraLinux-45", "--user", "{{ vars.wsl_user }}", "--machine", "wsl-dev"] },
```

The arguments are the distro's name, an image from `wsl --list --online`, the Linux user to create, the set the distro uses, and, with `--default`, that it becomes WSL's default distro. Set a password with `wsl -d <distro> -u root passwd <user>` if you need one.

**For one host only,** give the host's own feature a `[tasks.bootstrap]` of its own, listing every distro that host should have. It replaces the shared list, because a machine's own feature comes last in its set.

### Remove things

- **A tool:** delete it and run `mise -C dev run lock`. On each machine, `mise prune` deletes versions nothing uses.
- **A file or dotfile:** declare it absent, with `state = "absent"`.
- **A feature from a machine:**
  1. Take it out of the machine's set, and push.
  2. On the machine, run `mise bootstrap --update`.
  3. Run `mise bootstrap unapply <feature>`.

  Keep the feature's files until every machine that had it has run `unapply`, which reads them. Packages stay installed; remove them with dnf, apt or winget.
- **A WSL distro:** delete its step, then run `wsl --unregister <name>`, which deletes everything in it.
- **mise itself,** with every tool it installed: `mise implode`.

## Develop

`make` prints the local testing guide, and `make check` runs what CI runs for your changes. The tests need mise, podman and git; the Windows host test runs only in CI. See [`AGENTS.md`](AGENTS.md) for the lint, lock and test commands, and [`docs/design.md`](docs/design.md) for the decisions behind the config.

## License

[MIT](LICENSE)
