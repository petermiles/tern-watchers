--!strict
-- Watchers: status and controls for long-running watchers (launchd jobs that run headless omp sessions).
-- Every fact comes from `tern-watch ls --json` (bin/tern-watch in this plugin); every control runs `tern-watch <verb>`.
-- Offers a panel (palette: "Watchers: show the panel"), a widget-bar widget and toasts when a watcher goes bad.

local ui = tern.ui
local PLUGIN = tern.plugin.id
local HOME = tern.getenv("HOME") or ""
local CLI = tern.plugin.dir .. "/bin/tern-watch"
local TITLE = "Watchers"
local ABOUT = "Long-running watchers from tern-watch: state, last run, today's spend. Run now starts a run, "
	.. "Pause unloads the LaunchAgent (the plist stays), Log follows the log, Session opens the last run in omp."
local PANEL_SHARE = 0.26
local POLL_MS = 30000
local BAD = { failed = true, capped = true, removed = true }
local TONE = { running = "accent", ok = "success", failed = "error", capped = "warning", paused = "muted", removed = "muted" }

type Spend = { usd: number, cap: number? }
type LastRun = { dir: string, at: string, out: string, session: string?, usd: number }
type Watcher = {
	name: string,
	title: string,
	state: string,
	log: string,
	intervalSec: number?,
	runningSince: string?,
	lastRun: LastRun?,
	lastLog: string?,
	spend: Spend?,
	note: string?,
}

local watchers: { Watcher } = {}
local lastError: string? = nil
local seen: { [string]: string } = {}
local panels: { [number]: boolean } = {}
local busy: { [string]: boolean } = {}

-- Tern's window process may lack the user's shell PATH: find bun, and pass its folder on.
local function bunPath(): string
	for _, p in {
		HOME .. "/.local/share/mise/installs/bun/latest/bin/bun",
		HOME .. "/.bun/bin/bun",
		"/opt/homebrew/bin/bun",
		"/usr/local/bin/bun",
	} do
		if tern.fs.exists(p) then
			return p
		end
	end
	return "bun"
end
local BUN = bunPath()

local function cli(args: { string }, done: (any, any?) -> ())
	local argv = { BUN, CLI }
	for _, a in args do
		table.insert(argv, a)
	end
	tern.process.run(argv, { timeout_ms = 20000 }, done)
end

-- ISO 8601 UTC → seconds ago. os.time reads a table as local time; correct by the local UTC offset.
local function agoSecs(iso: string?): number?
	if not iso then
		return nil
	end
	local y, mo, d, h, mi, s = string.match(iso, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not y then
		return nil
	end
	local now = os.time()
	local asLocal = os.time({ year = tonumber(y) :: number, month = tonumber(mo) :: number, day = tonumber(d) :: number, hour = tonumber(h) :: number, min = tonumber(mi) :: number, sec = tonumber(s) :: number })
	local offset = os.difftime(os.time(os.date("*t", now) :: any), os.time(os.date("!*t", now) :: any))
	return math.max(0, now - (asLocal + offset))
end

local function ago(iso: string?): string
	local s = agoSecs(iso)
	if not s then
		return "never"
	end
	if s < 90 then
		return string.format("%ds ago", s)
	elseif s < 5400 then
		return string.format("%dm ago", math.floor(s / 60 + 0.5))
	end
	return string.format("%dh ago", math.floor(s / 3600 + 0.5))
end

local function money(sp: Spend?): string
	if not sp then
		return ""
	end
	local s = string.format("$%.2f", sp.usd)
	if sp.cap then
		s ..= string.format(" of $%.2f", sp.cap)
	end
	return s
end

local function lastLine(text: string): string
	local out = ""
	for line in string.gmatch(text, "[^\n]+") do
		out = line
	end
	return out
end

local function watcherCard(w: Watcher): any
	local items: { { any } } = {}
	local state = w.state
	if w.runningSince then
		state ..= " for " .. string.gsub(ago(w.runningSince), " ago", "")
	end
	table.insert(items, { "state", ui.span(state, TONE[w.state] or "muted") })
	if w.lastRun then
		local lr = w.lastRun :: LastRun
		table.insert(items, { "last run", ago(lr.at) .. string.format(" · $%.2f · ", lr.usd) .. lastLine(lr.out) })
	end
	if w.lastLog then
		table.insert(items, { "log", ui.span(w.lastLog :: string, "muted") })
	end
	if w.spend then
		table.insert(items, { "today", money(w.spend) })
	end
	if w.intervalSec then
		table.insert(items, { "schedule", string.format("every %dm", math.floor((w.intervalSec :: number) / 60)) })
	end
	if w.note then
		table.insert(items, { "note", ui.span(w.note :: string, "warning") })
	end
	local loaded = w.state ~= "paused" and w.state ~= "removed"
	local pending = busy[w.name] == true
	local buttons = {
		ui.button("Run now", {
			key = "run",
			size = "sm",
			variant = "primary",
			icon = "run",
			disabled = (not loaded) or w.state == "running" or pending,
			busy = pending,
			actions = { click = "run=" .. w.name },
		}),
		ui.button(if loaded then "Pause" else "Resume", {
			key = "toggle",
			size = "sm",
			disabled = w.state == "removed" or pending,
			actions = { click = (if loaded then "pause=" else "resume=") .. w.name },
		}),
		ui.button("Log", { key = "log", size = "sm", icon = "terminal", actions = { click = "log=" .. w.name } }),
		ui.button("Session", {
			key = "session",
			size = "sm",
			icon = "history",
			disabled = not (w.lastRun and (w.lastRun :: LastRun).session),
			actions = { click = "session=" .. w.name },
		}),
	}
	return ui.card(w.title, { ui.kv(items), ui.row(buttons) }, {
		key = "w-" .. w.name,
		icon = "activity",
		meta = { ui.span(w.state, TONE[w.state] or "muted") },
	})
end

local function viewOf(): any
	local cards = {}
	if lastError then
		table.insert(cards, ui.text({ ui.span("tern-watch failed: " .. (lastError :: string), "error") }))
	end
	for _, w in watchers do
		table.insert(cards, watcherCard(w))
	end
	if #watchers == 0 and not lastError then
		table.insert(cards, ui.text({ ui.span("No watchers. Add a manifest to ~/.config/tern-watchers (see the README).", "muted") }))
	end
	table.insert(cards, ui.button("Refresh", { key = "refresh", size = "sm", icon = "repeat", actions = { click = "refresh" } }))
	return ui.node("col", { key = "root", gap = "md" }, cards)
end

local function livePanels(cx: any): { number }
	local out = {}
	for _, canvas in cx.canvas:list() do
		if canvas.owner == PLUGIN and canvas.title == TITLE and cx.session:pane(canvas.pane) then
			panels[canvas.pane] = true
			table.insert(out, canvas.pane)
		end
	end
	return out
end

local function redraw(cx: any)
	local view = viewOf()
	for _, pane in livePanels(cx) do
		cx.canvas:set(pane, { view = view })
	end
end

local function byName(name: string): Watcher?
	for _, w in watchers do
		if w.name == name then
			return w
		end
	end
	return nil
end

-- Toast once when a watcher turns failed, capped or removed (not on the first poll after a reload).
local function noteTransitions(cx: any)
	for _, w in watchers do
		local before = seen[w.name]
		if before and before ~= w.state and BAD[w.state] then
			cx:toast("error", w.title .. " is " .. w.state, w.note or w.lastLog)
		end
		seen[w.name] = w.state
	end
end

local function refresh(cx: any?)
	cli({ "ls", "--json" }, function(result: any, later: any?)
		if result.status == 0 then
			local ok, data = pcall(tern.json.decode, result.stdout)
			if ok and type(data) == "table" then
				watchers = (data :: any).watchers or {}
				lastError = nil
			else
				lastError = "bad JSON from tern-watch ls"
			end
		else
			lastError = lastLine(result.stderr ~= "" and result.stderr or result.stdout)
		end
		tern.chrome.refresh()
		local c = later or cx
		if c then
			noteTransitions(c)
			redraw(c)
		end
	end)
end

local function showPanel(cx: any)
	local session = cx.sessions:current().id
	for _, pane in livePanels(cx) do
		local tab = cx.session:tab_of(pane)
		for _, t in cx.session:tabs() do
			if t.id == tab and t.session == session then
				cx.layout:focus(pane)
				return
			end
		end
	end
	local pane, err = cx.canvas:open({
		title = TITLE,
		about = ABOUT,
		view = viewOf(),
		how = "beside",
		dir = "right",
		ratio = PANEL_SHARE,
		focus = false,
	})
	if not pane then
		cx:toast("error", "The watchers panel did not open", tostring(err))
		return
	end
	panels[pane] = true
	refresh(cx)
end

-- Runs a control verb, toasts its answer, then polls again so the panel shows the new state.
local function control(cx: any, verb: string, w: Watcher)
	busy[w.name] = true
	redraw(cx)
	cli({ verb, w.name }, function(result: any, later: any?)
		busy[w.name] = nil
		local c = later or cx
		local text = lastLine(if result.status == 0 then result.stdout else result.stderr)
		c:toast(if result.status == 0 then "success" else "error", text ~= "" and text or (verb .. " " .. w.name))
		refresh(c)
	end)
end

local function quote(s: string): string
	return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

local function openTerminal(cx: any, pane: number, command: string)
	local _, err = pcall(function()
		cx.layout:split(pane, "down", { cwd = HOME, command = command })
	end)
	if err then
		cx:toast("error", "Couldn't open a pane", tostring(err))
	end
end

tern.command({
	id = "panel",
	title = "Watchers: show the panel",
	keys = { "cmd+alt+w" },
	icon = "activity",
	run = showPanel,
})

tern.command({
	id = "refresh",
	title = "Watchers: refresh",
	icon = "repeat",
	run = function(cx: any)
		refresh(cx)
	end,
})

tern.command({
	id = "run",
	title = "Watchers: run one now",
	icon = "run",
	run = function(cx: any)
		local items = {}
		for _, w in watchers do
			table.insert(items, { label = w.title, detail = w.state, name = w.name })
		end
		cx:pick({ items = items, placeholder = "Watcher", icon = "activity", action = "run" }):next(function(item, _err, later)
			local w = item and byName(item.name)
			if w and later then
				control(later, "run", w)
			end
		end)
	end,
})

-- Widget bar: "2 ok · $1.84", warning tone when one is failed, capped or removed; click opens the panel.
tern.chrome.widget("status", {
	name = "Watchers",
	description = "Long-running watchers: how many are healthy, today's spend",
	icon = "activity",
	render = function(_pane: any): any
		if lastError then
			return { text = "watchers: error", tone = "error", title = lastError, command = "plugin." .. PLUGIN .. ".panel" }
		end
		if #watchers == 0 then
			return nil
		end
		local counts: { [string]: number } = {}
		local usd = 0
		local tone = "muted"
		local lines = {}
		for _, w in watchers do
			counts[w.state] = (counts[w.state] or 0) + 1
			usd += if w.spend then (w.spend :: Spend).usd else 0
			if BAD[w.state] then
				tone = "warn"
			elseif w.state == "running" and tone == "muted" then
				tone = "accent"
			end
			table.insert(lines, w.title .. ": " .. w.state .. (if w.spend then " · " .. money(w.spend) else ""))
		end
		local parts = {}
		for _, s in { "running", "ok", "failed", "capped", "paused", "removed" } do
			if counts[s] then
				table.insert(parts, counts[s] .. " " .. s)
			end
		end
		return {
			text = table.concat(parts, " · ") .. string.format(" · $%.2f", usd),
			tone = tone,
			title = table.concat(lines, "\n"),
			command = "plugin." .. PLUGIN .. ".panel",
		}
	end,
})

tern.on("canvas_action", function(ev: any, cx: any)
	if not panels[ev.pane] and ev.owner ~= PLUGIN then
		livePanels(cx)
	end
	if not panels[ev.pane] and ev.owner ~= PLUGIN then
		return false
	end
	if ev.act == "refresh" then
		refresh(cx)
		return true
	end
	local w = byName(ev.value or "")
	if not w then
		return true
	end
	if ev.act == "run" or ev.act == "pause" or ev.act == "resume" then
		control(cx, ev.act, w)
	elseif ev.act == "log" then
		openTerminal(cx, ev.pane, quote(BUN) .. " " .. quote(CLI) .. " logs " .. w.name .. " --lines 200 --follow")
	elseif ev.act == "session" and w.lastRun and w.lastRun.session then
		-- omp opens the saved session; nothing is sent until you type.
		openTerminal(cx, ev.pane, "omp --resume " .. quote(w.lastRun.session))
	end
	return true
end)

local function poll(cx: any?)
	refresh(cx)
	tern.timer(POLL_MS, poll)
end

-- Start from load, not window_start: after a plugin reload window_start does not run again, and the
-- old VM's timer is gone, so an open panel would keep showing stale data.
tern.timer(500, poll)
