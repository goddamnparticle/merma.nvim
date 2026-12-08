if vim.g.loaded_merma then
  return
end
vim.g.loaded_merma = true

vim.api.nvim_create_user_command("Merma", function(cmd)
  require("merma").command(cmd)
end, {
  nargs = "*",
  range = true,
  complete = function(arglead, line)
    return require("merma").complete(arglead, line)
  end,
  desc = "Preview mermaid diagram under cursor (:Merma [float|external|close|export {file}|build|restart])",
})

vim.keymap.set("n", "<Plug>(merma-preview)", function()
  require("merma").preview()
end, { desc = "Preview mermaid diagram" })

-- Zero-config: if the user's config never calls setup(), do it with defaults
-- once startup is done (setup() from init.lua or lazy.nvim `opts` wins).
vim.schedule(function()
  require("merma").setup_once()
end)
