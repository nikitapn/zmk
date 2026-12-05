# ZMK for LavaEditor

A port of ZMK to LavaEditor: a `model.wasm` extension built from Swift
against the LavaEditor model SDK (`../../HelloWorld`). The VS Code
extension in `../src` is unchanged; this folder is not part of its package.

## Build and install

```sh
./build.sh --link      # build model.wasm and link it into the editor's extensions
./build.sh --install   # or copy it there
swift test             # ZMKCore's tests, natively
```

The extension goes to `${XDG_DATA_HOME:-~/.local/share}/lavaeditor/extensions/zmk`.
With `--link`, each rebuild reloads it in a running editor. Lines it logs
are in View → Extension Log, under `zmk`.

## What it does

Open the Valhalla root (the folder with `.gn`) in LavaEditor.

- **ZMK: Set Config** picks a configuration from `configs/*.yaml` and
  saves it in the folder's settings.
- **ZMK: Set Target** picks a target from `out.<config>/project.json`,
  with each target's type. Run a Minimal Build first if the configuration
  has never been built.
- **ZMK: Build** (Ctrl+Alt+B), **Clean Build**, **Deep Clean Build**,
  **Minimal Build** run `gnb <config> [--clean|--deep-clean] <gnbFlags> --
  <gnFlags> [target]` in `out.<config>`, as ZMK does. A build runs in the
  background; **ZMK: Stop Build** stops it.
- **Valhalla build system**, the helm in the activity bar, shows the
  configuration and target, each with a change button, and the build:
  running, built or failed. Its errors and warnings open under it, and
  clicking one opens the file at the line.
- A build's output streams into the panel's **Output** view (channel
  *Build*), which comes up when you start one; errors and warnings are
  coloured.
- Files with errors or warnings in the last build are marked in the
  Explorer, and their folders with them.
- **ZMK: Show Build Problems** puts the last build's problems in the
  Problems panel and underlines them in the editor.
- **clangd** is pointed at `out.<config>` (`--compile-commands-dir`), with
  `--query-driver` for the compilers the compile database names, so a
  cross GCC's headers are found. This is updated when the configuration
  changes and when a build rewrites `compile_commands.json`. No
  `.clangd` file is written to the tree.

## Settings

In `.lava/settings.json` (or `editor.json` for those not limited to the
folder), under `"extensions": {"zmk": {…}}`:

| Key | Default | |
|---|---|---|
| `config` | — | Configuration name. Folder only. |
| `target` | default target | Ninja target, `//dir:name` or `dir:name`. Folder only. |
| `gnb` | `gnb` | The build script, relative to the root: `gnbc` in a dev container. |
| `gnbFlags` | `[]` | Flags for `gnb`, before `--`. |
| `gnFlags` | `[]` | Flags after `--`. |
| `env` | `{}` | Build environment: a string sets a variable, `null` removes it. |
| `queryDriver` | `[]` | More `--query-driver` globs for clangd. |

ZMK's VS Code settings (`zmk.*` in `.vscode/settings.json`) are not read.

## Not ported yet

- Stopping a build stops `gnb`; ninja's children may finish their step.
- The targets, source tree and args views; tests; `project.json` hover,
  definitions and references; `.ninja_deps`; the toolchain rules
  (`zmk.toolchain`); copyright headers; the language-model tools.
