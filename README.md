<h1 align="center">macos-trash.yazi</h1>

<p align="center">
macOS-only trash management for <a target="_blank" rel="noopener noreferrer" href="https://github.com/sxyazi/yazi">Yazi</a>, powered by the trash-cli.
</p>

## What It Does

`macos-trash.yazi` manages items that are already in your macOS Trash. It does not move files to Trash. Instead, it lets you:

- Open `~/.Trash/` in Yazi
- Restore selected trashed items
- Permanently delete selected trashed items
- Empty the whole Trash
- Empty only items older than a given number of days

The plugin wraps the `trash` command and adds Yazi-native confirmation prompts, previews, and restore conflict handling.

## Features

- Open the Trash directly in Yazi
- Use the current selection, or the hovered item when nothing is selected
- Restore items to their original paths
- Detect restore conflicts when the destination already exists
- Cancel, skip conflicting items, or overwrite them
- Permanently delete selected items from the Trash view
- Preview items before emptying the Trash
- Delete only entries older than `N` days
- Show per-item size when available
- Report total freed size when emptying the whole Trash

## Requirements

- macOS (Ensure `.DS_Store` can be generated)
- A recent Yazi release with plugin support
- [walavave/trash-cli](https://www.github.com/walavave/trash-cli) 

> [!IMPORTANT]
>
> The original [trash-cli](https://github.com/andreafrancia/trash-cli) doesn't support macOS, check [here](https://github.com/andreafrancia/trash-cli/discussions/308).

## Installation

Install the plugin with Yazi's package manager:

```sh
ya pkg add walavave/macos-trash
```

Enable it in `~/.config/yazi/init.lua`:

```lua
require("macos-trash"):setup()
```

## Commands

Available actions:

```text
plugin macos-trash
plugin macos-trash -- menu
plugin macos-trash -- open
plugin macos-trash -- restore
plugin macos-trash -- delete
plugin macos-trash -- empty
plugin macos-trash -- emptyDays
```

Behavior:

- `menu`: show the interactive menu
- `open`: open the Trash directory
- `restore`: restore the current selection from Trash
- `delete`: permanently delete the current selection from Trash
- `empty`: empty the entire Trash after confirmation
- `emptyDays`: prompt for a positive integer and remove items older than that many days

`restore` and `delete` are meant to be run from inside the Trash view. If you run them elsewhere, the plugin offers to open the Trash and asks you to run the action again.

## Keymap Example

Menu entry:

```toml
[mgr]
prepend_keymap = [
  { on = ["R", "b"], run = "plugin macos-trash", desc = "macOS Trash menu" },
]
```

Direct bindings:

```toml
[mgr]
prepend_keymap = [
  { on = ["R", "o"], run = "plugin macos-trash -- open", desc = "Open Trash" },
  { on = ["R", "r"], run = "plugin macos-trash -- restore", desc = "Restore from Trash" },
  { on = ["R", "d"], run = "plugin macos-trash -- delete", desc = "Delete from Trash" },
  { on = ["R", "e"], run = "plugin macos-trash -- empty", desc = "Empty Trash" },
  { on = ["R", "D"], run = "plugin macos-trash -- emptyDays", desc = "Empty Trash by Days" },
]
```

## Restore Behavior

When restoring items, the plugin:

1. Resolves the selected Trash entries.
2. Checks whether the original destination already exists.
3. Lets you cancel, skip conflicts, or overwrite conflicting items.
4. Shows a final confirmation before the restore runs.

If overwrite is chosen, restore operations run in reverse list order so the `trash restore` indices remain stable while the Trash contents change.

## Selection Rules

- If you selected files in Yazi, those are used
- If nothing is selected, the hovered item is used
- If duplicate names exist in Trash, the plugin disambiguates them as `name`, `name_1`, `name_2`, and so on

## Troubleshooting

`Trash is already empty`

- Ensure `.DS_Store` is in your `~/.Trash/`

`trash not found`

- Ensure walavave/trash-cli is installed, not https://github.com/andreafrancia/trash-cli
- Ensure Yazi can see it in `PATH`

`Trash directory not found`

- Verify that `trash_dir` points to an existing directory
- The default directory is `~/.Trash/`

`No files selected`

- Select one or more items in the Trash view
- Or move the cursor to a trashed item and run the command without a selection
