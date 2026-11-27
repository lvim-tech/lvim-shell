-- lvim-shell.addons: ready-made launchers for popular terminal programs used in a Neovim workflow — file
-- managers, fuzzy finders, git / database / container / cloud TUIs, system + disk + network monitors, HTTP/API
-- clients, mail / feed / chat and music players, plus interactive GREP→QUICKFIX finders. Each entry is a small
-- spec; `M.run` wires it through lvim-shell (a float or split), running it inside the target directory and
-- pointing FILE-RETURNING tools at $LVIM_SHELL_FILE so the chosen path opens straight back in Neovim (grep→qf
-- tools write $LVIM_SHELL_QF instead and default their open method to "qf"). Pure TUIs (a git client, a monitor,
-- …) get ONLY the close mapping, so lvim-shell never steals the program's own Ctrl-chords.
--
-- Usage:
--   require("lvim-shell.addons").setup({ … })           -- override ONLY specific addons (cmd/env/mode/…)
--   require("lvim-shell.addons").command()              -- register :LvimShell <name> [dir]  (PRIMARY)
--   require("lvim-shell.addons").commands()             -- also add per-addon :Lvim<Name> shortcuts (optional)
--   require("lvim-shell.addons").run("lazygit", "~/x")  -- launch directly from Lua
--   require("lvim-shell.addons").available()            -- names whose binary is on PATH
--
---@module "lvim-shell.addons"

local shell = require("lvim-shell")

--- Convert an addon key ("fzf_preview") to its PascalCase display / command suffix ("FzfPreview").
---@param name string
---@return string
local function pascal(name)
    return (name:gsub("_(%l)", function(c)
        return c:upper()
    end):gsub("^%l", string.upper))
end

-- Accepted layout subcommands (the same vocabulary as lvim-utils / LvimPicker): "float" (centred), "area" (the
-- cmdline/msgarea dock — editor + statusline stay ABOVE it), "bottom" (a bottom float dock). down / split are
-- accepted aliases of bottom. The dock height comes from the shared `lvim-utils config.dock.geometry`.
---@type table<string, boolean>
local POSITIONS = {
    float = true,
    area = true,
    bottom = true,
    down = true,
    split = true,
}

-- The layout tokens offered in completion.
local POSITION_KEYS = { "float", "area", "bottom" }

--- Pull a POSITION token and a directory out of an arg list (order-independent): a token that is a known
--- position is the position; any other token is the dir.
---@param args string[]
---@return string|nil position, string|nil dir
local function split_pos_dir(args)
    local position, dir
    for _, a in ipairs(args) do
        if POSITIONS[a] ~= nil then
            position = a
        else
            dir = a
        end
    end
    return position, dir
end

---@class LvimShellAddon
---@field bin string             executable checked on PATH (the availability gate)
---@field needs? string[]        EXTRA executables that must ALSO be on PATH (e.g. a grep→qf addon needs its
---                              finder AND its grepper); all of them gate availability alongside `bin`
---@field cmd string             the bare invocation, run WITH the terminal job's cwd = dir (file-returners write $LVIM_SHELL_FILE)
---@field desc string            one-line description (used in completion)
---@field returns_files? boolean writes $LVIM_SHELL_FILE → the pick opens in Neovim (default false = pure TUI)
---@field mode? "float"|"split"  how to open (default "float")
---@field suffix? string         key replayed after a method key for file-returners (default "<CR>")
---@field config? table          extra per-call lvim-shell config
---@field session? fun(): string?, string?  a name that keeps the program's state apart (exported as $LVC_SESSION), and the dir it starts in
---@field tab_cmd? string         Ex command the "tab" open method runs instead of `tabedit` …
---@field tab_needs? string       … when this Ex command exists (e.g. a tab manager that is loaded)

local M = {}

--- Whether EVERY binary an addon needs is on PATH — its `bin` plus each entry of `needs` (a grep→quickfix
--- addon needs both the interactive finder and the grepper). The single availability predicate shared by
--- `available()` and `run()`.
---@param a LvimShellAddon
---@return boolean
local function addon_available(a)
    if vim.fn.executable(a.bin) ~= 1 then
        return false
    end
    for _, extra in ipairs(a.needs or {}) do
        if vim.fn.executable(extra) ~= 1 then
            return false
        end
    end
    return true
end

-- The registry. `cmd` is the bare invocation — `M.run` hands `dir` to the terminal job as its `cwd` (no shell-side
-- `cd`), so file managers open the dir and finders search it. File-returning tools redirect / flag their result
-- into "$LVIM_SHELL_FILE"; relative result paths are resolved back against that cwd on exit.
---@type table<string, LvimShellAddon>
M.registry = {
    -- ── File managers (return the chosen path) ──────────────────────────────────
    -- lvc (lvim-fuzzy-commander): two panels. Enter on a file (or the marked ones) is the choice and opens in the
    -- editor here; `oe` and the other editor commands go to THIS Neovim through its RPC socket (no second editor
    -- inside the terminal) — unless lvc's own config file names an editor, which wins.
    lvc = {
        bin = "lvc",
        desc = "File commander (two panels)",
        returns_files = true,
        -- the "tab" key opens a new lvim-space tab (not a Neovim tabpage) while lvim-space is there
        tab_cmd = "LvimSpace tab edit",
        tab_needs = "LvimSpace",
        -- tabs are kept per lvim-space project (its root is where a project's lvc starts the first time, after that
        -- where it was left); outside a project one shared set is kept, first started in Neovim's own directory
        session = function()
            local ok, st = pcall(require, "lvim-space.api.state")
            local okd, data = pcall(require, "lvim-space.api.data")
            if not (ok and okd and st.project_id) then
                return "no-project", nil
            end
            local p = data.find_project_by_id(st.project_id)
            if not (p and p.path) then
                return "no-project", nil
            end
            return "project-" .. tostring(st.project_id), p.path
        end,
        -- lvc draws its own title, bars and key hints: no frame title and no footer button bar around it (the open
        -- keys — Ctrl-e / x / v / t / q — stay bound)
        config = {
            footer = false,
            -- the frame's own sector keys (C-j down to its footer, C-k back) are not bound: without a footer they
            -- would only swallow the keys lvc has its own use for (C-j = its button bar, C-k = up); C-q stays the quickfix
            -- method (lvc quits with C-c q)
            mappings = { footer = false, nav_up = false },
            ui = { float = { title = false } },
            -- Neovim's terminal answers no terminal query and drops kitty graphics: with the outer terminal's variables
            -- inherited, lvc probes it (cell size, kitty graphics), waits out each probe's timeout and then sends images
            -- that never show. Empty = not set: lvc draws at once, the font icons and half-block previews.
            env = {
                KITTY_WINDOW_ID = "",
                GHOSTTY_RESOURCES_DIR = "",
                GHOSTTY_BIN_DIR = "",
                TERM_PROGRAM = "",
                ZELLIJ = "",
            },
        },
        cmd = [[VISUAL='nvim --server "$NVIM" --remote' EDITOR='nvim --server "$NVIM" --remote' lvc ${LVC_SESSION:+--session} ${LVC_SESSION:+"$LVC_SESSION"} --chooser-file "$LVIM_SHELL_FILE"]],
    },
    -- lfz (lvim-fuzzy-cli): the fuzzy finder as a terminal program. Its editor is replaced by a command that writes the
    -- chosen files to the result file, so Enter and the open-method keys (Ctrl-e / x / v / t / q) open them in THIS
    -- Neovim the way the picker does. Its own title, footer and keys stay lvim-shell's out of the way (as for lvc).
    lfz = {
        bin = "lfz",
        desc = "Fuzzy finder (terminal)",
        returns_files = true,
        tab_cmd = "LvimSpace tab edit",
        tab_needs = "LvimSpace",
        config = {
            footer = false,
            mappings = { footer = false, nav_up = false },
            ui = { float = { title = false } },
            env = { KITTY_WINDOW_ID = "", GHOSTTY_RESOURCES_DIR = "", GHOSTTY_BIN_DIR = "", TERM_PROGRAM = "", ZELLIJ = "" },
        },
        cmd = [[lfz --editor 'printf "%s\n" {file} > "$LVIM_SHELL_FILE"']],
    },
    yazi = {
        bin = "yazi",
        desc = "File manager (Rust)",
        returns_files = true,
        cmd = 'yazi --chooser-file="$LVIM_SHELL_FILE"',
    },
    ranger = {
        bin = "ranger",
        desc = "File manager (Python)",
        returns_files = true,
        suffix = "l",
        cmd = 'ranger --choosefiles="$LVIM_SHELL_FILE"',
    },
    nnn = { bin = "nnn", desc = "File manager (fast, C)", returns_files = true, cmd = 'nnn -p "$LVIM_SHELL_FILE"' },
    lf = { bin = "lf", desc = "File manager (Go)", returns_files = true, cmd = 'lf -selection-path "$LVIM_SHELL_FILE"' },
    vifm = {
        bin = "vifm",
        desc = "File manager (vi-like)",
        returns_files = true,
        suffix = "l",
        cmd = 'vifm --choose-files "$LVIM_SHELL_FILE"',
    },
    xplr = { bin = "xplr", desc = "File explorer (hackable)", returns_files = true, cmd = 'xplr > "$LVIM_SHELL_FILE"' },
    broot = {
        bin = "broot",
        desc = "Tree navigator",
        returns_files = true,
        cmd = 'broot --print-path > "$LVIM_SHELL_FILE"',
    },

    -- ── Fuzzy finders (return the selection) ────────────────────────────────────
    fzf = { bin = "fzf", desc = "Fuzzy finder", returns_files = true, cmd = 'fzf > "$LVIM_SHELL_FILE"' },
    fzf_preview = {
        bin = "fzf",
        desc = "Fuzzy finder + preview",
        returns_files = true,
        cmd = "fzf --preview 'bat --color=always --style=numbers {} 2>/dev/null || cat {}' > \"$LVIM_SHELL_FILE\"",
    },
    skim = { bin = "sk", desc = "Fuzzy finder (Rust)", returns_files = true, cmd = 'sk > "$LVIM_SHELL_FILE"' },
    television = {
        bin = "tv",
        desc = "Fuzzy finder (television)",
        returns_files = true,
        cmd = 'tv > "$LVIM_SHELL_FILE"',
    },

    -- ── Grep → quickfix (interactive matches into the quickfix list) ─────────────
    -- These write grep-style `file:line:col:text` rows to $LVIM_SHELL_QF, so on exit lvim-shell fills the
    -- quickfix list (`config.edit_cmd = "qf"` makes "qf" the DEFAULT method, so no in-terminal <C-q> is needed;
    -- the user can still switch to edit/split/… per pick). fzf runs the finder interactively via its own
    -- `reload` bind and multi-select (Tab). POSIX-only (rg/grep/sed pipeline) — `needs` gates them so they are
    -- offered ONLY when the whole toolchain is on PATH.
    live_grep = {
        bin = "fzf",
        needs = { "rg" },
        desc = "Live grep (rg + fzf) → quickfix",
        returns_files = true,
        config = { edit_cmd = "qf" },
        -- rg --column --line-number --no-heading emits exactly `file:line:col:text`; fzf's start/change reload
        -- re-runs it on the live query {q}; the (multi-)selection is written verbatim to the QF file.
        cmd = table.concat({
            ": | fzf --disabled --multi --delimiter :",
            "--prompt 'rg> '",
            "--bind 'start:reload:rg --column --line-number --no-heading --smart-case -- {q} || true'",
            "--bind 'change:reload:rg --column --line-number --no-heading --smart-case -- {q} || true'",
            '> "$LVIM_SHELL_QF"',
        }, " "),
    },
    grep_qf = {
        bin = "fzf",
        needs = { "grep" },
        desc = "Live grep (grep + fzf) → quickfix",
        returns_files = true,
        config = { edit_cmd = "qf" },
        -- grep -rInH emits `file:line:text` (no column); the sed inserts a `:1:` column so each row becomes the
        -- `file:line:col:text` the quickfix reader expects.
        cmd = table.concat({
            ": | fzf --disabled --multi --delimiter :",
            "--prompt 'grep> '",
            "--bind 'start:reload:grep -rInH -- {q} . 2>/dev/null || true'",
            "--bind 'change:reload:grep -rInH -- {q} . 2>/dev/null || true'",
            "| sed -E 's/^([^:]+):([0-9]+):/\\1:\\2:1:/'",
            '> "$LVIM_SHELL_QF"',
        }, " "),
    },

    -- ── Git ─────────────────────────────────────────────────────────────────────
    lazygit = { bin = "lazygit", desc = "Git TUI (lazygit)", cmd = "lazygit" },
    gitui = { bin = "gitui", desc = "Git TUI (Rust)", cmd = "gitui" },
    tig = { bin = "tig", desc = "Git history browser", cmd = "tig" },
    gitu = { bin = "gitu", desc = "Git TUI (magit-like)", cmd = "gitu" },
    serie = { bin = "serie", desc = "Git commit graph", cmd = "serie" },

    -- ── Databases ───────────────────────────────────────────────────────────────
    lazysql = { bin = "lazysql", desc = "SQL client TUI", cmd = "lazysql" },
    harlequin = { bin = "harlequin", desc = "SQL IDE (Python)", cmd = "harlequin" },
    gobang = { bin = "gobang", desc = "SQL client (Rust)", cmd = "gobang" },
    rainfrog = { bin = "rainfrog", desc = "Postgres TUI", cmd = "rainfrog" },

    -- ── Containers / Kubernetes / cloud ─────────────────────────────────────────
    lazydocker = { bin = "lazydocker", desc = "Docker TUI (lazydocker)", cmd = "lazydocker" },
    k9s = { bin = "k9s", desc = "Kubernetes TUI", cmd = "k9s" },
    dry = { bin = "dry", desc = "Docker manager", cmd = "dry" },
    ctop = { bin = "ctop", desc = "Container metrics", cmd = "ctop" },
    oxker = { bin = "oxker", desc = "Docker TUI (Rust)", cmd = "oxker" },
    kdash = { bin = "kdash", desc = "Kubernetes dashboard", cmd = "kdash" },

    -- ── System monitors ─────────────────────────────────────────────────────────
    htop = { bin = "htop", desc = "Process viewer", cmd = "htop" },
    btop = { bin = "btop", desc = "Resource monitor (btop)", cmd = "btop" },
    bottom = { bin = "btm", desc = "Resource monitor (bottom)", cmd = "btm" },
    glances = { bin = "glances", desc = "System overview", cmd = "glances" },
    bpytop = { bin = "bpytop", desc = "Resource monitor (Python)", cmd = "bpytop" },
    gotop = { bin = "gotop", desc = "Activity monitor (Go)", cmd = "gotop" },
    nvtop = { bin = "nvtop", desc = "GPU monitor", cmd = "nvtop" },
    gtop = { bin = "gtop", desc = "System dashboard (Node)", cmd = "gtop" },

    -- ── Disk usage ──────────────────────────────────────────────────────────────
    ncdu = { bin = "ncdu", desc = "Disk usage analyzer", cmd = "ncdu" },
    gdu = { bin = "gdu", desc = "Disk usage (Go)", cmd = "gdu" },
    dua = { bin = "dua", desc = "Disk usage (interactive)", cmd = "dua interactive" },
    diskonaut = { bin = "diskonaut", desc = "Disk space navigator", cmd = "diskonaut" },

    -- ── HTTP / API clients ──────────────────────────────────────────────────────
    atac = { bin = "atac", desc = "API client (Rust)", cmd = "atac" },
    slumber = { bin = "slumber", desc = "API client (Rust)", cmd = "slumber" },
    posting = { bin = "posting", desc = "API client (Python)", cmd = "posting" },

    -- ── Mail / feeds / chat ─────────────────────────────────────────────────────
    neomutt = { bin = "neomutt", desc = "Email client", cmd = "neomutt" },
    aerc = { bin = "aerc", desc = "Email client (aerc)", cmd = "aerc" },
    newsboat = { bin = "newsboat", desc = "RSS/Atom reader", cmd = "newsboat" },
    weechat = { bin = "weechat", desc = "Chat client (IRC/…)", cmd = "weechat" },
    irssi = { bin = "irssi", desc = "IRC client", cmd = "irssi" },

    -- ── Music ───────────────────────────────────────────────────────────────────
    ncmpcpp = { bin = "ncmpcpp", desc = "MPD client", cmd = "ncmpcpp" },
    cmus = { bin = "cmus", desc = "Music player (cmus)", cmd = "cmus" },
    spotify = { bin = "spt", desc = "Spotify (spotify-tui)", cmd = "spt" },
    musikcube = { bin = "musikcube", desc = "Music player (musikcube)", cmd = "musikcube" },

    -- ── Productivity / misc dev ─────────────────────────────────────────────────
    taskwarrior = { bin = "taskwarrior-tui", desc = "Taskwarrior TUI", cmd = "taskwarrior-tui" },
    dooit = { bin = "dooit", desc = "TODO manager", cmd = "dooit" },
    termscp = { bin = "termscp", desc = "File transfer (SCP/SFTP/…)", cmd = "termscp" },
    gpg_tui = { bin = "gpg-tui", desc = "GnuPG key manager", cmd = "gpg-tui" },
    bandwhich = { bin = "bandwhich", desc = "Network usage by process", cmd = "bandwhich" },
    impala = { bin = "impala", desc = "Wi-Fi manager", cmd = "impala" },
    bluetui = { bin = "bluetui", desc = "Bluetooth manager", cmd = "bluetui" },
}

--- The addon spec for `name`, or nil.
---@param name string
---@return LvimShellAddon|nil
function M.get(name)
    return M.registry[name]
end

--- Override / extend addon specs — deep-merges each entry into the registry, so you tweak ONLY the addons you
--- name (the rest keep their defaults) or add new ones. Common uses: extra job env for real colours (e.g.
--- neomutt with a direct-colour TERM), or replacing a command / mode / suffix. Call before command()/commands().
---   require("lvim-shell.addons").setup({
---       neomutt = { config = { env = { TERM = "kitty-direct" } } }, -- real colours
---       lazygit = { mode = "split" },                               -- open in a split instead
---   })
---@param overrides table<string, table>  addon name → a partial spec merged over the default
---@return nil
function M.setup(overrides)
    for name, spec in pairs(overrides or {}) do
        M.registry[name] = vim.tbl_deep_extend("force", M.registry[name] or {}, spec)
    end
end

--- The addon names whose binary is on PATH, sorted.
---@return string[]
function M.available()
    local names = {}
    for name, a in pairs(M.registry) do
        if addon_available(a) then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

--- Launch an addon by name inside `dir` (default cwd) via lvim-shell. `position` overrides where it opens —
--- "float" (default, centred), "area" (cmdline/msgarea dock) or "bottom" (a bottom dock; down/split alias bottom); the dock
--- size comes from the shared `lvim-utils config.dock.geometry`. Notifies + returns when the name is unknown or its binary
--- is missing. Pure TUIs get only the close mapping; file-returners keep the full open-method mappings.
---@param name string
---@param dir? string
---@param position? string  "float" | "area" | "bottom" (aliases: down, split → bottom); nil = addon default
---@return nil
function M.run(name, dir, position)
    local a = M.registry[name]
    if not a then
        vim.notify("lvim-shell: unknown addon '" .. tostring(name) .. "'", vim.log.levels.WARN)
        return
    end
    if not addon_available(a) then
        -- List every required binary that is missing (the `bin` plus any `needs`), so a grep→qf addon reports
        -- the whole toolchain rather than just its finder.
        local missing = {}
        for _, b in ipairs(vim.list_extend({ a.bin }, a.needs or {})) do
            if vim.fn.executable(b) ~= 1 then
                missing[#missing + 1] = b
            end
        end
        vim.notify(
            ("lvim-shell: '%s' not available (needs on PATH: %s)"):format(name, table.concat(missing, ", ")),
            vim.log.levels.WARN
        )
        return
    end

    -- `:p` already expands `~` (the only expansion wanted here); `vim.fn.expand` is NOT used because it
    -- also interpolates cmdline-specials (`%` → current file, `#`, `*` …), mangling a directory that
    -- literally contains one of those characters.
    local session, session_dir
    if a.session then
        session, session_dir = a.session()
    end
    local no_dir = not (dir and dir ~= "")
    dir = vim.fn.fnamemodify(no_dir and (session_dir or vim.fn.getcwd()) or dir, ":p")
    local cmd = a.cmd

    ---@type table
    local cfg = vim.tbl_deep_extend("force", {
        -- the border-title shows the addon, e.g. "LvimShell Yazi"
        ui = { float = { title = "LvimShell " .. pascal(name) } },
        cwd = dir,
    }, a.config or {})
    if a.session then
        cfg.env = vim.tbl_extend("force", cfg.env or {}, { LVC_SESSION = session or "" })
    end
    if a.tab_cmd and a.tab_needs and vim.fn.exists(":" .. a.tab_needs) == 2 then
        cfg.tab_cmd = a.tab_cmd
    end
    if not a.returns_files then
        -- A pure TUI: disable the file-open method mappings so its Ctrl-keys reach the program (close stays).
        cfg = vim.tbl_deep_extend("force", {
            mappings = { edit = false, split = false, vsplit = false, tabedit = false, qf = false },
        }, cfg)
    end

    -- Resolve the position: explicit arg → addon default (mode) → float.
    local pos = (position and POSITIONS[position] and position) or (a.mode == "split" and "bottom") or "float"
    -- Normalize the documented aliases to their canonical layout key. Without this, `down`/`split`
    -- leak downstream as a bogus fourth layout: a phantom panel slot, a dock stack no other consumer
    -- shares (breaking one-visible-per-layout vs a real `bottom`), and float-fraction geometry.
    if pos == "down" or pos == "split" then
        pos = "bottom"
    end
    if pos == "float" then
        shell.float(cmd, a.suffix or "<CR>", next(cfg) ~= nil and cfg or nil)
    else
        shell.split(cmd, a.suffix or "<CR>", cfg, pos)
    end
end

--- Layout + directory completion after the addon name: the `float`/`area`/`bottom` tokens matching
--- `lead`, then directory candidates.
---@param lead string
---@return string[]
local function complete_pos_dir(lead)
    local out = {}
    for _, p in ipairs(POSITION_KEYS) do
        if p:find(lead, 1, true) == 1 then
            out[#out + 1] = p
        end
    end
    vim.list_extend(out, vim.fn.getcompletion(lead, "dir"))
    return out
end

--- OPTIONAL shortcuts on top of `:LvimShell` — register a `:Lvim<Name>` command for every addon whose binary is
--- on PATH (e.g. `:LvimYazi`, `:LvimLazygit`, `:LvimHtop`, `:LvimFzfPreview`). Each takes an optional position
--- (`float`/`area`/`bottom`) and directory. Call once (re-run after installing a new tool to pick it up).
---@return nil
function M.commands()
    for _, name in ipairs(M.available()) do
        local a = M.registry[name]
        vim.api.nvim_create_user_command("Lvim" .. pascal(name), function(o)
            local position, dir = split_pos_dir(vim.split(o.args, "%s+", { trimempty = true }))
            M.run(name, dir, position)
        end, {
            nargs = "*",
            complete = function(lead)
                return complete_pos_dir(lead)
            end,
            desc = a.desc,
        })
    end
end

--- Register the primary `:LvimShell {name} [float|area|bottom] [dir]` command — the canonical
--- single-namespace entry (like :LvimDeps / :LvimSpace). Completes the addon name (on PATH), then the position
--- and directory. Call once from your config.
---@return nil
function M.command()
    vim.api.nvim_create_user_command("LvimShell", function(o)
        local args = vim.split(o.args, "%s+", { trimempty = true })
        local name = args[1]
        table.remove(args, 1)
        local position, dir = split_pos_dir(args)
        M.run(name, dir, position)
    end, {
        nargs = "+",
        desc = "Launch a lvim-shell addon: :LvimShell <name> [float|area|bottom] [dir]",
        complete = function(lead, line)
            local parts = vim.split(line, "%s+", { trimempty = true })
            local completing_first = #parts <= 1 or (#parts == 2 and lead ~= "")
            if completing_first then
                return vim.tbl_filter(function(n)
                    return n:find(lead, 1, true) == 1
                end, M.available())
            end
            return complete_pos_dir(lead)
        end,
    })
end

return M
