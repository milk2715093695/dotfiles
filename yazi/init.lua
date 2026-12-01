require("full-border"):setup {
	-- Available values: "plain", "rounded"
	set = "rounded",
}

-- 颜色和样式
th.git = th.git or {}
th.git.unstaged = ui.Style():fg("yellow")     	-- 未暂存修改
th.git.staged = ui.Style():fg("green")       	-- 已暂存
th.git.updated = ui.Style():fg("yellow")      	-- 更新
th.git.deleted = ui.Style():fg("red"):bold()    -- 删除-红色加粗
th.git.added = ui.Style():fg("green")           -- 新增-绿色
th.git.clean = ui.Style():fg("gray")
th.git.ignored = ui.Style():fg("darkgray")
th.git.untracked = ui.Style():fg("magenta")
th.git.unknown = ui.Style()

-- 自定义状态符号
th.git.unstaged_sign = "M"
th.git.staged_sign = "M"
th.git.updated_sign = "U"
th.git.deleted_sign = "D"
th.git.added_sign = "U"
th.git.clean_sign = "✔"
th.git.untracked_sign = "?"
th.git.ignored_sign = "I"
th.git.unknown_sign = ""

require("git"):setup {
    order = 1500,
}
