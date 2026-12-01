-- LSP, formatting and linting.
--
-- The same server list is used everywhere. The only difference is where the
-- binaries come from:
--   * Nix:     flake.nix puts them on PATH (lspsAndRuntimeDeps)
--   * Non-Nix: Mason downloads them and adds its bin dir to PATH
local nixUtils = require("nixCatsUtils")
local isNixCats = nixUtils.isNixCats

-- Mason package names to install when not on Nix.
local mason_tools = {
  -- LSPs
  "clangd",
  "eslint-lsp",
  "jdtls",
  "json-lsp",
  "lua-language-server",
  "pyright",
  "ruff",
  "rust-analyzer",
  "vtsls",
  "yaml-language-server",
  -- formatters
  "stylua",
  "prettierd",
  "google-java-format",
  "black",
  -- linters
  "shellcheck",
  "cpplint",
  "selene",
  "flake8",
  "checkstyle",
  -- debuggers
  "debugpy",
  "js-debug-adapter",
}

-- vtsls takes VS Code's TypeScript settings; the same block applies to JS and TS.
local ts_settings = {
  updateImportsOnFileMove = { enabled = "always" },
  suggest = { completeFunctionCalls = true },
  inlayHints = {
    enumMemberValues = { enabled = true },
    functionLikeReturnTypes = { enabled = true },
    parameterNames = { enabled = "all", suppressWhenArgumentMatchesName = false },
    parameterTypes = { enabled = true },
    propertyDeclarationTypes = { enabled = true },
    variableTypes = { enabled = true, suppressWhenTypeMatchesName = false },
  },
}

-- nixd: where nixpkgs and the NixOS / home-manager option sets come from.
-- With a flake-based system, export NH_FLAKE (or FLAKE) pointing at it and the
-- options are read from nixosConfigurations.<hostname>. Otherwise this falls
-- back to the classic <nixpkgs/nixos> + configuration.nix setup.
-- An expression that doesn't evaluate (e.g. no home-manager module) only
-- costs you those completions; nixd logs it and carries on.
local function nixd_settings()
  local flake = vim.env.NH_FLAKE or vim.env.FLAKE
  local nixpkgs, system
  if flake and flake ~= "" then
    local f = string.format('(builtins.getFlake "%s")', vim.fn.fnamemodify(flake, ":p"):gsub("/$", ""))
    nixpkgs = string.format("import %s.inputs.nixpkgs {}", f)
    system = string.format('%s.nixosConfigurations."%s"', f, vim.uv.os_gethostname())
  else
    nixpkgs = "import <nixpkgs> {}"
    -- NIX_PATH often has no `nixos-config` entry, so name the file directly.
    local config = "/etc/nixos/configuration.nix"
    system = vim.uv.fs_stat(config) and string.format("(import <nixpkgs/nixos> { configuration = %s; })", config)
      or "(import <nixpkgs/nixos> {})"
  end
  return {
    nixd = {
      nixpkgs = { expr = nixpkgs },
      formatting = { command = { "nixfmt" } },
      options = {
        nixos = { expr = system .. ".options" },
        home_manager = { expr = system .. ".options.home-manager.users.type.getSubOptions []" },
      },
    },
  }
end

local function servers()
  local s = {
    clangd = {},
    eslint = {},
    -- JSON / YAML validation and completion from schemastore.org
    -- (package.json, tsconfig.json, GitHub workflows, docker-compose, ...).
    jsonls = {
      settings = {
        json = { schemas = require("schemastore").json.schemas(), validate = { enable = true } },
      },
    },
    yamlls = {
      settings = {
        yaml = {
          -- Turn off yamlls' own schema store so SchemaStore.nvim's list is used.
          schemaStore = { enable = false, url = "" },
          schemas = require("schemastore").yaml.schemas(),
        },
      },
    },
    pyright = {},
    ruff = {},
    jdtls = {
      settings = { java = { signatureHelp = true, completion = true } },
    },
    lua_ls = {
      settings = {
        Lua = {
          completion = { callSnippet = "Replace" },
          diagnostics = { globals = { "vim", "nixCats" } },
          hint = { enable = true },
          telemetry = { enable = false },
        },
      },
    },
    rust_analyzer = {
      settings = {
        ["rust-analyzer"] = {
          checkOnSave = true,
          check = { command = "clippy" },
          procMacro = { enable = true },
        },
      },
    },
    vtsls = {
      settings = {
        complete_function_calls = true,
        vtsls = {
          -- Use the project's TypeScript from node_modules when there is one.
          autoUseWorkspaceTsdk = true,
          experimental = { completion = { enableServerSideFuzzyMatch = true } },
        },
        javascript = ts_settings,
        typescript = ts_settings,
      },
    },
  }
  if isNixCats then
    -- nixd only makes sense where Nix exists.
    s.nixd = { settings = nixd_settings() }
    -- nixpkgs' jdtls wrapper already picks a per-project workspace dir.
    s.jdtls.cmd = { "jdtls" }
  end
  return s
end

return {
  {
    "mason-org/mason.nvim",
    enabled = not isNixCats,
    lazy = true,
    opts = {},
  },
  {
    "WhoIsSethDaniel/mason-tool-installer.nvim",
    enabled = not isNixCats,
    lazy = true,
    opts = { ensure_installed = mason_tools },
  },

  {
    "neovim/nvim-lspconfig",
    enabled = nixUtils.enableForCategory("lsp"),
    event = { "BufReadPre", "BufNewFile" },
    dependencies = { "SchemaStore.nvim" },
    config = function()
      if not isNixCats then
        -- Run Mason setup first so its bin dir is on PATH before servers start.
        require("mason").setup()
        require("mason-tool-installer").setup({ ensure_installed = mason_tools })
      end

      local capabilities = require("blink.cmp").get_lsp_capabilities()
      capabilities.offsetEncoding = { "utf-16" }

      -- Hover / signature help borders come from `winborder` (lunavim.options).
      vim.lsp.config("*", { capabilities = capabilities })

      for name, cfg in pairs(servers()) do
        vim.lsp.config(name, cfg)
        vim.lsp.enable(name)
      end

      vim.api.nvim_create_autocmd("LspAttach", {
        group = vim.api.nvim_create_augroup("lunavim_lsp_attach", { clear = true }),
        callback = function(event)
          local function map(lhs, rhs, desc)
            vim.keymap.set("n", lhs, rhs, { buffer = event.buf, silent = true, desc = desc })
          end
          -- Signature help: Neovim's built-in insert-mode <C-s>. (<C-k> in normal
          -- mode is left to vim-tmux-navigator.)
          map("<leader>cd", vim.diagnostic.open_float, "Line Diagnostics")
          map("<leader>ca", vim.lsp.buf.code_action, "Code Action")
          map("<leader>cr", vim.lsp.buf.rename, "Rename")
          map("<leader>cw", vim.lsp.buf.workspace_symbol, "Workspace Symbol")
          map("K", vim.lsp.buf.hover, "Hover")
          map("gD", vim.lsp.buf.declaration, "Goto Declaration")
          map("gI", vim.lsp.buf.implementation, "Goto Implementation")
          map("gT", vim.lsp.buf.type_definition, "Type Definition")
          map("gd", vim.lsp.buf.definition, "Goto Definition")
          map("gr", vim.lsp.buf.references, "Goto References")

          local client = vim.lsp.get_client_by_id(event.data.client_id)
          if client and client.name == "vtsls" then
            local function source_action(kind)
              return function()
                vim.lsp.buf.code_action({ apply = true, context = { only = { kind }, diagnostics = {} } })
              end
            end
            map("<leader>co", source_action("source.organizeImports"), "Organize Imports")
            map("<leader>cM", source_action("source.addMissingImports.ts"), "Add missing imports")
            map("<leader>cu", source_action("source.removeUnused.ts"), "Remove unused imports")
            map("<leader>cD", source_action("source.fixAll.ts"), "Fix all TS diagnostics")
          end
        end,
      })
    end,
  },

  {
    "stevearc/conform.nvim",
    event = "BufWritePre",
    cmd = "ConformInfo",
    opts = {
      notify_on_error = true,
      format_on_save = function(bufnr)
        if vim.g.disable_autoformat or vim.b[bufnr].disable_autoformat then
          return
        end
        return { timeout_ms = 500, lsp_format = "fallback" }
      end,
      formatters_by_ft = (function()
        local prettier = { "prettierd", "prettier", stop_after_first = true }
        return {
          css = prettier,
          html = prettier,
          javascript = prettier,
          javascriptreact = prettier,
          typescript = prettier,
          typescriptreact = prettier,
          markdown = prettier,
          java = { "google-java-format" },
          lua = { "stylua" },
          nix = { "nixfmt" },
          python = { "black" },
          rust = { "rustfmt" },
        }
      end)(),
    },
  },

  {
    "mfussenegger/nvim-lint",
    event = { "BufReadPost", "BufWritePost" },
    config = function()
      local lint = require("lint")
      lint.linters_by_ft = {
        bash = { "shellcheck" },
        sh = { "shellcheck" },
        c = { "cpplint" },
        cpp = { "cpplint" },
        go = { "golangci-lint" },
        haskell = { "hlint" },
        java = { "checkstyle" },
        -- JS/TS: ESLint runs as an LSP (`eslint` server), not here.
        lua = { "selene" },
        nix = { "statix" }, -- nixd already reports unused bindings (what deadnix would add)
        python = { "flake8" },
      }
      vim.api.nvim_create_autocmd("BufWritePost", {
        group = vim.api.nvim_create_augroup("lunavim_lint", { clear = true }),
        callback = function()
          lint.try_lint(nil, { ignore_errors = true })
        end,
      })
    end,
  },

  { "b0o/SchemaStore.nvim", name = "SchemaStore.nvim", lazy = true },

  {
    -- Rewrites TypeScript's type errors into plain English in diagnostics.
    -- On Nix it's built from the `plugins-ts-error-translator` flake input.
    "dmmulroy/ts-error-translator.nvim",
    name = "ts-error-translator",
    event = { "BufReadPre", "BufNewFile" },
    opts = {},
  },

  { "folke/trouble.nvim", cmd = "Trouble", opts = { auto_close = true } },
}
