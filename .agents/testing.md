# Verification and tests

Run these from the **repository root** (`~/.dotfiles`) unless noted.

## Primary: zsh PATH and mise shims

```bash
zsh ./scripts/test/test-mise-shims-path.zsh
```

This script exercises four zsh session combinations (interactive/login variants) with a clean temporary XDG/mise environment and asserts that **mise shims** appear in `PATH` within the first few entries (`MAX_MISE_INDEX`, default 5). It also starts each session type inside another environment and checks that a folder the parent put in front stays right behind the shims, that a mise version folder does not, that no folder appears twice in `PATH`, `fpath`, `MANPATH` or `INFOPATH`, and that a missing `LANG` gets the region's UTF-8 locale in login shells too. Use it after edits to:

- `home/.zshenv`, `home/.zprofile`, `home/.zshrc`, or files under `home/.zsh/`
- Anything that changes **PATH** order or mise activation

Optional environment overrides (see script): `TEST_HOME`, `TEST_ZDOTDIR`, `MAX_MISE_INDEX`.

The test runs without zinit and without prompt hooks, so it cannot see what `.zshrc` does to `PATH`. After changing `.zshrc`, `zsh -i -c 'print -l $path'` and `zsh -c 'print -l $path'` must print the same list.

The shims matter most to processes that never see a prompt, such as Tilt and its extensions ([ADR 0005](adr/0005-mise-shims-in-every-zsh.md)). After changes to startup files, `PATH` or mise, run this from a project folder with a `mise.toml`, replacing `<tool>` with any tool it pins: `env -i HOME="$HOME" TERM="$TERM" PATH=/usr/bin:/bin zsh -c 'sh -c "command -v <tool>; mise current <tool>"'`. It must print `~/.local/share/mise/shims/<tool>` and the version the project pins.

The script also prints `PATH` one entry per line for each session type, which is the quickest way to inspect startup order when debugging.

## Key bindings

```bash
zsh ./scripts/test/test-keybindings.zsh
```

Checks every layer a key passes through against that tool's own documentation, not against the cheat sheets: WezTerm's key table, a real herdr, zsh's emacs keymap (zshzle), fzf's defaults (man fzf) through a real fzf, and the fzf-driven widgets with a stub `fzf`. Each keymap may differ from its tool's defaults only as listed in the test's change tables (`ZSH_CHANGES`, `FZF_CHANGES`, `WEZ_ACCEPTED`); an unlisted change, or a listed one that is gone, fails. To change a key binding, change the config and its table entry together. It also fails if a cheat sheet lists a key the test does not cover. Known-broken keys are expected failures with a reason; one that starts working fails the run until its marker is removed. Run it after changes to key bindings, zsh plugins, `FZF_DEFAULT_OPTS`, `wezterm.lua` or `herdr/config.toml`; it takes about 30 seconds. It needs a real pseudo terminal, so it cannot run inside the Cursor agent sandbox. `KB_LOG=<file>` saves the session output and `KB_KEEP=1` keeps the temporary folder.

One check stays manual: that WezTerm sends `ESC` plus the key for left Option on this keyboard. In WezTerm, run `cat -v`, press left Option-C, and expect `^[c`. Last confirmed 2026-10-23.

## Startup time

`env.zsh` runs in every zsh, and tools such as Tilt start many. After a change to the startup files, compare against zsh with no startup files at all, from a folder with no `mise.toml` or `.envrc`:

```bash
cd /tmp && hyperfine --warmup 3 'zsh -f -c exit' 'zsh -c exit' 'zsh -i -c exit'
```

Run it in a terminal: an agent shell sets markers that change what `.zshrc` does.

## Packages

`brew bundle check --no-upgrade --verbose` lists what the `Brewfile` asks for and is not installed. Without `--no-upgrade` it also lists every outdated package, so its answer changes with each new release.

## When to run what

| Change | Suggested check |
|--------|-----------------|
| zsh init / PATH / mise | `zsh ./scripts/test/test-mise-shims-path.zsh`, then the startup time check |
| Key bindings, zsh plugins, fzf options, WezTerm or herdr keys | `zsh ./scripts/test/test-keybindings.zsh` |
| `Brewfile` | `brew bundle check --no-upgrade --verbose` |
| `scripts/doctor.sh`, or how files are linked | `./scripts/test/test-doctor-fix.sh` |
