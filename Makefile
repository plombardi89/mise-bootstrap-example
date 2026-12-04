# Local testing for this repo. Each target hands off to a mise task in dev/
# (dev/mise.toml and dev/mise-tasks/), which does the work; CI runs the same
# tasks. `make` on its own prints the guide.

.DEFAULT_GOAL := help
.PHONY: help check changes lint locks test
MAKEFLAGS += --no-builtin-rules

# The branch your changes are compared with.
BASE ?= origin/main
# How many tests run at once, if not mise's default of 8.
JOBS ?=

MISE = $(if $(JOBS),MISE_JOBS=$(JOBS) )mise -C dev run

define HELP
Local testing: run `make check` before you push. CI runs the same checks.

  make check            what CI runs for your changes: lint, the locks, and
                        the Linux tests if the changes need them
  make changes          which tests your changes need, file by file
  make lint             every linter and check, and the PowerShell tests
  make locks            check that every lock matches the config
  make test             every Linux test, on Fedora 45 and Ubuntu 26.04
  make test-<distro>    one distro's Linux tests, such as make test-fedora-45

  BASE=<branch>         compare your changes with this branch, not origin/main
                        (git fetch first, so it's current)
  JOBS=<n>              run up to n tests at once (mise's default is 8)

The tests need mise, podman and git. They set up fresh containers from your
working copy: the last commit and your uncommitted changes to tracked files,
so git add new files first. The Windows host test runs only in CI: when
`make changes` says your changes need it, push and let CI run it.
endef
export HELP

help:
	@printf '%s\n' "$$HELP"

check:
	$(MISE) check $(BASE)

changes:
	$(MISE) ci:changes $(BASE)

lint:
	$(MISE) lint

locks:
	$(MISE) lock --check

test:
	$(MISE) test:linux

test-%:
	$(MISE) test:distro $*
