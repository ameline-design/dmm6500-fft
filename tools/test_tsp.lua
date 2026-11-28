-- test_tsp.lua -- unit tests that run the REAL .tsp modules on the host.
--
-- The instrument is the only place the shipped code normally runs, and getting
-- there costs a power cycle (one build per power cycle), so everything that is
-- not genuinely device-dependent is tested here instead. This loads the actual
-- tsp/*.tsp sources -- not a re-implementation, which could drift from them --
-- against a mock of the instrument API.
--
-- The mock deliberately ERRORS when a deleted object is touched and keeps a
-- live-object census, which is what lets these tests prove the object-lifetime
-- invariant: nothing is ever created over a live handle, and a rebuild leaks
-- nothing (orphaned display objects survive until the next power cycle and are
-- what walk the firmware toward a panic).
--
-- Run from the repo root:  lua tools/test_tsp.lua
--
-- Host Lua is 5.4/5.5; the instrument is 5.0.2. The shims below supply the two
-- 5.0.2 library functions the modules use that newer Lua dropped. tools/lint_tsp.py
-- separately guards against 5.0.2 SYNTAX incompatibilities.

-- ---------- Lua 5.0.2 compatibility shims ----------
-- 5.0.2 has table.getn natively. No '#' fallback: '#' is rejected at PARSE
-- time by 5.0.2, so even a branch that never runs stops the file loading.
if table.getn == nil then error('this suite requires Lua 5.0.2 (table.getn)') end
math.log10  = math.log10  or function(x) return math.log(x, 10) end
math.mod    = math.mod    or math.fmod

-- ---------- test harness ----------
local pass, fail = 0, 0
local function check(name, cond, detail)
  if cond then
    pass = pass + 1
    print("  PASS  " .. name .. (detail and ("   " .. detail) or ""))
  else
    fail = fail + 1
    print("  FAIL  " .. name .. (detail and ("   " .. detail) or ""))
  end
end
local function near(a, b, tol) return a ~= nil and b ~= nil and math.abs(a - b) <= tol end

-- ---------- mock instrument ----------
local OBJ = {}        -- id -> {type=, parent=, alive=, text=, value=}
local nextid = 0
local function newobj(kind, parent)
  nextid = nextid + 1
  OBJ[nextid] = {type = kind, parent = parent, alive = true}
  return nextid
end
local function live(kind)
  local n = 0
  for _, o in pairs(OBJ) do
    if o.alive and (kind == nil or o.type == kind) then n = n + 1 end
  end
  return n
end
local function use(h, what)
  if h == nil then error(what .. " on a nil handle", 0) end
  local o = OBJ[h]
  if o == nil then error(what .. " on an unknown handle", 0) end
  if not o.alive then error(what .. " on a DELETED object (dangling handle)", 0) end
  return o
end

local BUFS = {}       -- buffer objects, so we can count live ones
-- `capacity` is the firmware's name for it; `cap` was the mock's own and is kept so the
-- existing checks still read. A mock that lacks a field the firmware has hides nothing
-- on the instrument and breaks only here, which is the wrong way round.
local function newbuf(cap)
  local b = {alive = true, cap = cap, capacity = cap, n = 0, readings = {},
             relativetimestamps = {}, extra = {}, seconds = {},
             fillmode = buffer.FILL_ONCE, startindex = 1, endindex = 0, wpos = 1}
  -- The firmware calls this column extravalues. The mock stored it as `extra` alone,
  -- which is a name the instrument does not have: reading b.extra over the socket is
  -- error -286. Both names are the SAME TABLE here, so a test or a probe written in the
  -- firmware's vocabulary works and neither name can drift from the other.
  b.extravalues = b.extra
  function b.clear()
    CLEAR_AT_WRITES, LOG10_AT_CLEAR = WRITES, LOG10S
    b.n = 0
    b.wpos, b.startindex, b.endindex = 1, 1, 0
    b.readings, b.relativetimestamps, b.extra, b.seconds = {}, {}, {}, {}
    b.extravalues = b.extra
  end
  BUFS[table.getn(BUFS) + 1] = b
  return b
end
local function livebufs()
  local n = 0
  for _, b in ipairs(BUFS) do if b.alive then n = n + 1 end end
  return n
end

display = {
  ROOT = 0, SCREEN_HOME = -1,
  OBJ_SCREEN = 'screen', OBJ_GRAPH = 'graph', OBJ_TEXT = 'text',
  OBJ_BUTTON = 'button', OBJ_TIMER = 'timer', OBJ_RECT = 'rect',
  OBJ_EDIT_NUMBER = 'editnum', OBJ_EDIT_OPTION = 'editopt',
  OBJ_IMAGE = 'image',
  EVENT_PRESS = 'press', EVENT_ENDAPP = 'endapp',
  EVENT_DRAG = 'drag', EVENT_CURSOR = 'cursor',
  -- A graph reports its own pan and zoom with this, confirmed on the instrument: about
  -- ten fires a drag, and our own pin fires it too, asynchronously.
  EVENT_SCALE = 'scale',
  -- Fonts, at the firmware's own values from its registration table. SMALL through HUGE
  -- are the documented four; FONT_1..FONT_10 continue the same enum and are in the table
  -- but not in the display API reference, so their sizes are a panel measurement.
  FONT_SMALL = 0, FONT_MEDIUM = 1, FONT_LARGE = 2, FONT_HUGE = 3,
  FONT_1 = 4, FONT_2 = 5, FONT_3 = 6, FONT_4 = 7, FONT_5 = 8,
  FONT_6 = 9, FONT_7 = 10, FONT_8 = 11, FONT_9 = 12, FONT_10 = 13,
  JUST_LEFT = 0, JUST_CENTER = 1, JUST_RIGHT = 2,
  NFORMAT_PREFIX = 1, TIMER_FOREVER = -1,
  -- The firmware's own values, read out of its registration table, because the app
  -- now chooses between them: a mock that called them all 0 could not tell an auto
  -- method from a fixed one.
  XSCALE_SMART = 0, XSCALE_LATEST = 1, XSCALE_GROUP = 2, XSCALE_ALL = 3,
  XSCALE_AUTOBIN = 4, XSCALE_SWIM = 5, XSCALE_SHARED = 6, XSCALE_OFF = 7,
  YSCALE_SMART = 0, YSCALE_PER_TRACE = 1, YSCALE_PER_TRACE_ONCE = 2,
  YSCALE_SWIM = 3, YSCALE_SHARED = 4, YSCALE_OFF = 5,
  AXIS_NORMAL = 0, AXIS_LOG = 1, STYLE_LINE = 0, STYLE_MARKER = 1, STYLE_BOTH = 2,
  TRACE_ACTIVE = 0, TRACE_ALL = 1, MARKER_LAST_TRACE = 0, MARKER_LAST_CUSTOM = 1,
  -- The firmware's own values, from its registration table. Numbers, not strings: a string
  -- cannot be compared with ELEMENT_EXTRA and makes a mixed-type mock.
  ELEMENT_DATA = 0, ELEMENT_TIME = 1, ELEMENT_EXTRA = 2, ELEMENT_SOURCE = 2,
  -- Object states. Only these two are modelled, because they are the two the
  -- app uses: STATE_DISABLE and STATE_READONLY are refused on a Graph with
  -- event 1717 on the real firmware, so modelling them would model a bug.
  STATE_ENABLE = 0, STATE_INVISIBLE = 3,
  active = nil, events = {},
}
function display.create(parent, kind, ...)
  local a = arg
  -- The firmware rejects a width outside 1..799 with "1130 Parameter width,
  -- expected value from 1 to 799" -- and returns nil rather than raising, so the
  -- object silently does not exist. Mirror the limit here so a geometry mistake
  -- fails on the host instead of on the instrument.
  if kind == display.OBJ_RECT or kind == display.OBJ_GRAPH then
    local w = a[3]
    if w ~= nil and (w < 1 or w > 799) then
      error('width ' .. tostring(w) .. ' outside the firmware limit 1..799', 0)
    end
  end
  local h = newobj(kind, parent)
  -- Which screen was on show at the moment of creation. The only evidence that
  -- separates a screen built behind the loading cover from one built in view: both
  -- look identical once finished.
  OBJ[h].born_on = display.active
  -- x and y, where the object has them: an OBJ_SCREEN's first argument is its title.
  if type(a[1]) == 'number' and type(a[2]) == 'number' then
    OBJ[h].x, OBJ[h].y = a[1], a[2]
  end
  -- OBJ_EDIT_NUMBER is (x, y, label, help, format, value, min, max, units), so the
  -- seeded value is a[6]. a[5] is the format constant, and reading that as the value
  -- made every field read back as 1 before any setvalue.
  if kind == display.OBJ_EDIT_NUMBER then OBJ[h].value = a[6] end
  -- The field's declared range, recorded so a test can ask whether a value the app wants
  -- to put IN the field is one the field would take. setvalue is not modelled as refusing
  -- an out-of-range value, because what the firmware does with one is unmeasured.
  if kind == display.OBJ_EDIT_NUMBER then OBJ[h].vmin, OBJ[h].vmax = a[7], a[8] end
  if kind == display.OBJ_EDIT_OPTION then OBJ[h].value = 1 end
  -- OBJ_TEXT is (x, y, text, colour, font, justify), so the font is a[5].
  if kind == display.OBJ_TEXT then OBJ[h].text = a[3] end
  -- And where it was put, so a gate about two fields sharing a row can ask the objects
  -- rather than re-reading the constants the app positioned them from.
  if kind == display.OBJ_TEXT then OBJ[h].x, OBJ[h].y = a[1], a[2] end
  if kind == display.OBJ_TEXT then OBJ[h].colour, OBJ[h].font = a[4], a[5] end
  if kind == display.OBJ_TEXT then OBJ[h].justify = a[6] end
  if kind == display.OBJ_EDIT_OPTION then OBJ[h].help = a[4] end
  -- OBJ_IMAGE is (x, y, image name), so a[3] is the loadimage name. Kept because a name
  -- the archive does not carry draws nothing and reports nothing: a blank button.
  if kind == display.OBJ_IMAGE then OBJ[h].image = a[3] end
  -- A button's label, which the firmware offers no way to read back -- so this field
  -- exists for this suite, to hold the icon buttons to a blank face.
  if kind == display.OBJ_BUTTON then OBJ[h].label = a[3] end
  -- Creating a screen makes it the active one. Modelled because it is the whole
  -- reason the cover has to be raised again after every screen create. The title is
  -- kept because the firmware truncates one over 31 characters with event 1707.
  if kind == display.OBJ_SCREEN then
    display.active = h
    OBJ[h].title = a[1]
  end
  return h
end
-- Objects parented to `scr` that were created while `scr` was the screen on show.
-- Timers are excluded because one draws nothing, so creating it in view cannot be
-- seen. The app does not need the exemption -- fftsa.start() arms under the cover --
-- but this suite re-arms three times further down to prove timers do not stack, and
-- those creates land on a visible screen.
function born_in_view(scr)
  local n = 0
  for _, o in pairs(OBJ) do
    if o.parent == scr and o.born_on == scr and o.type ~= display.OBJ_TIMER then
      n = n + 1
    end
  end
  return n
end
-- The mock's record for a handle: kind, parent, x, y, text, value, born_on.
function obj_at(h) return OBJ[h] end
function display.delete(h)
  local o = use(h, 'delete')
  o.alive = false
  for id, c in pairs(OBJ) do                    -- children die with the parent
    if c.parent == h and c.alive then OBJ[id].alive = false end
  end
end
function display.changescreen(h)
  if h ~= display.SCREEN_HOME then use(h, 'changescreen') end
  display.active = h
end
function display.settext(h, txt)
  local o = use(h, 'settext')
  o.text = txt
  o.sets = (o.sets or 0) + 1     -- counted so tests can assert per-frame traffic
end
-- The hide/show the per-frame refill brackets itself with. `hidden` is what the
-- tests read; `hides` counts the transitions so per-frame traffic can be
-- asserted rather than assumed.
function display.setstate(h, st)
  local o = use(h, 'setstate')
  if st == display.STATE_INVISIBLE then
    o.hidden = true
    o.hides = (o.hides or 0) + 1
  elseif st == display.STATE_ENABLE then
    o.hidden = false
  else
    error('state ' .. tostring(st) .. ' is refused on this object type (1717)', 0)
  end
end
-- The per-frame yield. Counted rather than ignored: it is the only thing in the
-- frame that lets the display task paint, so a test must be able to see it.
DELAYED, DELAYS = 0, 0
function delay(s)
  DELAYED = DELAYED + (s or 0)
  DELAYS = DELAYS + 1
end

function display.setvalue(h, v)  use(h, 'setvalue').value = v end
function display.getvalue(h)     return use(h, 'getvalue').value end
function display.setevent(h, ev, cmd)
  use(h, 'setevent')
  display.events[h] = display.events[h] or {}
  -- A command string registers a handler; the boolean form turns the event on or off for
  -- display.waitevent(). Either way 0 means off, and off is what takes the object's event
  -- generation back down -- which is what the scale read-back's validity depends on.
  if cmd == 0 or cmd == '' then
    display.events[h][ev] = nil
  else
    display.events[h][ev] = cmd
  end
end
display.graph = {}
-- `traces` is the live trace count; `adds` and `removes` count the CALLS. The
-- distinction matters: a removeall+add pair leaves the count at 1, exactly as
-- never touching it does, so only the call counters can see a per-frame
-- detach and re-attach.
function display.graph.add(g, ...)
  use(g, 'graph.add')
  OBJ[g].adds = (OBJ[g].adds or 0) + 1
  -- Firmware binds nothing for an empty buffer, even if later frames fill it.
  if arg[1].n == 0 then return end
  -- buffer is the FIRST trace bound, which is the spectrum; buffers is every trace in
  -- the order they were added, so a second one can be asserted without changing what
  -- OBJ[g].buffer means to the checks that came before markers existed.
  if OBJ[g].buffer == nil then OBJ[g].buffer = arg[1] end
  if OBJ[g].buffers == nil then OBJ[g].buffers = {} end
  OBJ[g].buffers[table.getn(OBJ[g].buffers) + 1] = arg[1]
  -- Which element each axis is bound to. ELEMENT_TIME makes it the firmware's time plot,
  -- labelled in seconds with a suffix that cannot be switched off; ELEMENT_EXTRA makes it
  -- the numeric x-y plot, which the firmware labels in the data's own units.
  OBJ[g].yelem, OBJ[g].xelem = arg[2], arg[4]
  OBJ[g].traces = (OBJ[g].traces or 0) + 1
end
-- select() names a BUFFER, not a trace index, and the marker calls apply to whichever
-- trace is selected -- so the mock records the selection and attributes each marker size
-- to the buffer that was active when it was set.
function display.graph.select(g, b, ...)
  use(g, 'graph.select')
  OBJ[g].selected = b
  OBJ[g].selects = (OBJ[g].selects or 0) + 1
end
function display.graph.markersize(g, size, ...)
  use(g, 'graph.markersize')
  if OBJ[g].marksize == nil then OBJ[g].marksize = {} end
  OBJ[g].marksize[OBJ[g].selected] = size
  OBJ[g].marksizelast = size
end
function display.graph.markerlastcolor(g, kind, ...)
  use(g, 'graph.markerlastcolor')
  OBJ[g].marklastcolor = kind
end
function display.graph.removeall(g)
  use(g, 'graph.removeall')
  OBJ[g].buffer, OBJ[g].buffers = nil, nil
  OBJ[g].selected, OBJ[g].xpin, OBJ[g].ypin = nil, nil, nil
  OBJ[g].scaletrace_mode = nil          -- a fresh graph is back to TRACE_ACTIVE
  OBJ[g].traces = 0
  OBJ[g].removes = (OBJ[g].removes or 0) + 1
end
function display.graph.drawstyle(g, s)
  use(g, 'graph.drawstyle')
  OBJ[g].drawstyle = s
  OBJ[g].drawstyles = (OBJ[g].drawstyles or 0) + 1
end
-- PER SELECTED TRACE, which is what the API reference says of both axes: "positions
-- apply to selected trace only for multitrace". Modelled, because a graph-wide model is
-- kinder than the firmware and let a second trace go unpinned and invisible.
-- WHICH TRACES A SCALE CALL REACHES. A custom graph starts at TRACE_ACTIVE, where the
-- positions "apply to selected trace only for multitrace"; scaletrace(TRACE_ALL) syncs
-- them, and from then on a scale call lands on every bound trace. Modelled because a
-- graph-wide model is kinder than the firmware and let a second trace go unpinned.
local function pin_targets(g)
  if OBJ[g].scaletrace_mode == display.TRACE_ALL and OBJ[g].buffers ~= nil then
    return OBJ[g].buffers
  end
  return {OBJ[g].selected or OBJ[g].buffer}
end
-- A scale read-back answers only on an object with event generation enabled, so the
-- mock hands back nil until something has called display.setevent on the graph.
local function readback(g, lo, hi)
  local ev = display.events[g]
  if ev == nil then return nil, nil end
  local k
  for k in pairs(ev) do return lo, hi end        -- any live registration will do
  return nil, nil
end
function display.graph.scaley(g, ...)
  use(g, 'graph.scaley')
  local a = arg
  if OBJ[g].ypin == nil then OBJ[g].ypin = {} end
  if a[3] ~= nil then
    local t = pin_targets(g)
    local i
    for i = 1, table.getn(t) do OBJ[g].ypin[t[i]] = {a[3], a[4]} end
    OBJ[g].ymin, OBJ[g].ymax = a[3], a[4]
    OBJ[g].ypins = (OBJ[g].ypins or 0) + 1  -- counted, like the x pin
  else
    OBJ[g].yreads = (OBJ[g].yreads or 0) + 1
  end
  -- With no limits this is a read, and it answers ONLY when the object has event
  -- generation enabled: "return values are only valid when the objects event generation
  -- is set to ALL and the only argument passed in is the id", and non-button objects
  -- have none by default. Modelled, because an unconditional read-back here let a view
  -- lock that never pinned anything pass the whole suite and then do nothing on the
  -- glass. On the instrument it answered nil with no event posted.
  --
  --
  -- Reads are COUNTED, in the branch above: the fire-count gate exists to skip even the
  -- reads on a tick nobody touched, and without a counter that gate cannot be told from
  -- its absence.
  return readback(g, OBJ[g].ymin, OBJ[g].ymax)
end
-- The COLOUR is recorded, not just the call: a banner that goes up in the wrong colour is
-- invisible to a mock that only counts setcolor, and the colour is the whole point of the
-- over-range line.
function display.setcolor(h, c, ...)
  use(h, 'setcolor')
  OBJ[h].color = c
  OBJ[h].colors = (OBJ[h].colors or 0) + 1
end
function display.setfill(h, ...)        use(h, 'setfill'); OBJ[h].fills = (OBJ[h].fills or 0) + 1 end
-- Records the pinned range so tests can assert the axis is not auto-ranging, and
-- returns it when called with the id alone, like the real readback.
function display.graph.scalex(g, ...)
  use(g, 'graph.scalex')
  local a = arg
  OBJ[g].xmethod = a[1]                    -- which scale method was asked for
  if OBJ[g].xpin == nil then OBJ[g].xpin = {} end
  if a[3] ~= nil then
    OBJ[g].xmin, OBJ[g].xmax = a[3], a[4]
    -- Per selected trace, like scaley, and per ALL of them after scaletrace(TRACE_ALL).
    local t = pin_targets(g)
    local i
    for i = 1, table.getn(t) do OBJ[g].xpin[t[i]] = {a[3], a[4]} end
    OBJ[g].pins = (OBJ[g].pins or 0) + 1   -- counted: re-pinning flickers the axis
    -- Where in the frame the pin landed, as the buffer-write count at that moment: a pin
    -- between the clear and the last write repaints a half-filled trace.
    OBJ[g].pin_at_writes = WRITES
  else
    OBJ[g].xreads = (OBJ[g].xreads or 0) + 1   -- see scaley: the gate skips the reads too
  end
  return readback(g, OBJ[g].xmin, OBJ[g].xmax)
end
-- scaletrace is counted, not acted on: what the firmware does with it is the open
-- question the instrument has to answer. select() is modelled above, where the marker
-- calls that depend on it are -- defined once, because a second definition of a mock
-- function silently wins and takes its witnesses with it.
function display.graph.scaletrace(g, mode)
  use(g, 'graph.scaletrace')
  OBJ[g].scaletraces = (OBJ[g].scaletraces or 0) + 1
  OBJ[g].scaletrace_mode = mode
end

buffer = {
  STYLE_WRITABLE_FULL = 'wf', STYLE_STANDARD = 'std',
  UNIT_VOLT = 'V', UNIT_HERTZ = 'Hz', DIGITS_4_5 = 45, DIGITS_6_5 = 65,
  -- The firmware's values, read off its registration table. UNIT_DECIBEL is 4 and is
  -- NOT used: it panics the instrument during build. A custom unit is the safe route to
  -- a dB suffix.
  UNIT_DECIBEL = 4, UNIT_CUSTOM1 = 14, UNIT_DBM = 20, UNIT_NONE = 23,
  FILL_ONCE = 0, FILL_CONTINUOUS = 1,
  write = {},
}
-- buffer.getstats(buf) returns the statistics the firmware keeps current as readings land.
-- Modelled on the documented table, including the part the app guards against: "if n equals
-- zero (0), all other values are nil", so an empty buffer answers a table with n and nothing
-- else rather than a table of zeros. Counted, because the app's claim is that it asks once a
-- frame and never walks the record itself -- a test can only check that by counting calls.
GETSTATS_CALLS = 0
function buffer.getstats(b)
  GETSTATS_CALLS = GETSTATS_CALLS + 1
  local n = b.n or 0
  if n == 0 then return {n = 0} end
  local lo, hi, sum, i = nil, nil, 0, nil
  for i = 1, n do
    local v = b.readings[i]
    if v ~= nil then
      if lo == nil or v < lo then lo = v end
      if hi == nil or v > hi then hi = v end
      sum = sum + v
    end
  end
  return {n = n, mean = sum / n,
          min = {reading = lo, timestamp = 0},
          max = {reading = hi, timestamp = 0}}
end
-- buffer.unit(unit, label) names a custom unit. The firmware uses only the first TWO
-- characters and posts 4933, "Reading buffer custom unit truncated to two characters",
-- when handed more -- so the mock stores what the instrument would keep, not what it was
-- given. A harness that stored the whole string would let a three-character label look
-- fine here and arrive truncated on the glass.
CUSTOM_UNITS, CUSTOM_TRUNCATED = {}, 0
function buffer.unit(u, label)
  local t = tostring(label)
  if string.len(t) > 2 then
    t = string.sub(t, 1, 2)
    CUSTOM_TRUNCATED = CUSTOM_TRUNCATED + 1
  end
  CUSTOM_UNITS[u] = t
end
-- REFUSES AN UNDERSIZED BUFFER, like the firmware: "capacity must be between 10 and
-- 5311488 readings", event 4920, and make() then RETURNS NIL rather than raising. A mock
-- that accepted any capacity is how a 6-reading marker buffer reached the instrument,
-- where it was refused and every call on the nil handle took a 1138.
BUF_MIN, BUF_MAX = 10, 5311488
REFUSED_BUF_MAKES = 0
function buffer.make(cap, style)
  if cap == nil or cap < BUF_MIN or cap > BUF_MAX then
    REFUSED_BUF_MAKES = REFUSED_BUF_MAKES + 1
    return nil
  end
  return newbuf(cap)
end
-- REFUSES BY POSTING, like the firmware, rather than raising: a raising mock would have
-- the suite testing a failure mode the instrument does not have. The refusals are counted
-- instead, and a refused delete leaves the buffer ALIVE -- which is what made 61 live
-- buffers on the instrument when a bound one was remade without detaching first.
REFUSED_BUF_DELETES, REFUSED_OBJ_DELETES = 0, 0
function buffer.delete(b)
  if type(b) ~= 'table' or not b.alive then
    REFUSED_BUF_DELETES = REFUSED_BUF_DELETES + 1
    return
  end
  -- The default buffers cannot be deleted: "only user-defined buffers can be deleted".
  if b == defbuffer1 or b == defbuffer2 then
    REFUSED_BUF_DELETES = REFUSED_BUF_DELETES + 1
    return
  end
  for _, o in pairs(OBJ) do
    if o.alive and o.buffer == b then
      REFUSED_BUF_DELETES = REFUSED_BUF_DELETES + 1
      return
    end
  end
  b.alive = false
end
function buffer.write.format(b, ...)
  if not b.alive then error('format on dead buffer', 0) end
  b.yunit, b.xunit = arg[1], arg[3]
end
-- Fractional times the firmware would refuse. It posts event 1131 -- a MODAL
-- DIALOG, once per call -- and RETURNS, so this counts rather than raises, which is
-- what the real call does. A frame writes 255 points, so a dialog per point makes
-- the app impossible to exit; that is why this is counted and asserted.
BADFRAC = 0
-- The firmware's stated limit, and the mock refuses above it.
FRAC_MAX = 0.9999999
-- "Data must be added in chronological order" -- buffer.write.reading, Details.
-- Counted rather than raised, since what the real call does with an out-of-order
-- timestamp is not known. Comparing each write against the one before it is the only way
-- a non-monotonic sequence shows up at all.
NONMONO = 0
NONMONODUMP = true
-- WRITES counts every point written anywhere; CLEAR_AT_WRITES is the value it had when
-- a buffer was last cleared. Together they say what happened INSIDE the window where the
-- trace buffer is empty: the refill stages every value into preallocated arrays first,
-- so the only thing between the clear and a full buffer should be writes.
WRITES, CLEAR_AT_WRITES = 0, 0
-- LOG10S counts the per-point dB conversions, LOG10_AT_CLEAR its value at the last
-- clear. These are what tell a STAGED refill from an interleaved one: counting writes
-- cannot, because an interleaved refill also writes only after the clear -- it just does
-- the arithmetic for each point in between.
LOG10S, LOG10_AT_CLEAR = 0, 0
local REAL_LOG10 = math.log10
function math.log10(x)
  LOG10S = LOG10S + 1
  return REAL_LOG10(x)
end
function buffer.write.reading(b, val, extra, secs, frac)
  if not b.alive then error('write to a DELETED buffer', 0) end
  WRITES = WRITES + 1
  if frac == nil or frac < 0 or frac > FRAC_MAX then BADFRAC = BADFRAC + 1 end
  local i = b.wpos or (b.n + 1)
  if b.fillmode == buffer.FILL_CONTINUOUS then
    -- Wraps with no event posted; n pins at capacity.
    -- Only within a logical run. Slot 1 against slot capacity is the ring's wrap seam,
    -- and after exactly capacity writes startindex is back at 1, so the firmware reads
    -- 1..capacity in order and that seam is not a discontinuity it ever sees.
    local t = secs + frac
    if i > 1 and b.seconds[i - 1] ~= nil and t <= b.seconds[i - 1] then
      NONMONO = NONMONO + 1
      if NONMONODUMP then
        print(string.format('   NONMONO at slot %d: prev %.9f this %.9f (secs %.9f'
                            .. ' frac %.9f) extra %.4f', i, b.seconds[i - 1], t,
                            secs, frac, extra))
      end
    end
    b.readings[i], b.extra[i], b.seconds[i] = val, extra, t
    b.wpos = i + 1
    if b.wpos > b.capacity then b.wpos = 1 end
    if b.n < b.capacity then b.n = b.n + 1 end
    b.startindex = b.wpos
    if b.n < b.capacity then b.startindex = 1 end
    b.endindex = b.n
    return
  end
  if b.n >= b.capacity then
    -- FILL_ONCE past the end is event 4915, not a wrap.
    error('buffer full: 4915', 0)
  end
  b.n = b.n + 1
  b.readings[b.n] = val
  b.extra[b.n] = extra
  local t = secs + frac
  if b.n > 1 and t <= b.seconds[b.n - 1] then NONMONO = NONMONO + 1 end
  b.seconds[b.n] = t
  b.wpos = b.n + 1
  b.endindex = b.n
end

-- The instrument's own name, which is what picks the dB axis floor. A DMM6500 by default,
-- that being the machine this app is developed against; the floor checks substitute a
-- DMM7510 and put it back. The documented value of the attribute is the bare model number.
localnode = {model = 'DMM6500'}

-- Signal source for the mocked digitizer: a 12.5 kHz tone on a 2.5 V pedestal.
local SIG = {f = 12500, amp = 1.0, dc = 2.5, short = false, over = false}

-- BOTH DEFAULT BUFFERS EXIST HERE, and neither did before. The app's teardown reads one
-- sample into defbuffer1 to make it the panel's current buffer again, and with that nil the
-- gate checking it compared `b == defbuffer1` with nil on both sides -- it passed for the
-- wrong reason and could not have told the read from no read at all. Capacity is the
-- instrument's default for each, and buffer.delete refuses them the way the firmware does.
defbuffer1, defbuffer2 = newbuf(100000), newbuf(100000)

-- The terminal selection is a front-panel button, so the mock carries it as state the
-- tests can move under the app, which is what the panel does.
dmm = {FUNC_DIGITIZE_VOLTAGE = 'digv', FUNC_DIGITIZE_CURRENT = 'digi',
       FUNC_DC_VOLTAGE = 'dcv', FUNC_NONE = 'none',
       TERMINALS_FRONT = 'front', TERMINALS_REAR = 'rear'}
dmm.terminals = dmm.TERMINALS_FRONT

-- MEASURE AND DIGITIZE ARE MUTUALLY EXCLUSIVE, and the firmware POSTS rather than raising
-- when that is ignored. Setting the function of one side sets the other's to None, the idle
-- side reads FUNC_NONE, and then:
--
--   2800  The <attr> attribute is not available for the <func> function
--   2801  DMM cannot measure when <side> function is set to None
--
-- Modelled because a pcall is no defence against a posted event, so a mock that raised would
-- have the suite testing a failure the instrument does not have. Without the function state in
-- this table a teardown can post both of these on the operator's panel with every case green.
-- DMM_EVENTS is what a gate asserts on.
DMM_EVENTS = {}
local DIG, MEAS = {}, {}

local function dmm_post(code, text)
  DMM_EVENTS[table.getn(DMM_EVENTS) + 1] = {code = code, text = text}
end

local function dmm_side(own, other)
  return setmetatable({}, {
    __index = function(_, k) return own[k] end,
    __newindex = function(_, k, v)
      if k == 'func' then
        own.func = v
        if v ~= dmm.FUNC_NONE then other.func = dmm.FUNC_NONE end
        return
      end
      -- read is the mock's own hook point and the tests replace it; every other key is an
      -- instrument attribute, and writing one needs this side's function live.
      if k ~= 'read' and own.func == dmm.FUNC_NONE then
        dmm_post(2800, 'The ' .. tostring(k) .. ' attribute is not available for the '
                       .. tostring(other.func) .. ' function')
        return
      end
      own[k] = v
    end})
end

dmm.digitize, dmm.measure = dmm_side(DIG, MEAS), dmm_side(MEAS, DIG)
-- A CONFIGURED instrument, which is what nearly every case is about. The cold state a power
-- cycle leaves is measure DC voltage with the digitizer idle; the cases that care set that
-- through dmm.measure.func and put this back.
DIG.func, MEAS.func = dmm.FUNC_DIGITIZE_VOLTAGE, dmm.FUNC_NONE

function dmm.digitize.read(b)
  if DIG.func == dmm.FUNC_NONE then
    dmm_post(2801, 'DMM cannot measure when digitize function is set to None')
    return nil
  end
  local count = dmm.digitize.count or 512
  local fs    = dmm.digitize.samplerate or 100000
  if SIG.short then count = math.floor(count / 2) end     -- simulate a partial read
  b.clear()
  for i = 1, count do
    b.n = i
    b.readings[i] = SIG.dc + SIG.amp * math.sin(2 * math.pi * SIG.f * (i - 1) / fs)
    b.relativetimestamps[i] = (i - 1) / fs
  end
  -- SIG.over clips the peaks the way the instrument does: a signal a little past the range is
  -- in range for most of each cycle, and the firmware substitutes 9.9e+37 only where it is
  -- not -- "the front panel displays Overflow and the remote interface returns 9.9e+37".
  -- A handful among the record, not the whole of it, which is what makes the spectrum an
  -- impulse rather than obviously broken.
  if SIG.over and count >= 8 then
    local k
    for k = 1, 5 do b.readings[k * 3] = 9.9e37 end
  end
  return b.readings[1]
end

-- One reading, which is all the measure side is ever asked for here: the teardown's fallback
-- branch, for an exit after the panel has been moved off the digitizer.
function dmm.measure.read(b)
  if MEAS.func == dmm.FUNC_NONE then
    dmm_post(2801, 'DMM cannot measure when measure function is set to None')
    return nil
  end
  b.clear()
  b.n = 1
  b.readings[1] = SIG.dc
  b.relativetimestamps[1] = 0
  return b.readings[1]
end

-- An autoexec can leave a trigger model running, and a running model owns the digitizer, so
-- the app aborts before it configures. Measured on 1.7.17a: abort on an empty model posts
-- nothing, so the app calls it unconditionally and the mock counts it rather than refusing.
TRIG_ABORTS = 0
trigger = {STATE_EMPTY = 'empty', STATE_RUNNING = 'running', STATE_IDLE = 'idle',
           model = {}}
trigger.model.st = trigger.STATE_EMPTY
function trigger.model.abort()
  TRIG_ABORTS = TRIG_ABORTS + 1
  trigger.model.st = trigger.STATE_EMPTY
end
function trigger.model.state() return trigger.model.st end

function collectgarbage() end   -- no-op; the real one is fine, this keeps it quiet

-- ---------- load the REAL modules ----------
-- fft_interp.tsp is NOT in the archive: package_tspa.py leaves it out, because the compiled
-- image is the only implementation that ships. Loaded here so the frame gates drive a real
-- spectrum rather than a stub -- it is the reference implementation and the oracle.
for _, m in ipairs({'tsp/fft_core.tsp', 'tsp/fft_interp.tsp', 'tsp/spectrum_ui.tsp',
                   'tsp/spectrum_graph.tsp', 'tsp/dsp_lua.tsp',
                   'tsp/spectrum_app.tsp'}) do
  local chunk, err = loadfile(m)
  if chunk == nil then print('LOAD FAILED ' .. m .. ': ' .. tostring(err)); os.exit(1) end
  chunk()
end

-- One frame's reduce into the trace buffer, through the primitive that owns it now.
-- fftsa.fft_power is stubbed for the call so bins a test has put in fftsa.fft_pwr survive
-- the pipeline; everything either side of it is the shipped path.
function refill()
  local savepow = fftsa.fft_power
  fftsa.fft_power = function() end
  local ok, err = pcall(function() dsp.spectrum(fftsa.cap, fftsa.sg_buf, nil) end)
  fftsa.fft_power = savepow
  return ok, err
end

print('module load')
check('all four modules load and define fftsa', type(fftsa) == 'table')
local globals = 0
for k, v in pairs(_G) do
  if (type(v) == 'function' or string.find(k, '^sg_') or string.find(k, '^fft_') or string.find(k, '^opt'))
     and string.find(k, '^[a-z]') and k ~= 'fftsa' and _G[k] ~= nil then
    -- only count names the modules could plausibly have leaked
    if string.find(k, '^sg_') or string.find(k, '^fft_') or string.find(k, '^opt') or string.find(k, '^app_') then
      globals = globals + 1
      print('      leaked global: ' .. k)
    end
  end
end
check('the modules leak no app globals besides fftsa', globals == 0)

-- ---------- FFT core ----------
print('\nfft_core (real code)')
local N = 512
fftsa.fft_init(N)
check('coherent gain is the exact window mean', near(fftsa.fft_cg, (N - 1) / (2 * N), 1e-12),
      string.format('cg=%.9f', fftsa.fft_cg))
local cap = buffer.make(N * 4, buffer.STYLE_STANDARD)
dmm.digitize.count, dmm.digitize.samplerate = N, 100000
dmm.digitize.read(cap)
fftsa.fft_load(cap)
fftsa.fft_run()
local nb = fftsa.fft_power()
local binhz = 100000 / N
check('power returns N/2 bins', nb == N / 2, 'nb=' .. tostring(nb))
local bestk, bestv = 0, -1
for k = 1, nb do if fftsa.fft_pwr[k] > bestv then bestk, bestv = k, fftsa.fft_pwr[k] end end
check('peak in the right bin', near((bestk - 1) * binhz, SIG.f, binhz),
      string.format('bin %d = %.0f Hz', bestk, (bestk - 1) * binhz))
local bestamp = math.sqrt(bestv)
check('amplitude within 0.5%', near(bestamp, SIG.amp, 0.005),
      string.format('%.6f V (%.3f%% error)', bestamp,
                    math.abs(bestamp - SIG.amp) * 100))
check('DC pedestal removed', fftsa.fft_pwr[1] < bestv * 1e-6,
      string.format('dc bin %.3e with 2.5 V offset', fftsa.fft_pwr[1]))

-- ---------- find_peaks ----------
print('\nfind_peaks (real code)')
local bi, bv = fftsa.find_peaks(nb, 6)
check('strongest peak is the tone', bi[1] == bestk)
local sorted = true
for p = 1, 5 do if bv[p] < bv[p + 1] then sorted = false end end
check('sorted strongest first', sorted)
-- Index 1 is DC and the fftsa.fft_kdc indices above it are the mean removal's own
-- error, so the first reportable index is fft_kdc + 2. Both halves are asserted:
-- the bin past the region is reported and the region itself never is.
local kdc = fftsa.fft_kdc
check('Hann puts one bin above DC inside the region', kdc == 1,
      'fft_kdc=' .. tostring(kdc))
fftsa.fft_pwr = {}
for k = 1, nb do fftsa.fft_pwr[k] = 1e-12 end
fftsa.fft_pwr[kdc + 2] = 0.25
local b2 = fftsa.find_peaks(nb, 6)
check('the first bin past the DC region is reportable', b2[1] == kdc + 2,
      'bi[1]=' .. tostring(b2[1]) .. ', want ' .. (kdc + 2))
fftsa.fft_pwr[kdc + 2] = 1e-12
fftsa.fft_pwr[2] = 1.0            -- a full-scale peak, inside the region
local bdc = fftsa.find_peaks(nb, 6)
check('a peak inside the DC region is refused however tall it stands', bdc[1] == 0,
      'bi[1]=' .. tostring(bdc[1]))
-- windowing keeps an out-of-window tone out of the table
for k = 1, nb do fftsa.fft_pwr[k] = 1e-12 end
fftsa.fft_pwr[62] = 0.04      -- ~12 kHz, inside 8-16 kHz
fftsa.fft_pwr[205] = 1.0     -- ~40 kHz, outside
local wi = fftsa.find_peaks(nb, 6, 41, 82)
check('windowed search ignores the off-screen tone', wi[1] == 62, 'bi[1]=' .. tostring(wi[1]))
local outside = false
for p = 1, 6 do if wi[p] ~= 0 and (wi[p] < 41 or wi[p] > 82) then outside = true end end
check('no reported peak outside the window', not outside)
check('nil-sparse power bins do not raise', (function()
  fftsa.fft_pwr = {}
  fftsa.fft_pwr[5] = 0.01                    -- everything else nil
  local ok = pcall(function() fftsa.find_peaks(nb, 6) end)
  return ok
end)())

-- ---------- sub-bin peak interpolation ----------
-- Reproduces the hardware measurement exactly: a 12.000 kHz 1.000 V tone at
-- 100 kS/s and N=512, where the bin grid (195.3 Hz) puts the tone 0.44 bins
-- above bin 62 -- the worst case for a single-bin read.
print('\npeak_interp (real code)')
SIG.f, SIG.amp = 12000, 1.0
dmm.digitize.read(cap)
fftsa.fft_load(cap)
fftsa.fft_run()
local nbi = fftsa.fft_power()
local pk, pv = 0, -1
for k = 1, nbi do if fftsa.fft_pwr[k] > pv then pk, pv = k, fftsa.fft_pwr[k] end end
local dk, iv = fftsa.peak_interp(pk, nbi)
local fi = (pk - 1 + dk) * binhz
-- pv is POWER, so the amplitude comparison has to take the root. Left as pv it
-- still passed, by luck: 0.777 is far enough from 1.0 either way. The bound is
-- a voltage bound, so compare a voltage with it.
local pvamp = math.sqrt(pv)
check('the raw peak bin really is off (so this test has teeth)',
      math.abs((pk - 1) * binhz - 12000) > 50 and math.abs(pvamp - 1.0) > 0.05,
      string.format('raw %.1f Hz / %.5f V', (pk - 1) * binhz, pvamp))
check('interpolated frequency within 1 Hz of 12 kHz', near(fi, 12000, 1.0),
      string.format('%.2f Hz (d=%.5f)', fi, dk))
check('interpolated amplitude within 0.5% of 1 V', near(iv, 1.0, 0.005),
      string.format('%.5f V', iv))
check('the offset stays inside half a bin', dk >= -0.5 and dk <= 0.5, 'd=' .. dk)
check('spectrum-edge bins fall back instead of indexing off the end', (function()
  local a, b = fftsa.peak_interp(1, nbi)
  local c, e = fftsa.peak_interp(nbi, nbi)
  return a == 0 and b == nil and c == 0 and e == nil
end)())
check('a sparse spectrum falls back', (function()
  local save = fftsa.fft_pwr
  fftsa.fft_pwr = {}
  fftsa.fft_pwr[5] = 0.01
  local a, b = fftsa.peak_interp(5, nbi)
  fftsa.fft_pwr = save
  return a == 0 and b == nil
end)())
-- An on-bin tone must come back unchanged, not nudged by the correction.
SIG.f = 25 * binhz
dmm.digitize.read(cap)
fftsa.fft_load(cap)
fftsa.fft_run()
fftsa.fft_power()
local dk0, iv0 = fftsa.peak_interp(26, nbi)
check('an on-bin tone is left alone', math.abs(dk0) < 0.01 and near(iv0, 1.0, 0.005),
      string.format('d=%.5f v=%.5f', dk0, iv0))

-- ---------- selectable windows ----------
-- The operator's requirement is that the peak reading is accurate for EVERY window,
-- so every window and every beta is swept here rather than Hann alone. Both halves
-- are checked against the truth: the tone's frequency and its amplitude are known
-- because the tone is synthesised, so neither is compared with the other.
print('\nwindows: peak frequency and amplitude, every window (real code)')
local WN = 512
-- Offsets at j/83 of a bin, coprime with the 40-node interpolation grid. On the
-- nodes every window reads zero error, which measures the grid rather than the code.
-- Routed through fftsa.find_peaks, the way a frame reaches peak_interp, NOT through
-- a local argmax: an argmax always lands on the tone, so it cannot see a tone that
-- is present in the spectrum and absent from the table. `misses` counts that.
--
-- `fb` counts offsets where peak_interp declined and the raw bin was used, which is
-- what fftsa.sg_show_peaks() does, so the error columns describe the number the
-- operator reads rather than the number peak_interp returned.
local function win_sweep(centre, from_j)
  local wf, wa, misses, fb = 0, 0, 0, 0
  if from_j == nil then from_j = -41 end
  for j = from_j, 41 do
    local d  = j / 83
    local bn = centre + d
    local xs = {}
    for i = 1, WN do xs[i] = math.cos(2 * math.pi * bn * (i - 1) / WN + 0.3) end
    fftsa.fft_load({readings = xs, n = WN})
    fftsa.fft_run()
    fftsa.fft_power()
    local bi_ = fftsa.find_peaks(fftsa.fft_m, 6, 2, fftsa.fft_m)
    local bk = bi_[1]
    -- The strongest peak must BE the tone, within a bin of where it was put.
    if bk == nil or bk < 1 or math.abs((bk - 1) - bn) > 1.5 then
      misses = misses + 1
    else
      local dd, vv = fftsa.peak_interp(bk, fftsa.fft_m)
      if vv == nil then
        fb = fb + 1
        dd, vv = 0, math.sqrt(fftsa.fft_pwr[bk])
      end
      local ef = math.abs((bk - 1 + dd) - bn)
      local ea = math.abs(20 * math.log10(vv))     -- amplitude is 1.0, so dB vs 0
      if ef > wf then wf = ef end
      if ea > wa then wa = ea end
    end
  end
  return wf, wa, misses, fb
end
-- Rows of the table reported inside the DC region with the tone placed there. The
-- whole region must stay empty: those bins carry fft_load's own error, so a number
-- printed from them is wrong by up to 11.6 dB and moves with the capture phase.
local function dc_reported(centre)
  local n = 0
  for j = -41, 41 do
    local bn = centre + j / 83
    local xs = {}
    for i = 1, WN do xs[i] = math.cos(2 * math.pi * bn * (i - 1) / WN + 0.3) end
    fftsa.fft_load({readings = xs, n = WN})
    fftsa.fft_run()
    fftsa.fft_power()
    local bi_ = fftsa.find_peaks(fftsa.fft_m, 6, 2, fftsa.fft_m)
    for p = 1, 6 do
      if bi_[p] ~= nil and bi_[p] > 0 and bi_[p] <= fftsa.fft_kdc + 1 then
        n = n + 1
      end
    end
  end
  return n
end
-- Rows the table shows for a tone BELOW the lowest reportable bin. Such a tone
-- leaks into that bin and makes it a local maximum, and it was then reported a
-- whole bin and 16 dB out under Blackman and Kaiser b=9. find_peaks refuses it on
-- the estimate, so nothing may come back at all.
local function dc_leak()
  local n = 0
  local bn = 0.3
  while bn <= 0.99 + 1e-9 do
    for p = 0, 3 do
      local xs = {}
      for i = 1, WN do
        xs[i] = math.cos(2 * math.pi * bn * (i - 1) / WN + p * math.pi / 4)
      end
      fftsa.fft_load({readings = xs, n = WN})
      fftsa.fft_run()
      fftsa.fft_power()
      local bi_ = fftsa.find_peaks(fftsa.fft_m, 6, 2, fftsa.fft_m)
      -- Rows at the mask edge only. The other five legitimately carry whatever
      -- noise-level maxima exist further up the spectrum.
      for s = 1, 6 do
        if bi_[s] ~= nil and bi_[s] > 0 and bi_[s] <= 2 + fftsa.fft_kdc then
          n = n + 1
        end
      end
    end
    bn = bn + 0.01
  end
  return n
end
-- Worst level anywhere in the DC region with the only tone far away and off a bin
-- centre. This is why fft_load weights the mean: the arithmetic mean leaves the
-- window's own DC response behind as a line at bin 1 following G(k), 100 dB above
-- the floor the low-sidelobe windows are chosen for.
--
-- Eight phases, not one. The residue is A*G_rect(b)*cos(phase) about the window
-- centre, and at phase 0.3 alone the arithmetic mean reads -60 dBc here and passed.
local function dc_spur(centre)
  local worst = 0
  for p = 0, 7 do
    local ph = p * math.pi / 8
    local xs = {}
    for i = 1, WN do xs[i] = math.cos(2 * math.pi * centre * (i - 1) / WN + ph) end
    fftsa.fft_load({readings = xs, n = WN})
    fftsa.fft_run()
    fftsa.fft_power()
    for k = 1, fftsa.fft_kdc + 2 do
      local v = fftsa.fft_pwr[k]
      if v ~= nil and v > worst then worst = v end
    end
  end
  if worst <= 0 then return -300 end
  return 10 * math.log10(worst)
end
-- Bounds from tools/window_check.lua, loosened by about 2x so a harmless last-bit
-- change does not fail: measured worst cases are 4.0e-6 bins and 0.0035 dB, both at
-- Kaiser b=4, and both at mid-spectrum. The low and high ends are four to six orders
-- worse and have their own bounds below.
local WIN_DF, WIN_DA = 1e-5, 0.008
-- The first bin the table may report. Measured worst over every window at and above
-- that bin centre: 0.102 bins and 0.15 dB, at Kaiser b=9. Offsets below the centre
-- are not swept -- the tone is then under the app's own low-frequency limit, and the
-- masked bin beside it vetoes the one above, so the table is legitimately empty
-- (1 of 83 under Hann). Loosened like the pair above.
local LOW_DF, LOW_DA = 0.15, 0.3
-- The top bin of the spectrum has no right-hand neighbour, so peak_interp declines
-- for every window and the raw bin is read: half a bin of frequency and 2.3 to
-- 7.1 dB of scalloping, which is the high end of the accuracy claim in the docs.
local TOP_DF, TOP_DA = 0.5, 8.0
local nwin = table.getn(fftsa.win_names)
for wi = 1, nwin do
  fftsa.win_i = wi
  local nb_ = 1
  if fftsa.win_cos[wi] == nil then nb_ = table.getn(fftsa.kbetas) end
  for bi = 1, nb_ do
    fftsa.kbeta_i = bi
    fftsa.fft_init(WN)
    local nm = fftsa.win_label()
    local wf, wa, miss = win_sweep(128)
    check(nm .. ': peak frequency within 1e-5 bins', wf <= WIN_DF,
          string.format('%.2e bins', wf))
    check(nm .. ': peak amplitude within 0.008 dB', wa <= WIN_DA,
          string.format('%.1e dB', wa))
    check(nm .. ': the peak finder reports the tone, every offset', miss == 0,
          miss .. ' of 83 offsets missed')
    -- The DC region, which fft_load's mean removal owns: one or two bins for every
    -- shipped window.
    local kdc = fftsa.fft_kdc
    check(nm .. ': the DC region is one or two bins wide', kdc == 1 or kdc == 2,
          'fft_kdc=' .. tostring(kdc))
    check(nm .. ': a tone inside the DC region is not reported there',
          dc_reported(1) == 0 and dc_reported(0.5) == 0,
          'bin 1: ' .. dc_reported(1) .. ' rows, bin 0.5: ' .. dc_reported(0.5))
    -- And not reported anywhere else either: the first reportable bin must not
    -- pick it up as leakage.
    check(nm .. ': a tone below the limit puts no row in the table at all',
          dc_leak() == 0, dc_leak() .. ' rows at the mask edge over 280 positions')
    -- Both axes, and both compared: an amplitude error only formatted into the message
    -- reads 2.17 dB and passes.
    local lf, la, lmiss = win_sweep(kdc + 1, 0)
    check(nm .. ': the lowest reportable bin is found at every offset', lmiss == 0,
          'bin ' .. (kdc + 1) .. ', ' .. lmiss .. ' of 42 missed')
    check(nm .. ': ... within 0.15 bins and 0.3 dB',
          lf < LOW_DF and la < LOW_DA,
          string.format('%.4f bins, %.2f dB', lf, la))
    -- The arithmetic mean reads -42 to -46 dBc here for every window; the weighted
    -- mean reads -54 (Kaiser b=4, its own sidelobes) to -167 (Kaiser b=18).
    local spur = dc_spur(64.5)
    check(nm .. ': a distant off-centre tone leaves the DC region clean',
          spur < -50, string.format('%.1f dBc', spur))
    local hf, ha, hmiss, hfb = win_sweep(fftsa.fft_m - 1)
    check(nm .. ': the top bin falls back to the raw bin, and reads half a bin out',
          hmiss == 0 and hfb > 0 and hf < TOP_DF and ha < TOP_DA,
          string.format('%d of 83 fell back, %.3f bins, %.2f dB', hfb, hf, ha))
    -- r(d) must rise all the way to half a bin, or the offset is not invertible and
    -- the window has no business being on the list.
    check(nm .. ': r(d) is monotonic to half a bin', fftsa.win_mono)
  end
end
-- The sweep must be able to fail, or the bounds above mean nothing.
check('and the sweep has teeth -- a wrong window in the tables is caught', (function()
  fftsa.win_i = 1
  fftsa.fft_init(WN)
  local hann = fftsa.fft_win
  fftsa.win_i = 4                             -- build Blackman-Harris tables...
  fftsa.fft_init(WN)
  fftsa.fft_win = hann                        -- ...then feed them Hann data
  local wf, wa = win_sweep(128)
  -- Declared, not left to wash out. This swapped fft_win under tables fft_init() had
  -- already built, and fft_init() remembers what it built -- so without clearing the key
  -- the next call for this window would skip and keep the corruption.
  fftsa.fft_built_n = nil
  fftsa.fft_init(WN)
  return wf > WIN_DF and wa > WIN_DA, string.format('%.2e bins, %.2f dB', wf, wa)
end)())

print('\nwindow tables (real code)')
fftsa.win_i = 1
fftsa.fft_init(WN)
check('G(0) is exactly 1, so an on-bin tone takes no correction',
      math.abs(fftsa.win_gain(0) - 1) < 1e-12, string.format('%.15f', fftsa.win_gain(0)))
check('G is even, so the correction does not depend on which side d is',
      math.abs(fftsa.win_gain(0.37) - fftsa.win_gain(-0.37)) < 1e-15)
-- Cross-check of the table against theory, which is the only independent evidence
-- that win_tables() built the right thing: Hann's kernel is sin(pi*d)/(pi*d*(1-d^2))
-- in closed form, and the table is a numerical transform of the window samples.
--
-- They do not agree exactly, and must not: the closed form is the PERIODIC Hann and
-- this window is the symmetric one, which differ by O(1/N). So the test is that the
-- gap is small and that it shrinks like 1/N -- an error in the table would not.
-- 5.5e-4 at N=512 is the shipped case, and it is error the old closed-form kernel
-- carried into every amplitude it reported.
check('the Hann table is the Hann kernel, with the symmetric-window residual',
      (function()
  local function worst(n)
    fftsa.win_i = 1
    fftsa.fft_init(n)
    local w = 0
    for j = 1, 20 do
      local d = j / 40
      local want = math.sin(math.pi * d) / (math.pi * d * (1 - d * d))
      local e = math.abs(fftsa.win_gain(d) - want)
      if e > w then w = e end
    end
    return w
  end
  local a, b = worst(512), worst(2048)
  fftsa.fft_init(WN)
  return a < 1e-3 and math.abs(a / b - 4) < 0.4,
         string.format('%.2e at N=512, %.2e at N=2048, ratio %.2f', a, b, a / b)
end)())
check('Hann scalloping loss is -1.42 dB half a bin off centre',
      math.abs(20 * math.log10(fftsa.win_gain(0.5)) + 1.42) < 0.01,
      string.format('%.3f dB', 20 * math.log10(fftsa.win_gain(0.5))))
check('r(d) inverts to exactly half a bin at the top of the table',
      math.abs(fftsa.win_offset(1e6) - 0.5) < 1e-12)
check('a negative ratio gives a negative offset',
      fftsa.win_offset(-0.1) == -fftsa.win_offset(0.1))
-- fft_pwr has to be POPULATED for this to reach win_offset at all: with an empty
-- power array peak_interp returns 0, nil from the sparse guard and the test passes
-- whatever the table is doing. That is how it was written, and it could not fail.
check('with no table built, peak_interp says so instead of guessing', (function()
  local xs = {}
  for i = 1, WN do xs[i] = math.cos(2 * math.pi * 64.3 * (i - 1) / WN) end
  fftsa.fft_load({readings = xs, n = WN})
  fftsa.fft_run()
  fftsa.fft_power()
  -- Control first: with the table intact this same call MUST give an estimate, or
  -- the assertion below is measuring the sparse guard again.
  local c, cv = fftsa.peak_interp(65, 256)
  local keep = fftsa.fft_dhr
  fftsa.fft_dhr = 0
  local a, b = fftsa.peak_interp(65, 256)
  fftsa.fft_dhr = keep
  return cv ~= nil and a == 0 and b == nil,
         string.format('with table: %s; without: %s', tostring(cv), tostring(b))
end)())
-- The coherent gain is a window identity, so it must change with the window: a window
-- selection that did not reach win_build() would leave it alone.
check('coherent gain follows the window', (function()
  local seen = {}
  for wi = 1, nwin do
    fftsa.win_i = wi
    fftsa.fft_init(WN)
    local cg = string.format('%.9f', fftsa.fft_cg)
    if seen[cg] then return false end
    seen[cg] = true
  end
  return true
end)())
check('the gain grid reaches 1.5 bins, and says so if it ever stops', (function()
  local reach = fftsa.fft_gn * fftsa.fft_ghx
  local keep = fftsa.fft_gn
  fftsa.fft_gn = keep - 1
  local ok = pcall(function() fftsa.fft_init(256) end)
  fftsa.fft_gn = keep
  fftsa.fft_init(WN)
  return reach >= 1.5 and not ok, string.format('reach %.3f bins', reach)
end)())
check('Kaiser beta 4 keeps its first null outside 1.5 bins', (function()
  -- The null is at sqrt(1 + (beta/pi)^2) bins; inside 1.5 the interpolation would
  -- read sidelobe rather than main lobe. This is why the beta list starts at 4.
  local b = fftsa.kbetas[1]
  return math.sqrt(1 + (b / math.pi) ^ 2) > 1.5, 'beta=' .. b
end)())
check('win_label names beta only where beta applies', (function()
  fftsa.win_i = 1
  local a = fftsa.win_label()
  fftsa.win_i = nwin
  local b = fftsa.win_label()
  return string.find(a, 'b=') == nil and string.find(b, 'b=') ~= nil, a .. ' / ' .. b
end)())
-- fft_init() is memoised on (N, window index, beta index), which is everything it reads --
-- the sample rate and the displayed span appear nowhere in it. Counted through win_build,
-- the expensive half at about 0.3 s for Kaiser, because the saving IS the pause after an
-- unlocked drag: fftsa.apply() calls fft_init on every press and every adopted gesture, and
-- a gesture only ever changes the span.
check('fft_init rebuilds only when the transform itself changes', (function()
  local real = fftsa.win_build
  local builds = 0
  fftsa.win_build = function(n) builds = builds + 1 return real(n) end
  local n0, w0, b0 = fftsa.fft_n, fftsa.win_i, fftsa.kbeta_i
  local log = {}
  local function step(name, f)
    local before = builds
    f()
    log[name] = builds - before
  end
  step('first',  function() fftsa.fft_built_n = nil fftsa.fft_init(512) end)
  step('again',  function() fftsa.fft_init(512) end)
  step('window', function() fftsa.win_i = 2 fftsa.fft_init(512) end)
  step('beta',   function() fftsa.kbeta_i = 2 fftsa.fft_init(512) end)
  step('size',   function() fftsa.fft_init(1024) end)
  step('back',   function() fftsa.fft_init(1024) end)
  -- A build that raises must not be remembered. The case where that bites is NOT the
  -- raising size itself -- the key still holds the last good build, which the raising call
  -- mismatched, so a repeat of it rebuilds either way. It is the size that was good BEFORE:
  -- its key still matches, fft_n and the tables now describe the size that failed part way,
  -- and a memo hit would serve those. Hence clearing the key on the way in.
  step('settle at 512', function() fftsa.fft_built_n = nil fftsa.fft_init(512) end)
  local keep = fftsa.fft_gn
  fftsa.fft_gn = keep - 1                    -- makes win_tables() raise, as its own test does
  local raised = not pcall(function() fftsa.fft_init(8192) end)
  fftsa.fft_gn = keep
  local nmid = fftsa.fft_n                   -- the failed build got this far
  step('back to 512 after a raise', function() fftsa.fft_init(512) end)
  local nend = fftsa.fft_n
  fftsa.win_build = real
  fftsa.win_i, fftsa.kbeta_i = w0, b0
  fftsa.fft_built_n = nil
  fftsa.fft_init(n0)
  return log.first == 1 and log.again == 0 and log.window == 1 and log.beta == 1
         and log.size == 1 and log.back == 0
         and raised and nmid == 8192 and log['back to 512 after a raise'] == 1
         and nend == 512,
         string.format('first %d again %d window %d beta %d size %d back %d; '
                       .. 'raised=%s fft_n %s then %s, rebuilds %d',
                       log.first, log.again, log.window, log.beta, log.size, log.back,
                       tostring(raised), tostring(nmid), tostring(nend),
                       log['back to 512 after a raise'])
end)())

fftsa.win_i, fftsa.kbeta_i = 1, 4
fftsa.fft_built_n = nil
fftsa.fft_init(512)
dmm.digitize.count = 512
SIG.f, SIG.amp = 12500, 1.0

-- ---------- window clamping ----------
print('\nsg_window_bins (real code)')
local spans = {{0, 50000}, {8000, 16000}, {499000, 500}, {16000, 8000}, {0, 0}, {500000, 500000}}
local allin = true
for _, s in ipairs(spans) do
  fftsa.sg_set_xrange(s[1], s[2])
  local k0, k1 = fftsa.sg_window_bins(nb, binhz)
  if not (k0 >= 1 and k0 <= nb and k1 >= 1 and k1 <= nb and k1 >= k0) then
    allin = false
    print(string.format('      span %g..%g -> %s..%s', s[1], s[2], tostring(k0), tostring(k1)))
  end
end
check('every span (incl. inverted) stays inside 1..nbins', allin)
fftsa.sg_set_xrange(499000, 500)
local k0, k1 = fftsa.sg_window_bins(nb, binhz)
check('inverted span cannot index past fft_pwr', k0 <= nb and k1 <= nb,
      string.format('kmin=%d kmax=%d nbins=%d', k0, k1, nb))
check('binhz of zero degrades safely', (function()
  local a, b = fftsa.sg_window_bins(nb, 0)
  return a == 1 and b == nb
end)())


-- ---------- range mapping / sample rate ----------
print('\nrange + sample rate (real code)')
check('range_to_idx round-trips', fftsa.idx_to_range(fftsa.range_to_idx(0.1)) == 0.1
      and fftsa.idx_to_range(fftsa.range_to_idx(10)) == 10)
check('idx_to_range tolerates 1-based', fftsa.idx_to_range(1) == 0.1)
check('idx_to_range tolerates the label string', fftsa.idx_to_range('10 V') == 10)
check('idx_to_range tolerates 0-based', fftsa.idx_to_range(0) == 0.1)
check('idx_to_range clamps out-of-range', fftsa.idx_to_range(99) == 10)
-- A narrow span lowers the rate to narrow the bin, so aliasing is reachable from the
-- panel and the declared ceilings are the whole defence. What they defend against,
-- measured on hardware: a pure 21.1 kHz sine over a 0-7 kHz span at 20 kS/s drew one
-- 4.51 V peak at 1.100 kHz, which is 21100 reduced mod 20000, with nothing on screen
-- to say so.
check('a narrow span lowers the rate to the floor and no further', (function()
  local worst, at = 1e12, 0
  for _, f in ipairs({2000, 3000, 5000, 10000, 12000, 20000, 25000, 40000, 50000}) do
    local fs = fftsa.pick_fs(f)
    if fs < worst then worst, at = fs, f end
  end
  return worst == fftsa.fs_min and fftsa.pick_fs(fftsa.fhi_min) == fftsa.fs_min,
         string.format('lowest %g S/s at a %g Hz stop, floor %g', worst, at,
                       fftsa.fs_min)
end)())
-- Two parallel tables, so the gate is that they cannot drift apart. A ceiling above its
-- own Nyquist would alias by construction, whatever span asked for it.
check('every rate ceiling is at or under that rate Nyquist', (function()
  local r, c = fftsa.rates, fftsa.rate_fhi
  local n = table.getn(r)
  if table.getn(c) ~= n then
    return false, string.format('%d rates, %d ceilings', n, table.getn(c))
  end
  for i = 1, n do
    if c[i] * 2 > r[i] then
      return false, string.format('%g S/s claims a %g Hz stop', r[i], c[i])
    end
    if i > 1 and (r[i] <= r[i - 1] or c[i] <= c[i - 1]) then
      return false, 'entry ' .. i .. ' does not ascend'
    end
  end
  return true, n .. ' rates, every ceiling at or under Nyquist'
end)())
-- Structural, not a one-off check on the rate last added: the delivered rate is
-- 66e6/ceil(66e6/request), so only a divisor of 66e6 arrives as asked, and the attribute
-- reads back the request either way so nothing downstream can notice.
check('every rate in the ladder is one the hardware delivers exactly', (function()
  local clk, i = 66e6, nil
  for i = 1, table.getn(fftsa.rates) do
    local r = fftsa.rates[i]
    local div = clk / r
    if div ~= math.floor(div) then
      return false, string.format('%g S/s needs a divider of %.4f, so it arrives as %.1f',
                                  r, div, clk / math.ceil(div))
    end
  end
  -- Teeth: the same arithmetic has to reject the rate measured as substituted, 102400 ->
  -- 102325.5, or this passes by testing nothing.
  local bad = clk / 102400
  return bad ~= math.floor(bad),
         string.format('%d rates, every divider an integer; 102400 would need %.4f',
                       table.getn(fftsa.rates), bad)
end)())
check('the rate steps at the declared stops, which are inclusive', (function()
  local want = {{5000, 12500}, {5001, 25000}, {12000, 25000}, {12001, 50000},
                {25000, 50000}, {25001, 100000}}
  for _, p in ipairs(want) do
    local got = fftsa.pick_fs(p[1])
    if got ~= p[2] then
      return false, string.format('a %g Hz stop picked %g S/s, wanted %g',
                                  p[1], got, p[2])
    end
  end
  return true, string.format('%d declared stops, each inclusive and each one rung above '
                             .. 'the next hertz', table.getn(want) / 2)
end)())
check('the rate never decreases as the span widens', (function()
  local prev, ok = 0, true
  for f = 2000, 500000, 2000 do
    local fs = fftsa.pick_fs(f)
    if fs < prev then ok = false end
    prev = fs
  end
  return ok
end)())
check('every settable span is covered by its own Nyquist', (function()
  local bad, first = 0, nil
  -- 1 Hz steps where the slow rates live, so the two new thresholds are visited rather
  -- than stepped over; the stride above only has to cross the three fast ceilings.
  for f = fftsa.fhi_min, 30000 do
    if fftsa.pick_fs(f) / 2 < f then bad, first = bad + 1, first or f end
  end
  for f = 30000, fftsa.fhi_max, 1000 do
    if fftsa.pick_fs(f) / 2 < f then bad, first = bad + 1, first or f end
  end
  return bad == 0, bad .. ' span(s) past Nyquist, first at ' .. tostring(first)
end)())
check('the widest span is the fastest rate Nyquist, so no bandwidth is thrown away',
      fftsa.fhi_max * 2 == fftsa.rates[table.getn(fftsa.rates)],
      string.format('fhi_max %g, fastest %g', fftsa.fhi_max,
                    fftsa.rates[table.getn(fftsa.rates)]))
-- The capture is not a small slice of a frame: 32768 samples at 25 kS/s is 1.31 s,
-- which on its own outruns the 2 s floor under the busy guard. So the property asserted is
-- that the estimate busy_max is built from carries the capture at every count and rate.
check('the frame estimate carries the capture, so the busy guard clears a real frame',
(function()
  local worst, at = 0, ''
  for i = 1, table.getn(fftsa.sample_counts) do
    local n = fftsa.sample_counts[i]
    for j = 1, table.getn(fftsa.rates) do
      local fs = fftsa.rates[j]
      local acq = n / fs
      local est = fftsa.frame_estimate(n, fs)
      if est < acq - 1e-12 then
        return false, string.format('N=%d at %g S/s: a %.3f s estimate under a %.3f s '
                                    .. 'capture', n, fs, est, acq)
      end
      -- The expression apply() arms, so a change to either half is caught here.
      local guard = math.max(2.0, 3.0 * est)
      if guard <= acq then
        return false, string.format('N=%d at %g S/s: a %.2f s guard under a %.3f s '
                                    .. 'capture', n, fs, guard, acq)
      end
      if acq > worst then worst, at = acq, string.format('N=%d at %g S/s', n, fs) end
    end
  end
  return true, string.format('worst capture %.2f s, %s', worst, at)
end)())
-- The capability both ladders exist to give, stated as what it reaches rather than as a
-- ratio: a fixed multiple here would have to move every time either list changes, and the
-- sub-hertz claim is the one worth holding.
check('the narrowest span on the largest count reaches a sub-hertz bin', (function()
  local counts = fftsa.sample_counts
  local biggest = counts[table.getn(counts)]
  local slow, fast = fftsa.pick_fs(fftsa.fhi_min), fftsa.pick_fs(fftsa.fhi)
  local fine, coarse = slow / biggest, fast / fftsa.n
  return slow == fftsa.fs_min and fine < 1 and fine < coarse,
         string.format('%.3f Hz bins at a %g Hz stop on %d samples, against %.2f at the '
                       .. 'default %g Hz stop on %d', fine, fftsa.fhi_min, biggest, coarse,
                       fftsa.fhi, fftsa.n)
end)())
-- Without this the feature is inert: a zoom that does not report a changed plan takes the
-- axis-only path, and the digitizer keeps the rate it had.
check('crossing a rate ceiling forces a re-plan, and a zoom inside one does not',
(function()
  local keep = fftsa.fhi
  for _, p in ipairs({{50000, 20000}, {20000, 8000}, {8000, 50000}}) do
    fftsa.fhi = p[1]
    if not fftsa.plan_changed(p[2]) then
      fftsa.fhi = keep
      return false, string.format('%g to %g Hz reported no re-plan', p[1], p[2])
    end
  end
  fftsa.fhi = 50000
  local inert = fftsa.plan_changed(30000)
  fftsa.fhi = keep
  return not inert, 'a 50 kHz to 30 kHz zoom stays inside 100 kS/s'
end)())

-- ---------- lifecycle: the object-lifetime invariant ----------
print('\nobject lifetime (real code, mocked display)')
check('nothing live before start', live() == 0, 'live=' .. live())
-- This harness made its own buffer for the fft_core tests above; only buffers
-- beyond that baseline belong to the app and must be freed by fftsa.stop().
local base_bufs = livebufs()
fftsa.flo, fftsa.fhi, fftsa.range = 0, 50000, 10
local ok, err = pcall(function() fftsa.start() end)
check('start() succeeds', ok, tostring(err))
local after1, bufs1 = live(), livebufs()
check('start() created objects', after1 > 0, 'live=' .. after1 .. ' buffers=' .. bufs1)
-- Two timers: the frame and the options preview. A display timer fires only while its own
-- screen shows, so a screen with nothing to run carries none.
check('the frame, preview and About timers are live', live('timer') == 3,
      'timers=' .. live('timer'))
check('exactly four screens are live', live('screen') == 4,
      'screens=' .. live('screen') .. ' (cover + spectrum + options + about)')
check('the graph has exactly one trace bound', (function()
  return OBJ[fftsa.sg_graph].traces == 1
end)(), 'traces=' .. tostring(OBJ[fftsa.sg_graph].traces))
-- The seeded trace may not be flat. Every point at one value gives the trace a bounding box
-- of zero height, and that is the geometry at the first paint of every launch. Nothing
-- asserted the seed's shape before, only that it was full.
check('the seeded trace has a height, so its bounding box is not degenerate', (function()
  -- Its own buffer, seeded by the real function: sg_mk_trace() would reassign FFTSA_TRACE
  -- and orphan the live trace, which four later cases count buffers against.
  local b = buffer.make(300, buffer.STYLE_WRITABLE_FULL)
  -- THE FIRST BUILD OF A POWER CYCLE, not the relaunch state. sg_flo_hz/sg_fhi_hz are 0 and
  -- 1e9 until the first sg_store_xrange, and they are values rather than nil -- so seeding
  -- from them put X across a billion hertz. Driving this with the live span is what let that
  -- through: it only ever tested the relaunch path.
  local kflo, kfhi = fftsa.sg_flo_hz, fftsa.sg_fhi_hz
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz = 0, 1e9
  fftsa.sg_fmt_seed(b, 255)
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz = kflo, kfhi
  if b == nil then return false, 'no trace buffer' end
  local n = b.n
  local lo, hi, i = b.readings[1], b.readings[1], nil
  for i = 1, n do
    local v = b.readings[i]
    if v < lo then lo = v end
    if v > hi then hi = v end
  end
  -- Invisible is the other half of it: a spread big enough to see would be a tilted
  -- baseline on the glass. Two dB against the axis the app actually pins.
  local axis = fftsa.sg_dbmax - fftsa.sg_dbmin
  -- And X inside the pinned frequency axis. A counter here put every point in the leftmost
  -- half-percent of the plot with the lowest ten below the axis minimum, which is the
  -- geometry the widget drew at the first paint of every launch.
  local xlo, xhi, flo, fhi = nil, nil, fftsa.flo, fftsa.fhi
  xlo, xhi = b.extravalues[1], b.extravalues[1]
  for i = 1, n do
    local x = b.extravalues[i]
    if x < xlo then xlo = x end
    if x > xhi then xhi = x end
  end
  local ok = n > 1 and hi > lo and lo == fftsa.sg_dbmin and (hi - lo) < axis / 50
             and xlo >= flo and xhi <= fhi and (xhi - xlo) > (fhi - flo) * 0.9
  local msg = string.format('%d points, %.2f dB of height from %.1f on a %g dB axis; '
                            .. 'x %g..%g inside %g..%g', n, hi - lo, lo, axis, xlo, xhi,
                            flo, fhi)
  buffer.delete(b)
  return ok, msg
end)())
-- The frame timer is created after the spectrum screen is the one on show, so no frame can
-- clear the trace buffer during the widget's first draw of it. The mock's born_on records
-- which screen was showing at create time, which is the only way to see the ordering
-- offline -- there is no paint here to race against.
check('the frame timer is created after the spectrum screen is on show', (function()
  local t = fftsa.timer
  if t == nil then return false, 'no frame timer' end
  local o = OBJ[t]
  return o.parent == fftsa.sg_scr and o.born_on == fftsa.sg_scr,
         string.format('parent=%s born_on=%s, spectrum screen=%s', tostring(o.parent),
                       tostring(o.born_on), tostring(fftsa.sg_scr))
end)())

-- a second start() must not orphan the first build
local ok2 = pcall(function() fftsa.start() end)
check('start() twice succeeds', ok2)
check('rebuilding leaks NO display objects', live() == after1,
      'live=' .. live() .. ' vs ' .. after1)
check('rebuilding leaks NO buffers', livebufs() == bufs1,
      'buffers=' .. livebufs() .. ' vs ' .. bufs1)
check('still exactly three timers after rebuild', live('timer') == 3,
      'timers=' .. live('timer'))
check('still exactly four screens after rebuild', live('screen') == 4,
      'screens=' .. live('screen'))

print('\npeak markers (real code)')
-- NOT OFFERED IN THE FORM YET, so these drive fftsa.sg_markers directly: the field is
-- withheld until the second trace can be pinned, and setvalue on its nil handle raises.
-- The machinery stays tested so it does not rot while it waits.
check('the form offers no peak markers field', fftsa.opt_mk == nil
      and fftsa.sg_markers == false,
      'opt_mk=' .. tostring(fftsa.opt_mk) .. ' markers=' .. tostring(fftsa.sg_markers))
-- Off means ONE trace drawn as a line: the marker buffer exists but is not bound, so
-- drawstyle must not be STYLE_BOTH or the spectrum gets a dot per point.
check('markers off binds one trace and draws a line', (function()
  fftsa.sg_markers = false
  fftsa.sg_bind()
  local o = OBJ[fftsa.sg_graph]
  return fftsa.sg_markers == false and o.traces == 1
         and o.drawstyle == display.STYLE_LINE and o.buffer == fftsa.sg_buf,
         string.format('markers=%s traces=%s style=%s',
                       tostring(fftsa.sg_markers), tostring(o.traces),
                       tostring(o.drawstyle))
end)())
-- The marker buffer is made with the trace buffer whether or not markers are on, because
-- making it when the option is set would be an allocation while frames are running. Its
-- capacity is the peak count RAISED TO THE FIRMWARE'S FLOOR of 10 readings: at six the
-- make is refused with event 4920 and answers nil, which is a marker trace that cannot
-- exist and five 1138s from the calls that follow.
check('the marker buffer exists and clears the firmware capacity floor', (function()
  local want = fftsa.sg_npeak * fftsa.sg_mk_per
  if want < fftsa.sg_bufmin then want = fftsa.sg_bufmin end
  return fftsa.sg_mk ~= nil and fftsa.sg_mk.alive
         and fftsa.sg_mk.capacity == want and want >= BUF_MIN
         and fftsa.sg_mk ~= fftsa.sg_buf,
         string.format('capacity %s, wanted %d, floor %d, alive %s',
                       tostring(fftsa.sg_mk ~= nil and fftsa.sg_mk.capacity),
                       want, BUF_MIN,
                       tostring(fftsa.sg_mk ~= nil and fftsa.sg_mk.alive))
end)())
-- And nothing anywhere in a build is refused for size: a refused make answers nil, and
-- every call on that nil is a dialog the operator has to dismiss.
check('no buffer the app asks for is refused for its size', REFUSED_BUF_MAKES == 0,
      'refused makes: ' .. REFUSED_BUF_MAKES)
check('a frame writes nothing to the marker buffer while markers are off', (function()
  local before = WRITES
  local n = fftsa.sg_update_markers(fftsa.pk_bi, fftsa.pk_bv, fftsa.sg_npeak, fftsa.binhz)
  return n == 0 and WRITES == before, string.format('wrote %d points, %d writes',
                                                    n, WRITES - before)
end)())
-- On: two traces, STYLE_BOTH because drawstyle is per graph, and the sizes attributed to
-- the right buffer -- the spectrum at 1, where the glyph is lost under its own line, and
-- the markers at sg_mk_size.
-- On: two traces, both drawn as LINES -- no markers anywhere, because drawstyle is per
-- graph and a marker for the peak trace is a marker on all 255 spectrum points too -- and
-- the scales synced with TRACE_ALL, which is what reaches the second trace at all.
check('markers on bind a second line trace with the scales synced', (function()
  fftsa.sg_markers = true
  fftsa.sg_bind()
  local o = OBJ[fftsa.sg_graph]
  local two = o.buffers ~= nil and table.getn(o.buffers) == 2
  local order = two and o.buffers[1] == fftsa.sg_buf and o.buffers[2] == fftsa.sg_mk
  return fftsa.sg_markers == true and two and order
         and o.drawstyle == display.STYLE_LINE
         and o.scaletrace_mode == display.TRACE_ALL,
         string.format('traces=%s spectrum-first=%s style=%s scaletrace=%s',
                       tostring(two), tostring(order), tostring(o.drawstyle),
                       tostring(o.scaletrace_mode))
end)())

-- THE BUG THAT MADE MARKERS INVISIBLE. Both axes apply their limits to the SELECTED
-- trace only once a graph has more than one, so pinning once after adding both left the
-- marker trace auto-scaling: its handful of points were scaled against themselves and
-- landed nowhere near the spectrum, with nothing refused and nothing logged. Every trace
-- has to come out pinned to the same limits.
check('every bound trace is pinned to the same dB range and span', (function()
  fftsa.sg_markers = true
  fftsa.sg_bind()
  local o = OBJ[fftsa.sg_graph]
  if o.buffers == nil or table.getn(o.buffers) ~= 2 then
    return false, 'expected two traces, got ' .. tostring(o.buffers and
                                                          table.getn(o.buffers))
  end
  local i
  for i = 1, table.getn(o.buffers) do
    local b = o.buffers[i]
    local y = o.ypin ~= nil and o.ypin[b]
    local x = o.xpin ~= nil and o.xpin[b]
    if not y then return false, 'trace ' .. i .. ' has no dB range pinned' end
    if not x then return false, 'trace ' .. i .. ' has no span pinned' end
    if y[1] ~= fftsa.sg_dbmin or y[2] ~= fftsa.sg_dbmax then
      return false, string.format('trace %d pinned %g..%g, wanted %g..%g', i,
                                  y[1], y[2], fftsa.sg_dbmin, fftsa.sg_dbmax)
    end
    if x[2] ~= fftsa.sg_fhi_hz then
      return false, string.format('trace %d spans to %g, wanted %g', i, x[2],
                                  fftsa.sg_fhi_hz)
    end
  end
  return true, string.format('both traces at %g..%g dB and 0..%g Hz',
                             fftsa.sg_dbmin, fftsa.sg_dbmax, fftsa.sg_fhi_hz)
end)())
check('each peak gets a needle: floor, peak, floor, in frequency order', (function()
  fftsa.frame()
  local mk = fftsa.sg_mk
  local found, i = 0, nil
  for i = 1, fftsa.sg_npeak do
    local k = fftsa.pk_bi[i]
    if k ~= nil and k > 0 and fftsa.pk_bv[i] > 0 then found = found + 1 end
  end
  if found < 1 then return false, 'no peaks to mark' end
  if mk.n ~= found * fftsa.sg_mk_per then
    return false, string.format('%d points for %d peaks at %d a needle', mk.n, found,
                                fftsa.sg_mk_per)
  end
  -- Each triple is floor, above the floor, floor again, and x never goes backwards.
  for i = 1, found do
    local b = (i - 1) * 3
    if mk.readings[b + 1] ~= fftsa.sg_dbmin or mk.readings[b + 3] ~= fftsa.sg_dbmin then
      return false, string.format('needle %d does not start and end at the floor', i)
    end
    if not (mk.readings[b + 2] > fftsa.sg_dbmin) then
      return false, string.format('needle %d has no height', i)
    end
  end
  for i = 2, mk.n do
    if mk.extravalues[i] < mk.extravalues[i - 1] then
      return false, string.format('x goes backwards at point %d', i)
    end
  end
  return true, string.format('%d needles, %d points', found, mk.n)
end)())

-- The sort, driven directly. The end-to-end check above cannot reach it: the mock's
-- capture is one tone, so the finder reports a single peak and a one-point buffer is
-- sorted whatever the code does. These three arrive strongest-first with their
-- frequencies deliberately out of order.
check('markers come out in frequency order from an amplitude-ordered list', (function()
  -- peak_interp is stubbed so BOTH columns are a known function of the bin: the offset
  -- is zero and the amplitude is k/1000, giving 0.005, 0.02 and 0.04 V for bins 5, 20
  -- and 40. Driving it with the real estimator instead reads the live spectrum, where
  -- the amplitude has nothing to do with the bv passed in -- which is how this check
  -- first "failed" against correct code.
  local real = fftsa.peak_interp
  fftsa.peak_interp = function(k, nb) return 0, k * 0.001 end
  local bi, bv = {20, 5, 40}, {1.0, 0.5, 0.25}
  local n = fftsa.sg_update_markers(bi, bv, 3, 100)
  local mk = fftsa.sg_mk
  fftsa.peak_interp = real
  if n ~= 9 or mk.n ~= 9 then
    return false, string.format('wrote %d, buffer holds %d, wanted 9', n, mk.n)
  end
  -- The peak of each needle is the middle point of its triple.
  local hz, db = {}, {}
  local i
  for i = 1, 3 do
    hz[i], db[i] = mk.extravalues[(i - 1) * 3 + 2], mk.readings[(i - 1) * 3 + 2]
  end
  -- Bins 5, 20 and 40 at 100 Hz: 400, 1900, 3900. Each has to carry its OWN amplitude
  -- through the sort, which here means dB rising with frequency.
  local want = {{400, 20 * math.log10(0.005)},
                {1900, 20 * math.log10(0.020)},
                {3900, 20 * math.log10(0.040)}}
  for i = 1, 3 do
    if math.abs(hz[i] - want[i][1]) > 1 then
      return false, string.format('point %d at %.0f Hz, wanted %.0f',
                                  i, hz[i], want[i][1])
    end
    if math.abs(db[i] - want[i][2]) > 0.01 then
      return false, string.format('point %d at %.0f Hz carries %.2f dB, wanted %.2f',
                                  i, hz[i], db[i], want[i][2])
    end
  end
  return true, string.format('%.0f Hz %.1f dB, %.0f Hz %.1f dB, %.0f Hz %.1f dB',
                             hz[1], db[1], hz[2], db[2], hz[3], db[3])
end)())
-- BOTH BUFFERS COMPLETE BEFORE THE PAINT, which is what the marker-first ordering bought and
-- is the part that still has to hold. The markers cannot be filled first any more: the peaks
-- come out of the same dsp.spectrum() call that writes the trace, so the invariant is the
-- yield's position rather than the order -- and the window in which one of the two is
-- incomplete is the 18 marker points rather than the 255 trace points.
check('both buffers are complete before the frame yields for the paint', (function()
  local order = {}
  local realwr = buffer.write.reading
  local realdelay = delay
  local function mark(tag)
    if order[table.getn(order)] ~= tag then order[table.getn(order) + 1] = tag end
  end
  buffer.write.reading = function(b, ...)
    local tag = 'other'
    if b == fftsa.sg_mk then tag = 'marker' elseif b == fftsa.sg_buf then tag = 'trace' end
    mark(tag)
    return realwr(b, unpack(arg))
  end
  delay = function(s) mark('yield') return realdelay(s) end
  fftsa.frame()
  buffer.write.reading = realwr
  delay = realdelay
  local n = table.getn(order)
  local trace_at, marker_at, i = nil, nil, nil
  for i = 1, n do
    if order[i] == 'trace' then trace_at = i end
    if order[i] == 'marker' then marker_at = i end
  end
  return n >= 3 and order[n] == 'yield' and trace_at ~= nil and marker_at ~= nil
         and trace_at < n and marker_at < n,
         table.concat(order, ' then ')
end)())
check('switching markers off again leaves one trace and a line', (function()
  fftsa.sg_markers = false
  fftsa.sg_bind()
  local o = OBJ[fftsa.sg_graph]
  return fftsa.sg_markers == false and o.traces == 1
         and o.drawstyle == display.STYLE_LINE,
         string.format('traces=%s style=%s', tostring(o.traces), tostring(o.drawstyle))
end)())

print('\nthe about screen (real code)')
-- Every screen title, with its length: the firmware truncates one over 31 characters and
-- posts 1707, and a truncated title is the sort of thing that reaches the glass unnoticed.
check('every screen title is what it should be, and short enough', (function()
  local want = {[fftsa.sg_scr] = 'FFT SPECTRUM ANALYSER',
                [fftsa.optscr] = 'FFT ANALYSER OPTIONS',
                [fftsa.aboutscr] = 'FFT Analyser - About',
                [fftsa.loadscr] = 'FFT SPECTRUM ANALYSER'}
  local h, t
  for h, t in pairs(want) do
    local got = obj_at(h).title
    if got ~= t then
      return false, string.format('%q against %q', tostring(got), t)
    end
    if string.len(t) > 31 then
      return false, string.format('%q is %d characters', t, string.len(t))
    end
  end
  return true, string.format('about: %q, %d characters', want[fftsa.aboutscr],
                             string.len(want[fftsa.aboutscr]))
end)())
-- The licence has to be the repo's, not a paraphrase of it, so it is compared against
-- LICENSE itself. Trailing blank lines are dropped: the file ends with a newline and the
-- screen carries no row for it.
check('the licence on the about screen is LICENSE, verbatim', (function()
  local f = io.open('LICENSE', 'r')
  if f == nil then return false, 'LICENSE not readable from the suite cwd' end
  local want, n = {}, 0
  while true do
    local ln = f:read('*l')
    if ln == nil then break end
    n = n + 1
    want[n] = ln
  end
  f:close()
  while n > 0 and want[n] == '' do want[n] = nil; n = n - 1 end
  -- The licence is the rows BEFORE about_diag_at: the native-path state is appended after it
  -- so a working instrument can report what it did, and that marker is where it starts.
  local got = fftsa.about_text
  local ng = table.getn(got)
  if fftsa.about_diag_at ~= nil then ng = fftsa.about_diag_at - 1 end
  if ng ~= n then
    return false, string.format('%d licence rows on the screen, %d lines in LICENSE', ng, n)
  end
  local i
  for i = 1, n do
    if got[i] ~= want[i] then
      return false, string.format('row %d: %q against %q', i, tostring(got[i]),
                                  tostring(want[i]))
    end
  end
  return true, string.format('%d rows match', n)
end)())
check('the author line is FONT_4 and every licence row FONT_1', (function()
  local t = obj_at(fftsa.about_name)
  if t == nil then return false, 'no author line' end
  local body = fftsa.about_lines
  if body == nil or table.getn(body) == 0 then return false, 'no licence rows' end
  local wrong, i = 0, nil
  for i = 1, table.getn(body) do
    if obj_at(body[i]).font ~= display.FONT_1 then wrong = wrong + 1 end
  end
  return t.font == display.FONT_4 and t.text == 'Author: Ian Ameline' and wrong == 0
         and t.justify == display.JUST_CENTER and t.colour == 56575
         and obj_at(body[1]).colour == 16777215,
         string.format('title font %s %q just %s colour %s, %d rows, %d at the wrong'
                       .. ' font, body colour %s',
                       tostring(t.font), tostring(t.text), tostring(t.justify),
                       tostring(t.colour), table.getn(body), wrong,
                       tostring(obj_at(body[1]).colour))
end)())
-- One object a row, rewritten per page, so the count is the page size and not the licence
-- length. The licence is longer than a page at FONT_1, which is what the paging is for.
check('there is one object per row and more text than fits a page', (function()
  local rows = table.getn(fftsa.about_lines)
  return rows == fftsa.about_rows and fftsa.about_pages() > 1,
         string.format('%d row objects for %d a page, %d rows of text in all, %d pages',
                       rows, fftsa.about_rows, table.getn(fftsa.about_text),
                       fftsa.about_pages())
end)())
-- The rows are laid out from two constants against an undocumented font, so the one thing
-- the host can check is that the arithmetic leaves the button row clear.
check('a page of rows ends above the button row', (function()
  local lasty = fftsa.about_body_y + (fftsa.about_rows - 1) * fftsa.about_body_dy
  return lasty + fftsa.about_body_dy <= fftsa.opt_btn_y,
         string.format('%d rows, last at y=%d, pitch %d, buttons at %d',
                       fftsa.about_rows, lasty, fftsa.about_body_dy, fftsa.opt_btn_y)
end)())
-- Every licence row has to appear on some page, in order, and the last page has to blank
-- the rows it does not fill or it shows the previous page's text under the new one.
check('the pages carry the whole licence in order, and blank the tail', (function()
  local seen, p, i = {}, nil, nil
  local nseen = 0
  for p = 1, fftsa.about_pages() do
    fftsa.about_show_page(p)
    for i = 1, fftsa.about_rows do
      local want = fftsa.about_text[(p - 1) * fftsa.about_rows + i]
      local got = obj_at(fftsa.about_lines[i]).text
      if want == nil then
        if got ~= '' then
          return false, string.format('page %d row %d past the licence reads %q', p, i,
                                      tostring(got))
        end
      else
        if got ~= want then
          return false, string.format('page %d row %d: %q against %q', p, i,
                                      tostring(got), tostring(want))
        end
        nseen = nseen + 1
        seen[(p - 1) * fftsa.about_rows + i] = true
      end
    end
  end
  fftsa.about_show_page(1)
  local missing = 0
  for i = 1, table.getn(fftsa.about_text) do
    if seen[i] ~= true then missing = missing + 1 end
  end
  return nseen == table.getn(fftsa.about_text) and missing == 0,
         string.format('%d of %d rows shown, %d missing', nseen,
                       table.getn(fftsa.about_text), missing)
end)())
check('PgUp and PgDn clamp at the ends instead of going blank', (function()
  local last = fftsa.about_pages()
  fftsa.about_show_page(1)
  fftsa.about_pgup()
  local atfirst = fftsa.about_page
  local p
  for p = 1, last + 3 do fftsa.about_pgdn() end
  local atlast = fftsa.about_page
  local text = obj_at(fftsa.about_lines[1]).text
  local name = obj_at(fftsa.about_name).text
  fftsa.about_show_page(1)
  return atfirst == 1 and atlast == last and text ~= ''
         and name == 'Author: Ian Ameline',
         string.format('PgUp from 1 -> %d, PgDn past %d -> %d, first row %q, author %q',
                       atfirst, last, atlast, tostring(text), tostring(name))
end)())
check('the page indicator tracks the page', (function()
  fftsa.about_show_page(2)
  local two = obj_at(fftsa.about_pageno).text
  fftsa.about_show_page(1)
  local one = obj_at(fftsa.about_pageno).text
  return one == string.format('page 1 of %d', fftsa.about_pages())
         and two == string.format('page 2 of %d', fftsa.about_pages()),
         tostring(one) .. ' | ' .. tostring(two)
end)())
-- Opened from the last page it was left on, the screen would read as a wall of capitals.
check('opening About goes back to the first page', (function()
  fftsa.about_show_page(fftsa.about_pages())
  display.changescreen(fftsa.optscr)
  fftsa.about()
  local p = fftsa.about_page
  fftsa.about_back()
  fftsa.show_main()
  return p == 1, 'page ' .. tostring(p)
end)())
check('About opens the screen and Back returns to the form', (function()
  display.changescreen(fftsa.optscr)
  local opened = fftsa.about() and display.active == fftsa.aboutscr
  local shown = display.active
  local returned = fftsa.about_back() and display.active == fftsa.optscr
  local back = display.active
  fftsa.show_main()
  return opened and returned,
         string.format('About showed %s (about is %s), Back showed %s (form is %s)',
                       tostring(shown), tostring(fftsa.aboutscr), tostring(back),
                       tostring(fftsa.optscr))
end)())
-- Reached when the pool refuses the screen: the button must not raise on a nil handle.
check('About with no screen built answers false instead of raising', (function()
  local keep = fftsa.aboutscr
  fftsa.aboutscr = nil
  local ok, ret = pcall(function() return fftsa.about() end)
  fftsa.aboutscr = keep
  return ok and ret == false, string.format('raised=%s returned=%s', tostring(not ok),
                                            tostring(ret))
end)())

-- arm() must never stack timers (two would double the frame rate and flood)
fftsa.arm(0.3); fftsa.arm(0.3); fftsa.arm(0.3)
check('arm() three more times still leaves three timers', live('timer') == 3,
      'timers=' .. live('timer'))

-- frames run clean
fftsa.errcount, fftsa.shortreads = 0, 0
for _ = 1, 5 do fftsa.frame() end
check('5 frames run without a dropped frame', fftsa.errcount == 0,
      'errcount=' .. fftsa.errcount .. ' lasterr=' .. tostring(fftsa.lasterr))
check('peak fields were populated', OBJ[fftsa.sg_pk_f[1]].text ~= nil
      and string.find(OBJ[fftsa.sg_pk_f[1]].text, 'kHz') ~= nil,
      tostring(OBJ[fftsa.sg_pk_f[1]].text))
check('the settings line is on screen', OBJ[fftsa.sg_xunit].text ~= nil,
      tostring(OBJ[fftsa.sg_xunit].text))

-- THE RESULTS BLOCK IS READ ON DEMAND, ONCE A FRAME, AND NOT CACHED ACROSS ONE.
--
-- It feeds the peak table and the THD line, both of which run on the one-second clock, and it
-- was read on every frame: a memread plus a double decode per field, about 3 ms of a frame
-- with 50 to spend, for figures nothing had asked for. The cache must not outlive its frame
-- either, or a report puts the previous frame's peaks beside this frame's trace.
check('the results block is read on demand, once a frame, and not cached across one',
      (function()
  -- This suite runs the interpreted path and has no nl at all, so the reader is driven
  -- against a stub: what is under test is the once-a-frame rule, not the native read.
  local keepnl = fftsa.nl
  local n = 0
  fftsa.nl = { results = function() n = n + 1 return {hz = {}, v = {}, npk = 0} end }
  local keepf, keepd, keepr = fftsa.nl_frame, fftsa.nl_res_done, fftsa.nl_res
  fftsa.nl_frame, fftsa.nl_res_done, fftsa.nl_res = true, false, nil
  local none = n
  fftsa.nl_results()
  local once = n
  fftsa.nl_results()
  local twice = n
  -- What the frame body does at its top.
  fftsa.nl_res, fftsa.nl_res_done = nil, false
  fftsa.nl_results()
  local nextframe = n
  -- And a frame the compiled path did not produce has no block to read.
  fftsa.nl_frame, fftsa.nl_res_done = false, false
  fftsa.nl_results()
  local notnative = n
  fftsa.nl = keepnl
  fftsa.nl_frame, fftsa.nl_res_done, fftsa.nl_res = keepf, keepd, keepr
  return none == 0 and once == 1 and twice == 1 and nextframe == 2 and notnative == 2,
         string.format('unasked=%d one ask=%d two asks=%d new frame=%d not native=%d',
                       none, once, twice, nextframe, notnative)
end)())

-- The peak-text gate, asserted in both directions. Five frames ran above and
-- only the first of them is allowed to have drawn the block; a gate that never
-- opens would pass the "populated" check above just as well as a correct one,
-- so suppression and drawing are both tested.
check('the block drew at least once across those five frames',
      fftsa.sg_pk_last ~= nil, tostring(fftsa.sg_pk_last))
local pbi, pbv = fftsa.find_peaks(fftsa.n / 2, fftsa.sg_npeak, 1, fftsa.n / 2)
check('a second call inside the same second is suppressed',
      fftsa.sg_show_peaks(pbi, pbv, fftsa.sg_npeak, fftsa.binhz) == false)
-- Open the clock gate by hand: the tolerance alone must still hold it shut
-- when nothing has moved, which is the other half of the requirement.
fftsa.sg_pk_last = fftsa.sg_pk_last - 2 * fftsa.sg_pk_period
check('past the clock gate, an unchanged spectrum draws nothing',
      fftsa.sg_show_peaks(pbi, pbv, fftsa.sg_npeak, fftsa.binhz) == false)
-- And prove it is not simply stuck shut.
fftsa.sg_pk_last  = fftsa.sg_pk_last - 2 * fftsa.sg_pk_period
fftsa.sg_pk_lf[1] = nil
check('past the clock gate, a moved peak does draw',
      fftsa.sg_show_peaks(pbi, pbv, fftsa.sg_npeak, fftsa.binhz) == true)

-- The per-frame repaint refills IN PLACE and then yields. It must not detach,
-- re-attach or hide the graph: all three repaint the whole widget, and the
-- operator sees the graph's own axis label text flicker once per frame. This is
-- the only order that leaves the axes alone, so the absence of those calls is
-- the behaviour under test, not an implementation detail.
--
-- Counted calls, not the live trace count: a removeall+add pair leaves the count at 1,
-- exactly as never touching it does, so a count cannot tell them apart.
print('\nper-frame repaint is in place, with a yield (real code)')
local gh = fftsa.sg_graph
local ad0, rm0 = (OBJ[gh].adds or 0), (OBJ[gh].removes or 0)
local dl0 = DELAYS
local pin0 = (OBJ[gh].pins or 0)
-- Snapshotted, not compared against zero: sg_bind() calls select and drawstyle when the
-- marker trace goes on or off, so only the change ACROSS A FRAME says anything.
local sel0 = (OBJ[gh].selects or 0)
local st0 = (OBJ[gh].scaletraces or 0)
local ds0 = (OBJ[gh].drawstyles or 0)
fftsa.frame_body()
-- The frame detaches nothing and attaches nothing: the refill rewrites the buffer the
-- graph already holds, so adds and removes must both come back unmoved. Either of them
-- moving is a regression into per-point churn, which is what these numbers guard.
check('the frame does not detach the trace', (OBJ[gh].removes or 0) == rm0,
      'removes=' .. tostring(OBJ[gh].removes) .. ' was ' .. tostring(rm0))
check('nor re-attach it', (OBJ[gh].adds or 0) == ad0,
      'adds=' .. tostring(OBJ[gh].adds) .. ' was ' .. tostring(ad0))
check('nor hide it', (OBJ[gh].hides or 0) == 0,
      'hides=' .. tostring(OBJ[gh].hides))
check('the trace stays attached throughout', OBJ[gh].traces == 1,
      'traces=' .. tostring(OBJ[gh].traces))
check('and the frame yields exactly once for the paint', DELAYS == dl0 + 1,
      'delays=' .. DELAYS .. ' was ' .. dl0)

-- NO GRAPH CALL AT ALL. The clear is the notify, so a frame touches nothing on the
-- widget -- and that is what keeps the axes still. Every synchronous graph call in a
-- frame repaints the whole widget including its own axis label text: measured at 8.5 ms
-- for a removeall and add per frame, and a visible flicker on the glass.
check('and an unlocked frame makes no graph call whatsoever', (function()
  local o = OBJ[gh]
  return (o.pins or 0) == pin0 and (o.selects or 0) == sel0
         and (o.scaletraces or 0) == st0 and (o.drawstyles or 0) == ds0,
         string.format('pins %d/%d selects %d/%d scaletrace %d/%d drawstyle %d/%d',
                       (o.pins or 0), pin0, (o.selects or 0), sel0,
                       (o.scaletraces or 0), st0, (o.drawstyles or 0), ds0)
end)())
-- The lock is ON by default and the frame above still made no graph call, which is the
-- point of the event-driven design: the cost is paid per gesture, not per frame.
check('and that holds with the view lock on, which is the default',
      fftsa.sg_lock == true and (fftsa.sg_ev or 0) == 0,
      'lock=' .. tostring(fftsa.sg_lock) .. ' ev=' .. tostring(fftsa.sg_ev))

-- The yield is the only thing feeding the display task, so a zero or missing
-- one is a silent regression into the jumpy behaviour. Assert the value too.
check('the yield is the configured amount', fftsa.sg_yield > 0.005
      and fftsa.sg_yield < 0.1, tostring(fftsa.sg_yield))

-- ---------- settling a gesture, and the two icon buttons ----------
-- The graph pans and zooms on touch and the firmware offers no way to refuse it:
-- display.setstate answers event 1717 for STATE_DISABLE and STATE_READONLY on a Graph. So a
-- gesture is settled after the fact, from inside a frame -- which puts two things under
-- test here that nothing else covers: that an untouched view writes no axis at all, and
-- that the write lands outside the refill window.
print('\nsettling a gesture, and the icon buttons (real code)')
local function img_children(scr)
  local t = {}
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == scr and o.type == display.OBJ_IMAGE then
      t[o.image] = o
    end
  end
  return t
end

check('the loadimage names are three distinct non-empty strings',
      fftsa.img_lock_c ~= nil and fftsa.img_lock_o ~= nil and fftsa.img_cog ~= nil
      and fftsa.img_lock_c ~= fftsa.img_lock_o
      and fftsa.img_lock_c ~= fftsa.img_cog and fftsa.img_lock_o ~= fftsa.img_cog,
      tostring(fftsa.img_lock_c) .. ' ' .. tostring(fftsa.img_lock_o) .. ' '
      .. tostring(fftsa.img_cog))
check('both buttons exist on the spectrum screen',
      fftsa.lockbtn ~= nil and fftsa.optbtn ~= nil
      and OBJ[fftsa.lockbtn].parent == fftsa.sg_scr
      and OBJ[fftsa.optbtn].parent == fftsa.sg_scr)
-- A 60 px face cannot hold a word, and a label under a transparent icon shows through
-- it, so the design is a blank button with the icon as its only marking.
check('with blank faces, because the icon is the whole label',
      OBJ[fftsa.lockbtn].label == ' ' and OBJ[fftsa.optbtn].label == ' ',
      '[' .. tostring(OBJ[fftsa.lockbtn].label) .. '] ['
      .. tostring(OBJ[fftsa.optbtn].label) .. ']')
check('side by side on the peak-table row, inside the 800 px panel',
      OBJ[fftsa.lockbtn].x == fftsa.btn_lock_x and OBJ[fftsa.optbtn].x == fftsa.btn_opt_x
      and OBJ[fftsa.lockbtn].y == fftsa.btn_y and OBJ[fftsa.optbtn].y == fftsa.btn_y
      and fftsa.btn_lock_x + fftsa.btn_lock_w <= fftsa.btn_opt_x
      and fftsa.btn_opt_x + fftsa.btn_opt_w <= 800)
check('Lock presses toggle_lock and the cog opens the options form', (function()
  local l = display.events[fftsa.lockbtn][display.EVENT_PRESS]
  local o = display.events[fftsa.optbtn][display.EVENT_PRESS]
  return string.find(l, 'toggle_lock', 1, true) ~= nil
         and string.find(o, 'fftsa.options', 1, true) ~= nil, l .. ' | ' .. o
end)())
check('all three icons were created, as children of the spectrum screen', (function()
  local im = img_children(fftsa.sg_scr)
  return im[fftsa.img_lock_c] ~= nil and im[fftsa.img_lock_o] ~= nil
         and im[fftsa.img_cog] ~= nil
end)())
check('each icon centred on its button', (function()
  local im = img_children(fftsa.sg_scr)
  local lx = fftsa.btn_lock_x + math.floor((fftsa.btn_lock_w - fftsa.lock_img_w) / 2)
  local ly = fftsa.btn_y + math.floor((fftsa.btn_h - fftsa.lock_img_h) / 2)
  local ox = fftsa.btn_opt_x + math.floor((fftsa.btn_opt_w - fftsa.cog_img_w) / 2)
  local c, o, g = im[fftsa.img_lock_c], im[fftsa.img_lock_o], im[fftsa.img_cog]
  return c.x == lx and c.y == ly and o.x == lx and o.y == ly and g.x == ox,
         string.format('closed %d,%d open %d,%d cog %d, wanted %d,%d and %d',
                       c.x, c.y, o.x, o.y, g.x, lx, ly, ox)
end)())
-- The state on the glass is which padlock is visible, so exactly one of the pair can be.
check('locked by default, showing the closed padlock and only that one',
      fftsa.sg_lock == true and OBJ[fftsa.lockimg_c].hidden == false
      and OBJ[fftsa.lockimg_o].hidden == true,
      'lock=' .. tostring(fftsa.sg_lock) .. ' closed hidden='
      .. tostring(OBJ[fftsa.lockimg_c].hidden) .. ' open hidden='
      .. tostring(OBJ[fftsa.lockimg_o].hidden))
check('and the graph reports its own pan and zoom, which is what the lock runs on',
      display.events[gh] ~= nil
      and display.events[gh][display.EVENT_SCALE] ~= nil
      and string.find(display.events[gh][display.EVENT_SCALE], 'sg_ev', 1, true) ~= nil,
      tostring(display.events[gh] and display.events[gh][display.EVENT_SCALE]))

local wx0, wx1 = OBJ[gh].xmin, OBJ[gh].xmax
local wy0, wy1 = OBJ[gh].ymin, OBJ[gh].ymax
-- A pan, as the firmware delivers it: the limits move AND EVENT_SCALE fires. Moving the
-- limits without the fire is not a thing the widget does, and a test that did only that
-- would be asserting against a mechanism the app cannot see.
local function drag_axes()
  OBJ[gh].xmin, OBJ[gh].xmax = 12345, 23456
  OBJ[gh].ymin, OBJ[gh].ymax = -77, -33
  fftsa.sg_ev = (fftsa.sg_ev or 0) + 10      -- about ten fires a drag, measured
end
-- The lock and the icons act on a tick, not on every frame, and os.clock() barely moves
-- inside this suite -- so a test that wants the tick to fire has to say so. Both clocks:
-- the gesture check and the icon re-assert run on their own periods.
local function tick_due()
  fftsa.sg_tick_last  = nil
  fftsa.sg_scale_last = nil
end

-- A gesture is adopted only once the axis has STOPPED moving, so a drag that has ended
-- takes two checks: the first records the pair it read, the second finds it unchanged and
-- adopts. That is what the real tick does while a finger rests, and it is why checking
-- often does not cost a retune per check.
local function settle_gesture()
  local i
  for i = 1, 2 do
    fftsa.sg_ev = 1
    tick_due()
    fftsa.frame_body()
  end
end

-- The frame-rate requirement, and the whole reason the lock is event-driven: a pin costs
-- 60 ms an axis and the frame has about 1 ms of headroom at 512 samples, so a locked view
-- nobody has touched must make no graph write whatsoever. This is the check that fails if
-- the lock ever goes back to re-asserting the limits every frame.
local pinq, ypinq = (OBJ[gh].pins or 0), (OBJ[gh].ypins or 0)
fftsa.sg_ev = 0
tick_due()
fftsa.frame_body()
tick_due()
fftsa.frame_body()
check('three locked ticks on an untouched view write no limit at all',
      (OBJ[gh].pins or 0) == pinq and (OBJ[gh].ypins or 0) == ypinq,
      string.format('pins %d/%d ypins %d/%d', (OBJ[gh].pins or 0), pinq,
                    (OBJ[gh].ypins or 0), ypinq))
-- And the fire count is what makes that free. Asserted through the READ counters, not just
-- the return value: the moved-test alone would also write no axis on an untouched view, so
-- a check that looked only at the pins would pass with the gate deleted. What only the gate
-- does is skip the two read-backs.
check('and an unfired tick does not even read the axes', (function()
  local xr, yr = (OBJ[gh].xreads or 0), (OBJ[gh].yreads or 0)
  fftsa.sg_ev = 0
  local idle = fftsa.sg_scale_check()
  local xr1, yr1 = (OBJ[gh].xreads or 0), (OBJ[gh].yreads or 0)
  fftsa.sg_ev = 1                            -- and a fired one does read, or the gate is stuck
  fftsa.sg_scale_check()
  return idle == false and xr1 == xr and yr1 == yr
         and (OBJ[gh].xreads or 0) > xr1 and (OBJ[gh].yreads or 0) > yr1,
         string.format('idle=%s reads %d/%d then %d/%d, after a fire %d/%d',
                       tostring(idle), xr1, yr1, xr, yr,
                       (OBJ[gh].xreads or 0), (OBJ[gh].yreads or 0))
end)())

local pin2, ypin2 = (OBJ[gh].pins or 0), (OBJ[gh].ypins or 0)
local lockflo, lockfhi = fftsa.flo, fftsa.fhi
tick_due()
drag_axes()
fftsa.frame_body()
check('a locked tick restores the window a reported pan moved',
      OBJ[gh].xmin == wx0 and OBJ[gh].xmax == wx1
      and OBJ[gh].ymin == wy0 and OBJ[gh].ymax == wy1,
      string.format('x %s..%s y %s..%s, wanted %s..%s and %s..%s',
                    tostring(OBJ[gh].xmin), tostring(OBJ[gh].xmax),
                    tostring(OBJ[gh].ymin), tostring(OBJ[gh].ymax),
                    tostring(wx0), tostring(wx1), tostring(wy0), tostring(wy1)))
-- The safety property of the closed padlock: it restores, it never adopts. A locked gesture
-- that reached fftsa.flo/fhi would retune the hardware from a brushed screen.
check('and a locked gesture leaves the FFT range alone',
      fftsa.flo == lockflo and fftsa.fhi == lockfhi
      and fftsa.retune_pending == false,
      string.format('%g..%g was %g..%g, pending=%s', fftsa.flo, fftsa.fhi,
                    lockflo, lockfhi, tostring(fftsa.retune_pending)))
check('writing each axis exactly once', (OBJ[gh].pins or 0) == pin2 + 1
      and (OBJ[gh].ypins or 0) == ypin2 + 1,
      string.format('pins %d/%d ypins %d/%d', (OBJ[gh].pins or 0), pin2,
                    (OBJ[gh].ypins or 0), ypin2))
-- A pin between the clear and the last write would repaint a half-filled trace, which is
-- the blank-plot window the frame is built to keep short.
check('and the pin lands after the last write, never inside the refill window',
      OBJ[gh].pin_at_writes == WRITES and WRITES > CLEAR_AT_WRITES,
      'pin at ' .. tostring(OBJ[gh].pin_at_writes) .. ' writes, frame ended at '
      .. tostring(WRITES) .. ', cleared at ' .. tostring(CLEAR_AT_WRITES))
check('and the fire count is consumed, so the next frame is free again',
      fftsa.sg_ev == 0, tostring(fftsa.sg_ev))

-- The echo. Our own write fires EVENT_SCALE too, asynchronously, so fires arrive after a
-- restore with nothing having moved. They need no special case: the read-back answers
-- with the limits we just wrote, so there is nothing to write again. Acting on the fire
-- alone would pin, fire, and never stop.
check('fires with nothing moved write nothing, however many arrive', (function()
  local p, yp = (OBJ[gh].pins or 0), (OBJ[gh].ypins or 0)
  local i
  for i = 1, 7 do                      -- seven is what ten pin calls produced
    fftsa.sg_ev = (fftsa.sg_ev or 0) + 1
    tick_due()
    fftsa.frame_body()
  end
  return (OBJ[gh].pins or 0) == p and (OBJ[gh].ypins or 0) == yp
         and fftsa.sg_ev == 0,
         string.format('pins %d/%d ypins %d/%d ev=%s', (OBJ[gh].pins or 0), p,
                       (OBJ[gh].ypins or 0), yp, tostring(fftsa.sg_ev))
end)())
-- Only the axis that moved. Each write repaints the widget, so a Y pin for an X-only pan
-- is a second repaint for nothing.
check('a pan on X alone writes X alone', (function()
  local p, yp = (OBJ[gh].pins or 0), (OBJ[gh].ypins or 0)
  OBJ[gh].xmin = wx0 + (wx1 - wx0) * 0.25
  fftsa.sg_ev = 1
  tick_due()
  fftsa.frame_body()
  return (OBJ[gh].pins or 0) == p + 1 and (OBJ[gh].ypins or 0) == yp
         and OBJ[gh].xmin == wx0,
         string.format('pins %d/%d ypins %d/%d xmin=%s', (OBJ[gh].pins or 0), p,
                       (OBJ[gh].ypins or 0), yp, tostring(OBJ[gh].xmin))
end)())
-- THE F SAYS WHETHER THE FAST PATH IS CARRYING THE FRAME, and it is a diagnostic as much as a
-- label: a frame rate that dips for a second or two says nothing about why on its own, and an F
-- that goes with the dip says the path dropped while an F that stays says the time went
-- somewhere else. It must therefore follow px.state exactly, and absent nl must read as not
-- fast rather than raising -- the app ran without the module for its whole life before this.
check('the settings line carries an F only while the pixel path is engaged', (function()
  local keepnl = fftsa.nl
  local got = {}
  fftsa.nl = { px = { state = 'on' } }
  got.on = fftsa.sg_fast_text()
  local line = fftsa.sg_xunit_text()
  fftsa.nl.px.state = 'seek'
  got.seek = fftsa.sg_fast_text()
  fftsa.nl.px.state = 'off'
  got.off = fftsa.sg_fast_text()
  fftsa.nl = nil
  got.nonl = fftsa.sg_fast_text()
  fftsa.nl = { }
  got.nopx = fftsa.sg_fast_text()
  fftsa.nl = keepnl
  return got.on == 'F ' and got.seek == '' and got.off == '' and got.nonl == ''
         and got.nopx == '' and string.sub(line, 1, 2) == 'F ',
         string.format('on=%q seek=%q off=%q no-nl=%q no-px=%q line=%q', got.on, got.seek,
                       got.off, got.nonl, got.nopx, string.sub(line, 1, 12))
end)())

-- THE PIXEL PATH IS ARMED ON EVERY MODEL, AND THE SEARCH AND DRAW SIDES ASK THE SAME QUESTION.
--
-- It used to be off on a DMM7510, because the heap search refused there every frame for the
-- life of the session and refusing is not free. Two things changed that.
--
-- The route no longer searches the heap. It reads the firmware's static buffer-subscriber
-- table, and the DMM7510 has one: in its own display payload at 0x005189C8, with the name,
-- graph and routing pointer at the same +0x08, +0x34 and +0x40, the same 0x407F graph-trace
-- kind, and the same eight trace and widget offsets. It needs a different search window and
-- nothing else, and if that window is wrong on some build the route refuses once and says so
-- on the About page.
--
-- And the exclusion was not actually being honoured. The draw side asked sg_pix_armed; the two
-- search call sites asked sg_pix alone -- so a stock 7510 ran the whole search, could reach
-- state 'on', and never drew. sg_fast_text shows the F on state alone, so the bottom line
-- would have claimed a fast path the frame was not using. A false F is worse than no F: it is
-- the one indicator the manual tells a user to report by.
--
-- So this now pins the opposite policy, and the knob still switches the whole thing off.
check('the pixel path is armed on every model, and the knob still switches it off', (function()
  local keepm, keepany, keeppix = fftsa.model_str, fftsa.sg_pix_any, fftsa.sg_pix
  local function armed(model, any, pix)
    fftsa.model_str, fftsa.sg_pix_any, fftsa.sg_pix = model, any, pix
    return fftsa.sg_pix_armed()
  end
  local on6500 = armed('DMM6500', false, true)
  local on7510 = armed('DMM7510', false, true)
  local forced = armed('DMM7510', true, true)
  local offknob = armed('DMM6500', true, false)
  fftsa.model_str, fftsa.sg_pix_any, fftsa.sg_pix = keepm, keepany, keeppix
  return on6500 == true and on7510 == true and forced == true and offknob == false,
         string.format('6500=%s 7510=%s forced=%s knob off=%s', tostring(on6500),
                       tostring(on7510), tostring(forced), tostring(offknob))
end)())

-- THE POINTER HUNT RUNS FROM THE HALF OF THE FRAME THAT ACTUALLY RUNS.
--
-- When the path is engaged, sg_pix_draw does the work and px_try's engaged arm is never
-- reached -- so a hook placed there never ran at all. Measured on the glass at 9.11: px.state
-- 'on' with the hunt armed and its hit table still nil after twenty seconds of frames, and it
-- had to be driven by hand over the socket to get any data.
check('an armed pointer hunt is reached from the engaged frame', (function()
  local keepnl = fftsa.nl
  local hunts = 0
  local px = { state = 'on', lo = 1024, hi = 2048, nrec = 8, stride = 56 }
  fftsa.nl = { px = px, PX_PTRHUNT = true, px_restart = function() end,
               px_frame = function() return 0 end,
               px_ptrhunt = function() hunts = hunts + 1 end }
  local ok, err = pcall(fftsa.sg_pix_draw, { -50 }, { 100 }, 1, 'TB')
  fftsa.nl = keepnl
  if not ok then return false, 'raised: ' .. tostring(err) end
  return hunts == 1, string.format('%d hunt slice(s) from one engaged frame', hunts)
end)())

-- A MOVED AXIS DROPS THE PIXEL PATH, both axes, lock or no lock.
--
-- The path writes plot columns and y pixels worked out from the axis as it stood when the map
-- was fitted. An axis that has moved makes every one of them wrong, and unlocked the settle
-- deliberately waits for the finger to stop -- so without this every frame of a drag is drawn
-- against an axis that is no longer there. The cost of dropping it is the hold and a re-map
-- from the cached geometry.
-- native_link is not one of this suite's modules, so the link is stubbed down to what
-- sg_pix_stop actually uses. What is under test is this module's side of the contract: that a
-- settled gesture reaches px_restart with a reason. The far side -- what px_restart then does
-- to the map and the hold -- is test_nl_reattach's.
check('a gesture on either axis drops the pixel path', (function()
  local keepnl = fftsa.nl
  local px = { state = 'on' }
  fftsa.nl = { px = px, px_restart = function(why)
    px.state, px.why = 'idle', why
    return nil
  end }
  -- A SEARCHING PATH IS NOT DROPPED BY A GESTURE, which is the half that cost the time: a
  -- moved axis invalidates pixels already written, and a path that has not engaged has written
  -- none. Dropping it there threw away the ladder, its cursor and its cache retries.
  local seeking = { state = 'seek' }
  local hit = false
  fftsa.nl = { px = seeking, px_restart = function() hit = true return nil end }
  OBJ[gh].xmin = wx0 + (wx1 - wx0) * 0.4
  fftsa.sg_ev = 1
  tick_due()
  fftsa.frame_body()
  local kept = (hit == false and seeking.state == 'seek')
  fftsa.nl = { px = px, px_restart = function(why)
    px.state, px.why = 'idle', why
    return nil
  end }
  local function panned(field, to)
    px.state, px.why = 'on', nil
    OBJ[gh][field] = to
    fftsa.sg_ev = 1
    tick_due()
    fftsa.frame_body()
    return px.state, px.why
  end
  local okx, xs, xw = pcall(panned, 'xmin', wx0 + (wx1 - wx0) * 0.25)
  local oky, ys, yw = pcall(panned, 'ymin', fftsa.sg_dbmin + 20)
  fftsa.nl = keepnl
  if not okx then return false, 'x raised: ' .. tostring(xs) end
  if not oky then return false, 'y raised: ' .. tostring(ys) end
  return xs ~= 'on' and ys ~= 'on' and kept
         and string.find(tostring(xw), 'frequency axis moved', 1, true) ~= nil
         and string.find(tostring(yw), 'dB axis moved', 1, true) ~= nil,
         string.format('x -> %s (%s), y -> %s (%s), a seeking path survived=%s',
                       tostring(xs), tostring(xw), tostring(ys), tostring(yw), tostring(kept))
end)())

-- The tolerance has to survive a narrow window a long way from DC. A span-relative test
-- alone goes to nothing there: Start 498999.9 / Stop 499010 is a 10.1 Hz span on 499 kHz
-- endpoints, reachable from the form, where the rounding on an endpoint is larger than
-- the whole span and the lock would write on every tick for ever.
check('a limit counts as moved only past the tolerance, span or endpoint', (function()
  local span, want = 10.1, 499010
  local eps = want * 1.2e-7            -- about a float32 step at that magnitude
  local rounding = fftsa.sg_moved(want + eps, want, span)
  local real = fftsa.sg_moved(want + span * 0.5, want, span)
  -- and a pixel of pan on a wide span is still a pan
  local pixel = fftsa.sg_moved(50000 / fftsa.sg_plotpx, 0, 50000)
  return rounding == false and real == true and pixel == true,
         string.format('rounding=%s realpan=%s pixel=%s', tostring(rounding),
                       tostring(real), tostring(pixel))
end)())
check('and a nil read-back is treated as moved, so the lock is never silently dead',
      fftsa.sg_moved(nil, 0, 50000) == false and (function()
        local g = fftsa.sg_graph
        local saved = display.events[g]
        display.events[g] = nil          -- read-back answers nil now
        local p = (OBJ[g].pins or 0)
        fftsa.sg_ev = 1
        local wrote = fftsa.sg_settle()
        display.events[g] = saved
        return wrote == true and (OBJ[g].pins or 0) == p + 1
      end)())

-- Both of scalex's returns are documented optional. A firmware that answered the lower
-- limit alone would leave a left-anchored zoom -- which moves only the upper one --
-- entirely invisible to the lock, so a nil in either position has to count as moved.
check('a read-back that answers one limit is treated as moved, not as unmoved', (function()
  local real = display.graph.scalex
  local p0 = (OBJ[gh].pins or 0)
  display.graph.scalex = function(g, ...)
    if arg[3] == nil then return OBJ[g].xmin end       -- min only, max absent
    return real(g, unpack(arg))
  end
  OBJ[gh].xmax = wx0 + (wx1 - wx0) * 0.75              -- a zoom anchored at the left
  fftsa.sg_ev = 1
  local ok, wrote = pcall(fftsa.sg_settle)
  display.graph.scalex = real
  if not ok then return false, 'raised: ' .. tostring(wrote) end
  return wrote == true and (OBJ[gh].pins or 0) == p0 + 1 and OBJ[gh].xmax == wx1,
         string.format('wrote=%s pins %d/%d xmax=%s', tostring(wrote),
                       (OBJ[gh].pins or 0), p0, tostring(OBJ[gh].xmax))
end)())
-- An axis of no height has nothing to measure a move against, and a zero scale makes
-- every difference exceed the tolerance -- a 60 ms write on every gesture for ever.
check('a zero-height axis is not a permanent write', (function()
  return fftsa.sg_moved(1e-9, 0, 0) == false and fftsa.sg_moved(5, 0, 0) == false
end)())
-- sg_bind re-asserts the pins because removeall and add may reset what the object
-- carries. The report registration sits in the same position, and sg_rebind() reaches
-- sg_bind from the failed-frame path -- so one raised frame must not cost the settle.
--
-- In both lock states, because the report is not the lock's: the dB axis is restored either
-- way and an unlocked frequency gesture has to be read before it can be adopted. A
-- registration tied to the lock leaves the feature dead after an unlocked relaunch.
check('sg_bind re-registers the pan report whatever the lock says', (function()
  local was = fftsa.sg_lock
  local function rebound(lock)
    fftsa.sg_lock = lock
    display.events[gh] = nil                           -- as a reset object would look
    fftsa.sg_bind()
    return display.events[gh] ~= nil
           and display.events[gh][display.EVENT_SCALE] ~= nil
  end
  local on, off = rebound(true), rebound(false)
  fftsa.sg_lock = was
  return on and off, 'locked=' .. tostring(on) .. ' unlocked=' .. tostring(off)
end)())

check('a press unlocks it', fftsa.toggle_lock() == false and fftsa.sg_lock == false)
check('and shows the open padlock again',
      OBJ[fftsa.lockimg_o].hidden == false and OBJ[fftsa.lockimg_c].hidden == true)

-- ---------- unlocked, where the span follows the axis ----------
-- The span sets the sample rate, the bin width and the peak search window, so a check
-- down here that left it moved would rewrite the premise of every later one in the file.
-- Put back through fftsa.apply() at the end of the section, not by assignment.
-- Set here rather than inherited: the premise of this section is a span the FORM can
-- reproduce, and opt_flo clamps at fftsa.flomin, so a start frequency an earlier check left
-- below it comes back raised through options_apply() and reads as a gesture that moved.
fftsa.flo, fftsa.fhi = fftsa.flomin, 50000
fftsa.apply()
local SPAN_LO, SPAN_HI = fftsa.flo, fftsa.fhi
local RATE0 = dmm.digitize.samplerate

-- Restored whatever the lock says. Gated on the lock, a dragged dB axis would stay where
-- the finger dropped it with Apply the only way back -- and unlike the frequency axis
-- there is no setting behind it for the gesture to be asking for.
check('an unlocked tick still restores the dB axis', (function()
  local p, yp = (OBJ[gh].pins or 0), (OBJ[gh].ypins or 0)
  OBJ[gh].ymin, OBJ[gh].ymax = -77, -33
  fftsa.sg_ev = 1
  tick_due()
  fftsa.frame_body()
  return OBJ[gh].ymin == fftsa.sg_dbmin and OBJ[gh].ymax == fftsa.sg_dbmax
         and (OBJ[gh].ypins or 0) == yp + 1 and (OBJ[gh].pins or 0) == p,
         string.format('y %s..%s ypins %d/%d, and X must not move: pins %d/%d',
                       tostring(OBJ[gh].ymin), tostring(OBJ[gh].ymax),
                       (OBJ[gh].ypins or 0), yp, (OBJ[gh].pins or 0), p)
end)())

-- The feature: unlocked, the axis wins and the analyser retunes to it. A pan inside the
-- rate in force is the cheap case -- those bins are captured already, so it costs one axis
-- write and a settings line and no capture at all.
check('an unlocked pan retunes the FFT to the range on the glass', (function()
  OBJ[gh].xmin, OBJ[gh].xmax = 12000, 40000
  settle_gesture()
  local wlo, whi = fftsa.sg_xwant()
  return fftsa.flo == 12000 and fftsa.fhi == 40000
         and fftsa.sg_flo_hz == 12000 and fftsa.sg_fhi_hz == 40000
         and near(OBJ[gh].xmin, wlo, 1e-9) and near(OBJ[gh].xmax, whi, 1e-9),
         string.format('flo/fhi %g/%g sg %g/%g axis %g..%g', fftsa.flo, fftsa.fhi,
                       fftsa.sg_flo_hz, fftsa.sg_fhi_hz, OBJ[gh].xmin, OBJ[gh].xmax)
end)())
check('and asks for no re-plan, the rate in force already covering it',
      fftsa.retune_pending == false and dmm.digitize.samplerate == RATE0,
      'pending=' .. tostring(fftsa.retune_pending) .. ' rate='
      .. tostring(dmm.digitize.samplerate) .. '/' .. tostring(RATE0))
-- The rate ladder is the whole of it: a stop the rate in force already covers changes which
-- bins are plotted and nothing else, while one needing a different rate -- in either
-- direction -- needs the digitizer re-planned. Asked of plan_changed directly, which is
-- pure, where provoking it through a frame would pay for a capture to assert an arithmetic
-- answer.
check('a re-plan is asked for only when the stop crosses the rate ladder', (function()
  local lo0, hi0 = fftsa.flo, fftsa.fhi
  fftsa.flo, fftsa.fhi = 10, 50000
  local samerate = fftsa.plan_changed(49000)     -- inside 100 kS/s
  local up = fftsa.plan_changed(120000)          -- needs 500 kS/s
  local down = fftsa.plan_changed(4000)          -- drops to 25 kS/s for the finer bin
  fftsa.flo, fftsa.fhi = lo0, hi0
  return samerate == false and up == true and down == true,
         string.format('49k=%s 120k=%s 4k=%s', tostring(samerate), tostring(up),
                       tostring(down))
end)())
-- The form is the other half of "the range of the FFT". A gesture the Options fields never
-- heard about would be undone by the next Apply, silently and a second later.
check('Options opens on the range the gesture set', (function()
  fftsa.options()
  local lo, hi = fftsa.getval(fftsa.opt_flo), fftsa.getval(fftsa.opt_fhi)
  fftsa.options_cancel()
  return lo == 12000 and hi == 40000,
         'the form reads ' .. tostring(lo) .. '..' .. tostring(hi)
end)())
-- One clamp, two callers. A copy of the rule inside options_span is a second rule free to
-- drift from this one, and then the form offers a range a gesture cannot reach or the other
-- way about. Only pairs the form itself can hold: a negative field is not a span, and
-- options_span keeps what is in force for one rather than clamping it.
check('the form and a gesture clamp through the same function', (function()
  local cases = {{0, 9e9}, {400000, 300000}, {10, 50000}, {1, 1}}
  local lo0, hi0 = fftsa.getval(fftsa.opt_flo), fftsa.getval(fftsa.opt_fhi)
  local bad, i = nil, nil
  for i = 1, table.getn(cases) do
    local lo, hi = cases[i][1], cases[i][2]
    local clo, chi = fftsa.span_clamp(lo, hi)
    fftsa.setval(fftsa.opt_flo, lo)
    fftsa.setval(fftsa.opt_fhi, hi)
    local flo, fhi = fftsa.options_span()
    if flo ~= clo or fhi ~= chi then
      bad = string.format('%g..%g: form said %g..%g, the clamp said %g..%g',
                          lo, hi, flo, fhi, clo, chi)
    end
  end
  fftsa.setval(fftsa.opt_flo, lo0)
  fftsa.setval(fftsa.opt_fhi, hi0)
  return bad == nil, bad
end)())
-- And the clamp agrees with the FIELDS, not merely with itself. fftsa.options() writes
-- fftsa.flo and fftsa.fhi straight into the two edit objects, so a clamp that can return a
-- value outside a field's declared range hands the firmware one the field would refuse --
-- reachable from a pinch high up the span, where the start can land above the Start
-- field's own ceiling.
-- Swept, not sampled: every pair drawn from the values either limit can be interesting at --
-- each field's floor and ceiling, one either side of each, zero, negative, reversed and
-- absurd. 400 pairs of pure arithmetic, which is cheaper than choosing seven and hoping.
check('every clamped span is a pair the two fields would accept', (function()
  local lof, hif = OBJ[fftsa.opt_flo], OBJ[fftsa.opt_fhi]
  if lof.vmin == nil or hif.vmax == nil then return false, 'the fields declared no range' end
  -- NaN and both infinities are in the list on purpose: the postcondition is meant to hold
  -- for any two numbers, and NaN is the one input that defeats a clamp written as
  -- comparisons -- it would come out neither in range nor ordered.
  local nan = 0 / 0
  if nan == nan then return false, 'this host does not produce a NaN from 0/0' end
  local vals = {nan, -1 / 0, 1 / 0, -1e9, -1000, -1, 0, 1, 9, 10, 11, 1999, 2000, 2001,
                49999, 50000, 498999, 499000, 499001, 499999, 500000, 500001, 1e9}
  local n, bad, i, j = table.getn(vals), nil, nil, nil
  for i = 1, n do
    for j = 1, n do
      local lo, hi = fftsa.span_clamp(vals[i], vals[j])
      -- Asserted as POSITIVES. Written the other way round -- "fails if lo < vmin or ..." --
      -- a NaN result makes every one of those comparisons false and the test agrees with
      -- the defect it exists to catch. fftsa.sg_update has the same note for the same reason.
      local ok = lo >= lof.vmin and lo <= lof.vmax
                 and hi >= hif.vmin and hi <= hif.vmax and lo < hi
      if not ok and bad == nil then
        bad = string.format('%s..%s clamped to %s..%s; fields take %g..%g and %g..%g',
                            tostring(vals[i]), tostring(vals[j]), tostring(lo), tostring(hi),
                            lof.vmin, lof.vmax, hif.vmin, hif.vmax)
      end
    end
  end
  return bad == nil, bad or string.format('%d pairs', n * n)
end)())
-- Our own pin fires EVENT_SCALE as well, so fires keep arriving after an adoption. The
-- read-back answering with the limits just written is what stops this being an
-- adopt-fire-adopt loop walking the span away from where the finger left it.
check('the fires an adoption causes adopt nothing further', (function()
  local lo, hi, p = fftsa.flo, fftsa.fhi, (OBJ[gh].pins or 0)
  local i
  for i = 1, 5 do
    fftsa.sg_ev = 1
    tick_due()
    fftsa.frame_body()
  end
  return fftsa.flo == lo and fftsa.fhi == hi and (OBJ[gh].pins or 0) == p,
         string.format('span %g/%g was %g/%g, pins %d/%d', fftsa.flo, fftsa.fhi,
                       lo, hi, (OBJ[gh].pins or 0), p)
end)())
-- A widget limit is a float and an Options field is not. Unrounded, the form would show one
-- number and re-apply another, losing the gesture's span at the next Apply.
check('an adopted span is whole hertz, whatever the widget reports', (function()
  OBJ[gh].xmin, OBJ[gh].xmax = 9000.4, 33000.6
  settle_gesture()
  return fftsa.flo == 9000 and fftsa.fhi == 33001,
         string.format('%s..%s, wanted 9000..33001', tostring(fftsa.flo),
                       tostring(fftsa.fhi))
end)())

-- A gesture can ask for anything: below DC, past the fastest rate's Nyquist, or narrower
-- than a bin. What it gets comes from fftsa.span_clamp, the function the Options form goes
-- through too, so a gesture cannot reach a range the form could not.
--
-- A pan is NOT told from a pinch: both are two limits to be snapped into range. So a drag
-- that runs off an end NARROWS the span rather than carrying it along -- that edge sticks
-- and the other keeps coming in. Carrying the span would mean answering a pinch with a span
-- nobody asked for, since the two gestures are indistinguishable from the limits alone.
check('a drag below DC snaps the start up and keeps the stop it dragged to', (function()
  local span = fftsa.fhi - fftsa.flo
  OBJ[gh].xmin, OBJ[gh].xmax = -9000, span - 9000
  settle_gesture()
  return fftsa.flo == fftsa.flomin and fftsa.fhi == span - 9000,
         string.format('%g..%g, wanted %g..%g', fftsa.flo, fftsa.fhi,
                       fftsa.flomin, span - 9000)
end)())
-- The same rule at the other end: the stop clamps and the start stays where it was dragged.
check('a zoom past the top clamps the stop and keeps the start', (function()
  OBJ[gh].xmin, OBJ[gh].xmax = 300000, 900000
  settle_gesture()
  return fftsa.flo == 300000 and fftsa.fhi == fftsa.fhi_max,
         string.format('%g..%g, wanted 300000..%g', fftsa.flo, fftsa.fhi, fftsa.fhi_max)
end)())
-- That zoom crossed the rate ladder, and a new rate means a new capture: fftsa.apply()
-- reconfigures the digitizer and reads one, which cannot happen inside a frame that is
-- already using the buffers. The flag is how the gesture reaches fftsa.frame().
check('a stop past the rate in force asks for a re-plan rather than taking one',
      fftsa.retune_pending == true, 'pending=' .. tostring(fftsa.retune_pending))
check('and fftsa.frame() installs it once, between frames', (function()
  local rate0 = dmm.digitize.samplerate
  fftsa.frame()
  local after, cleared = dmm.digitize.samplerate, (fftsa.retune_pending == false)
  fftsa.frame()                            -- and does not do it again
  return cleared and after ~= rate0 and after == fftsa.pick_fs(fftsa.fhi)
         and dmm.digitize.samplerate == after and fftsa.halted == false,
         string.format('rate %s -> %s, wanted %s; pending=%s halted=%s',
                       tostring(rate0), tostring(after),
                       tostring(fftsa.pick_fs(fftsa.fhi)),
                       tostring(fftsa.retune_pending), tostring(fftsa.halted))
end)())
-- Checking often is only affordable because a MOVING axis is not adopted. A finger still on
-- the glass fires EVENT_SCALE every check, and adopting each time would retune -- a whole
-- capture -- several times a drag. So a check records the pair it read and acts only when
-- the next one finds it unchanged.
check('a check while the axis is still moving records but does not adopt', (function()
  local lo0, hi0 = fftsa.flo, fftsa.fhi
  local p = (OBJ[gh].pins or 0)
  OBJ[gh].xmin, OBJ[gh].xmax = 100000, 200000
  fftsa.sg_ev = 1
  tick_due()
  fftsa.frame_body()                        -- one check: records, writes nothing
  local midlo, midhi, midp = fftsa.flo, fftsa.fhi, (OBJ[gh].pins or 0)
  OBJ[gh].xmin, OBJ[gh].xmax = 110000, 190000   -- the finger has moved again
  fftsa.sg_ev = 1
  tick_due()
  fftsa.frame_body()
  local movlo, movhi = fftsa.flo, fftsa.fhi
  settle_gesture()                          -- and now it has stopped
  return midlo == lo0 and midhi == hi0 and midp == p
         and movlo == lo0 and movhi == hi0
         and fftsa.flo == 110000 and fftsa.fhi == 190000,
         string.format('one check %g..%g, still moving %g..%g, stopped %g..%g',
                       midlo, midhi, movlo, movhi, fftsa.flo, fftsa.fhi)
end)())
-- Through apply(), because putting back only the numbers would leave the hardware
-- describing the gesture's span while every later check read the file's.
fftsa.flo, fftsa.fhi = SPAN_LO, SPAN_HI
fftsa.apply()
fftsa.retune_pending = false
check('the span is back where the rest of the file expects it, hardware included',
      fftsa.flo == SPAN_LO and fftsa.fhi == SPAN_HI
      and dmm.digitize.samplerate == RATE0,
      string.format('%g..%g rate %s/%s', fftsa.flo, fftsa.fhi,
                    tostring(dmm.digitize.samplerate), tostring(RATE0)))
-- Apply re-plans from the same fftsa.flo/fhi the gesture set, so a flag left set past one
-- buys a second identical apply on the next frame -- a visible hitch for nothing.
check('an Apply consumes a gesture still waiting to be re-planned', (function()
  fftsa.options()                          -- fills the form from the span in force
  fftsa.retune_pending = true
  local ok = fftsa.options_apply()
  return ok and fftsa.retune_pending == false
         and fftsa.flo == SPAN_LO and fftsa.fhi == SPAN_HI,
         string.format('ok=%s pending=%s span %g..%g', tostring(ok),
                       tostring(fftsa.retune_pending), fftsa.flo, fftsa.fhi)
end)())
-- apply() pins the axis BEFORE its capture, so the labels are right while it runs. It used
-- to pin again afterwards with the identical pair -- a second 60 ms write whose only purpose
-- was refreshing a text line, now 60 ms off every Apply and every retune.
--
-- The legend write that replaced it has to survive, and asserting "the text changed" would
-- not show that: the pin BEFORE the capture writes the legend too. What only the second
-- write can do is quote the MEASURED rate, so the measurement is forced somewhere the
-- nominal rate cannot reach. In the suite the mock's timestamps give exactly the nominal
-- rate, which is why an unforced test here proves nothing.
check('an Apply writes the frequency axis once and quotes the measured rate', (function()
  local realm = fftsa.measure_fs
  local p = (OBJ[gh].pins or 0)
  fftsa.measure_fs = function() return 80000 end         -- 78.12 Hz bins, not 97.66
  local ok, err = pcall(fftsa.apply)
  -- Both readings taken before the restoring apply below, which writes an axis of its own.
  local pins, t = (OBJ[gh].pins or 0), tostring(OBJ[fftsa.sg_xunit].text)
  fftsa.measure_fs = realm
  fftsa.apply()                                          -- back to the real rate
  if not ok then return false, 'raised: ' .. tostring(err) end
  return pins == p + 1 and string.find(t, '78.12', 1, true) ~= nil,
         string.format('pins %d/%d after the forced apply, legend [%s]', pins, p, t)
end)())
-- A re-planning gesture leaves the pin to apply(), so between them they write ONE axis. The
-- adopt must not pin when apply() is about to pin the identical pair a moment later: that is
-- a second 60 ms axis write for nothing.
check('a gesture that re-plans writes the frequency axis once, not twice', (function()
  local lo0, hi0 = fftsa.flo, fftsa.fhi
  local p = (OBJ[gh].pins or 0)
  OBJ[gh].xmin, OBJ[gh].xmax = 10, 120000    -- past the Nyquist of the rate in force
  settle_gesture()
  local afteradopt, pending = (OBJ[gh].pins or 0), fftsa.retune_pending
  fftsa.frame()                              -- services the re-plan
  local afterapply = (OBJ[gh].pins or 0)
  fftsa.flo, fftsa.fhi = lo0, hi0            -- back to what the rest of the file expects
  fftsa.apply()
  fftsa.retune_pending = false
  return pending == true and afteradopt == p and afterapply == p + 1
         and fftsa.flo == lo0 and fftsa.fhi == hi0,
         string.format('pins %d -> %d adopted -> %d applied, pending=%s',
                       p, afteradopt, afterapply, tostring(pending))
end)())
-- A failed Apply that changed the sample count left fftsa.halted set, and nothing clears
-- it but another Apply: the trace froze and the app looked dead until the operator went
-- back into Options and pressed Apply again. The count now goes back and apply() runs on
-- the pair that was in force a moment ago, so frames resume -- while the Apply is still
-- reported as failed, because the setting asked for did not take.
check('a failed Apply that changed the sample count reverts and keeps running', (function()
  local n0 = fftsa.n
  local i0 = fftsa.sample_to_idx(n0)
  local i1 = i0 + 1
  if i1 > table.getn(fftsa.sample_counts) then i1 = i0 - 1 end
  local real = fftsa.measure_fs
  -- Raises only while the NEW count is in force, so the revert's apply() gets through.
  fftsa.measure_fs = function(buf)
    if fftsa.n ~= n0 then error('forced', 0) end
    return real(buf)
  end
  display.setvalue(fftsa.opt_n, i1)
  local ok = fftsa.options_apply()
  fftsa.measure_fs = real
  local halted, n1, err = fftsa.halted, fftsa.n, tostring(fftsa.lasterr)
  display.setvalue(fftsa.opt_n, i0)
  fftsa.options_apply()                     -- back to what the rest of the file expects
  return ok == false and halted == false and n1 == n0
         and string.find(err, 'kept', 1, true) ~= nil,
         string.format('ok=%s halted=%s n=%s/%s err=%s', tostring(ok), tostring(halted),
                       tostring(n1), tostring(n0), err)
end)())
-- The settings line is cosmetic and both writers sit inside apply() AFTER the hardware is
-- configured, so nothing that builds it may raise: a rate that is not a number, a zero
-- sample count or a range index the labels do not hold would otherwise fail an Apply that
-- had already taken effect.
check('the settings line builders are total', (function()
  local cases = {
    function() return fftsa.sample_rate_text(nil) end,
    function() return fftsa.sample_rate_text('x') end,
    function() return fftsa.sample_rate_text(0 / 0) end,
    function() return fftsa.sample_rate_text(1 / 0) end,
    function() return fftsa.opt_info_text(nil, nil) end,
    function() return fftsa.opt_info_text(0, 0) end,
    function() return fftsa.opt_info_text('x', 'y') end,
    function() return fftsa.opt_info_text(1 / 0, 0) end,
    function()
      local n0 = fftsa.n
      fftsa.n = nil
      local ok, r = pcall(fftsa.sg_xunit_text)
      fftsa.n = n0
      if not ok then error(tostring(r), 0) end
      return r
    end,
  }
  local i, bad = nil, nil
  for i = 1, table.getn(cases) do
    local ok, r = pcall(cases[i])
    if not ok then
      bad = string.format('case %d raised: %s', i, tostring(r))
    elseif type(r) ~= 'string' then
      bad = string.format('case %d gave a %s', i, type(r))
    end
  end
  return bad == nil, bad or (table.getn(cases) .. ' cases, every one a string')
end)())
-- And the guard behind all of them: if building the line raises for a reason none of those
-- cases covers, an Apply whose hardware configuration succeeded must still report success.
check('an Apply survives a settings line that cannot be built', (function()
  local real = fftsa.sg_xunit_text
  fftsa.sg_xunit_text = function() error('forced', 0) end
  local ok = fftsa.options_apply()
  fftsa.sg_xunit_text = real
  local err = tostring(fftsa.lasterr)
  fftsa.options_apply()                     -- and the real line comes back
  return ok == true and string.find(err, 'settings line', 1, true) ~= nil,
         string.format('ok=%s err=%s', tostring(ok), err)
end)())
-- FRONT/REAR is a front-panel button the app does not own and cannot refuse. The pair not
-- selected is an open input, so a signal on the front with the switch on REAR reads as a
-- dead signal -- which on the trace alone is indistinguishable from a broken transform.
-- The line names the selection, and keeps naming it correctly when the button is pressed
-- with the app running.
check('the settings line names the terminal selection, last on the line', (function()
  local was = dmm.terminals
  dmm.terminals = dmm.TERMINALS_FRONT
  local front = fftsa.sg_xunit_text()
  dmm.terminals = dmm.TERMINALS_REAR
  local rear = fftsa.sg_xunit_text()
  dmm.terminals = nil                      -- an answer neither enum matches
  local unknown = fftsa.sg_xunit_text()
  dmm.terminals = was
  return string.sub(front, -5) == 'FRONT' and string.sub(rear, -4) == 'REAR'
         and string.sub(unknown, -5) == 'TERM?',
         string.format('[%s] / [%s] / [%s]', front, rear, unknown)
end)())
-- The rate is measured over a window of completed frames, and a host frame is sub-millisecond,
-- so the window has to be backdated to close at all. Without that every assertion below
-- passes on an empty string.
check('the frame rate reaches the line, and is absent before a window closes', (function()
  fftsa.fps, fftsa.fps_n, fftsa.fps_t0, fftsa.fps_show = nil, 0, nil, false
  local before = fftsa.sg_xunit_text()
  fftsa.frame()
  local still = fftsa.fps
  fftsa.fps_t0 = os.clock() - 2.0 * fftsa.fps_window
  fftsa.fps_n = 7
  fftsa.frame()
  local measured, shown = fftsa.fps, tostring(OBJ[fftsa.sg_xunit].text)
  -- Eight frames over the backdated two-second window, so the figure is about 4 a second
  -- and the field is on the line the frame rewrote.
  local ok = still == nil and string.find(before, 'fps', 1, true) == nil
             and measured ~= nil and measured > 3.0 and measured < 5.0
             and string.find(shown, 'fps', 1, true) ~= nil
             and not fftsa.fps_show and fftsa.fps_n == 0
  return ok, string.format('still=%s measured=%s [%s]',
                           tostring(still), tostring(measured), shown)
end)())
check('the rate carries one decimal under ten a second and none above', (function()
  local was = fftsa.fps
  fftsa.fps = 4.25
  local slow = fftsa.sg_fps_text()
  fftsa.fps = 18.6
  local fast = fftsa.sg_fps_text()
  fftsa.fps = 0
  local zero = fftsa.sg_fps_text()
  fftsa.fps = was
  return slow == '  4.2 fps' and fast == '  19 fps' and zero == '',
         string.format('[%s] [%s] [%s]', slow, fast, zero)
end)())
-- The split exists because the timer period follows a peak over eight frames and one of
-- those carries the one-a-second display block, so a single peak cannot say whether the
-- period is set by the spectrum or by the display.
check('a frame records its phases and which kind of frame it was', (function()
  fftsa.ph, fftsa.ph_peak = {}, {}
  fftsa.work_plain, fftsa.work_tick = nil, nil
  -- Both of the slow tick's clocks are due, so this frame carries the block.
  fftsa.sg_tick_last, fftsa.sg_scale_last = nil, nil
  fftsa.frame()
  local was_tick, peak_tick = fftsa.ph_tick, fftsa.work_tick
  -- The tick just reset both clocks and a host frame is sub-millisecond, so this one does not.
  fftsa.frame()
  local was_plain, peak_plain = fftsa.ph_tick, fftsa.work_plain
  local filled = fftsa.ph.acq ~= nil and fftsa.ph.spec ~= nil and fftsa.ph.mark ~= nil
                 and fftsa.ph.tick ~= nil and fftsa.ph.yld ~= nil and fftsa.ph.show ~= nil
  return was_tick and not was_plain and peak_tick ~= nil and peak_plain ~= nil and filled
         and string.find(fftsa.phases(), 'plain', 1, true) ~= nil,
         string.format('tick=%s plain=%s [%s]', tostring(was_tick), tostring(was_plain),
                       fftsa.phases())
end)())
-- The terminal selection has to stay last, which is what the case above this group asserts;
-- the rate sits in front of it rather than after it.
check('the rate does not displace the terminal selection from the end', (function()
  local was = fftsa.fps
  fftsa.fps = 7.5
  local t = fftsa.sg_xunit_text()
  fftsa.fps = was
  local term = fftsa.terminal_text()
  return string.sub(t, -string.len(term)) == term
         and string.find(t, 'fps', 1, true) ~= nil, t
end)())
check('an Apply drops the rate rather than carrying the previous count forward', (function()
  fftsa.fps, fftsa.fps_n = 12.0, 5
  local ok = fftsa.options_apply()
  return ok and fftsa.fps == nil and fftsa.fps_n == 0
         and string.find(tostring(OBJ[fftsa.sg_xunit].text), 'fps', 1, true) == nil,
         string.format('fps=%s [%s]', tostring(fftsa.fps),
                       tostring(OBJ[fftsa.sg_xunit].text))
end)())
-- A halt message owns the line until the app is restarted, and the rate tick must not paint
-- over the one thing that says why the trace stopped.
check('a halted app keeps its halt message on the line', (function()
  local realbody = fftsa.frame_body
  fftsa.frame_body = function() error('fps-halt-boom', 0) end
  fftsa.errrun, fftsa.halted, fftsa.errmax = 0, false, 1
  fftsa.frame()
  local halted, msg = fftsa.halted, tostring(OBJ[fftsa.sg_xunit].text)
  -- The rate tick is armed, and the next frame returns at the halt test before it.
  fftsa.fps_t0, fftsa.fps_n, fftsa.fps_show = os.clock() - 2.0, 9, true
  fftsa.frame()
  local after = tostring(OBJ[fftsa.sg_xunit].text)
  fftsa.frame_body = realbody
  fftsa.halted, fftsa.errrun, fftsa.errmax = false, 0, 20
  -- A halt now puts the paged diagnostic on the glass, so a case that drives one has to put
  -- the spectrum screen back or every later case runs against the error screen.
  display.changescreen(fftsa.sg_scr)
  fftsa.fps, fftsa.fps_n, fftsa.fps_t0, fftsa.fps_show = nil, 0, nil, false
  local recovered = fftsa.options_apply()
  return halted and string.find(msg, 'fps-halt-boom', 1, true) ~= nil
         and after == msg and recovered, string.format('[%s] -> [%s]', msg, after)
end)())
-- Written only when the answer changes: a text write every tick for the life of the app
-- would be the lazy way to keep it true, and this tick is shared with the peak table.
check('a terminal change reaches the line without an Apply, and only on a change',
      (function()
  local h = fftsa.sg_xunit
  local was = dmm.terminals
  dmm.terminals = dmm.TERMINALS_FRONT
  fftsa.sg_ev = 0
  tick_due()
  fftsa.frame_body()                       -- settles on FRONT
  local before, s0 = OBJ[h].text, (OBJ[h].sets or 0)
  fftsa.sg_ev = 0
  tick_due()
  fftsa.frame_body()                       -- nothing moved
  local s1 = (OBJ[h].sets or 0)
  dmm.terminals = dmm.TERMINALS_REAR       -- the button is pressed, mid-run
  fftsa.sg_ev = 0
  tick_due()
  fftsa.frame_body()
  local after, s2 = OBJ[h].text, (OBJ[h].sets or 0)
  dmm.terminals = was
  fftsa.sg_ev = 0
  tick_due()
  fftsa.frame_body()
  return string.sub(before, -5) == 'FRONT' and string.sub(after, -4) == 'REAR'
         and s1 == s0 and s2 == s1 + 1,
         string.format('[%s] -> [%s], sets %d idle %d changed %d',
                       tostring(before), tostring(after), s0, s1, s2)
end)())
-- arm() deletes the timer and creates a replacement, so re-arming restarts the period and
-- churns the object pool. The period is derived from the sample count and nothing else, and
-- a gesture cannot change it, so apply() re-arms only when the count has actually moved.
check('an Apply that keeps the sample count does not replace the timer', (function()
  if fftsa.timer == nil then return false, 'no timer to watch' end
  local t0 = fftsa.timer
  fftsa.apply()
  local kept = (fftsa.timer == t0) and OBJ[t0].alive == true
  -- And it does still re-arm when the count moved. Faked through armed_n rather than by
  -- resizing the transform, so this cannot disturb the count the rest of the file runs at.
  fftsa.armed_n = -1
  fftsa.apply()
  local replaced = (fftsa.timer ~= t0) and OBJ[t0].alive == false
  return kept and replaced and fftsa.armed_n == fftsa.n,
         string.format('kept=%s replaced=%s armed_n=%s n=%s', tostring(kept),
                       tostring(replaced), tostring(fftsa.armed_n), tostring(fftsa.n))
end)())
-- The floor rule has to reach the glass, and apply() is the one place a range is committed,
-- so the pin lives there. Driven through apply() rather than by calling sg_dbmin_set: what
-- this asserts is that the axis, the primitive's floor and the stored floor all move
-- together, and that a second press with nothing changed writes no axis at all -- 60 ms and
-- a full repaint.
check('an Apply on a DMM7510 drops the axis floor, and only when it moves', (function()
  local save, r0 = fftsa.model_str, fftsa.range
  fftsa.model_str, fftsa.range = 'DMM7510', 1
  local yp0 = (OBJ[gh].ypins or 0)
  fftsa.apply()
  local deep, pinned = fftsa.sg_dbmin, (OBJ[gh].ypins or 0) - yp0
  local ymin, dbfloor = OBJ[gh].ymin, dsp.out.dbfloor
  fftsa.apply()                                  -- the same range: nothing to write
  local again = (OBJ[gh].ypins or 0) - yp0 - pinned
  fftsa.model_str, fftsa.range = save, r0
  fftsa.apply()                                  -- and back to what the rest of the file runs at
  return deep == -140 and ymin == -140 and dbfloor == -140
         and pinned == 1 and again == 0
         and fftsa.sg_dbmin == fftsa.sg_dbmin_std and OBJ[gh].ymin == fftsa.sg_dbmin_std,
         string.format('floor %s axis %s dbfloor %s, pins %d then %d, back to %s/%s',
                       tostring(deep), tostring(ymin), tostring(dbfloor), pinned, again,
                       tostring(fftsa.sg_dbmin), tostring(OBJ[gh].ymin))
end)())
-- The count's half of the rule, end to end: the pure function has its own cases, and this
-- says the axis and dsp.out.dbfloor got there through a real Apply. sg_dbmin_set() reads
-- fftsa.n when its caller does not pass a count, so a regression there shows up only here.
check('an Apply at 16384 on a DMM6500 1 V range drops the axis floor', (function()
  local save, r0, n0 = fftsa.model_str, fftsa.range, fftsa.n
  fftsa.model_str, fftsa.range, fftsa.n = 'DMM6500', 1, 16384
  local yp0 = (OBJ[gh].ypins or 0)
  fftsa.apply()
  local deep, pinned = fftsa.sg_dbmin, (OBJ[gh].ypins or 0) - yp0
  local ymin, dbfloor = OBJ[gh].ymin, dsp.out.dbfloor
  -- The same count again writes nothing, and dropping back to a wide bin returns the axis.
  fftsa.apply()
  local again = (OBJ[gh].ypins or 0) - yp0 - pinned
  fftsa.n = 2048
  fftsa.apply()
  local back, backpin = fftsa.sg_dbmin, (OBJ[gh].ypins or 0) - yp0 - pinned - again
  fftsa.model_str, fftsa.range, fftsa.n = save, r0, n0
  fftsa.apply()
  return deep == -140 and ymin == -140 and dbfloor == -140 and pinned == 1 and again == 0
         and back == -120 and backpin == 1,
         string.format('at 16384 floor %s axis %s dbfloor %s pins %d then %d; '
                       .. 'at 2048 floor %s pins %d', tostring(deep), tostring(ymin),
                       tostring(dbfloor), pinned, again, tostring(back), backpin)
end)())

-- THE PIXEL MAP BELONGS TO THE FLOOR IT WAS FITTED UNDER, so an Apply that moves the floor
-- has to drop it.
--
-- The fast path is not told the axis; it learns it. It fits a line, pixel row against dB, to
-- records the firmware itself drew, and writes every later point through that line. A floor of
-- -140 in place of -120 puts the same plot height over 160 dB instead of 140, so a line
-- fitted under the old floor lands each point 160/140 too far down the new axis: the error at
-- level L is (20 - L) / 7 dB, 3.7 dB at -6 dBV and 12.9 dB at -70 dBV. Seen on the glass in
-- the first 32768-point capture (tones about 3 dB low, the -70 dBV lines about 12 dB low,
-- the peak table -- read from the numbers, not the pixels -- right), where the Apply that
-- chose 32768 on the 1 V range was the Apply that moved the floor. A later change of span
-- cured it only because that drops the map for its own reason.
-- Nothing else would have noticed. The check of the map against the firmware's own point runs
-- only in append mode, and the settle that follows a gesture compares the axis it reads back
-- with the floor WE pinned, which by then is the new one. So apply() says so itself, as that
-- settle does, through sg_pix_stale: an ENGAGED path is dropped, a searching one has written
-- no pixels and is left alone.
-- native_link is not one of this suite's modules, so as above the link is stubbed down to what
-- sg_pix_stale uses.
check('an Apply that moves the dB floor drops an engaged pixel path', (function()
  local keepnl = fftsa.nl
  local px = { state = 'on' }
  local drops, why = 0, nil
  fftsa.nl = { px = px, px_restart = function(w)
    drops, why = drops + 1, w
    px.state = 'idle'
    return nil
  end }
  local save, r0, n0, m0 = fftsa.model_str, fftsa.range, fftsa.n, fftsa.sg_dbmin
  local function apply_at(range, n, state)
    fftsa.model_str, fftsa.range, fftsa.n = 'DMM6500', range, n
    px.state, drops, why = state or 'on', 0, nil
    fftsa.apply()
    return drops, why, fftsa.sg_dbmin
  end
  local ok, a, b, c, d = pcall(function()
    apply_at(10, 2048)                              -- a known start: the standard floor
    local down, dwhy, dfloor = apply_at(1, 16384)   -- -120 -> -140
    local same = apply_at(1, 16384)                 -- nothing moved, so nothing dropped
    local up, uwhy, ufloor = apply_at(1, 2048)      -- -140 -> -120
    local seeking = apply_at(1, 16384, 'seek')      -- moved again, under a SEARCH
    return { down, dwhy, dfloor }, same, { up, uwhy, ufloor }, { seeking, px.state }
  end)
  fftsa.nl = keepnl
  fftsa.model_str, fftsa.range, fftsa.n = save, r0, n0
  fftsa.apply()                                     -- and back to what the rest of the file runs at
  if not ok then return false, 'raised: ' .. tostring(a) end
  return a[1] == 1 and a[3] == -140 and string.find(tostring(a[2]), 'floor', 1, true) ~= nil
         and b == 0
         and c[1] == 1 and c[3] == -120 and string.find(tostring(c[2]), 'floor', 1, true) ~= nil
         and d[1] == 0 and d[2] == 'seek' and fftsa.sg_dbmin == m0,
         string.format('-120 -> %s: %d drops (%s); again: %d; -> %s: %d drops (%s); '
                       .. 'under a search: %d drops, state %s', tostring(a[3]), a[1],
                       tostring(a[2]), b, tostring(c[3]), c[1], tostring(c[2]), d[1],
                       tostring(d[2]))
end)())

-- ---------- over-range: a reading the selected range cannot represent ----------
-- The digitizer answers 9.9e+37 past the range, and a few of those in a record make the
-- spectrum an impulse: flat at the ceiling, every bin equal, the real tone buried under its
-- own clipped samples. Measured on the glass at 2.4 V p-p into the 1 V range, where the volt
-- column printed a 45-character field over the dB column and the noise floor read 624 dBV.
check('a capture past the range is detected from the buffer statistics', (function()
  local b = buffer.make(64, buffer.STYLE_WRITABLE_FULL)
  local i
  for i = 1, 20 do b.n = i  b.readings[i] = 0.5 end
  local clean = fftsa.cap_overrange(b)
  b.readings[7] = 9.9e37                      -- one clipped peak among twenty
  local hi = fftsa.cap_overrange(b)
  b.readings[7] = -9.9e37                     -- and the negative half of the same clip
  local lo = fftsa.cap_overrange(b)
  -- 15 V has to clear the largest legitimate reading without reaching the sentinel. Measured
  -- on the instrument, a range carries 20 % of headroom -- on the 1 V range a reading is real
  -- up to 1.2 V and the sentinel at or past it -- so the ceiling anywhere is the 10 V range at
  -- 12 V. Both 11 V and a full-headroom 12 V have to read as voltages.
  b.readings[7] = 11.0
  local inrange = fftsa.cap_overrange(b)
  b.readings[7] = 12.0
  local headroom = fftsa.cap_overrange(b)
  -- The threshold itself, both ends, so it is a tested value and not an incidental one. The
  -- comparison is exclusive: 15.0 exactly is still a reading, 15.5 is not.
  b.readings[7] = 15.0
  local at_hi = fftsa.cap_overrange(b)
  b.readings[7] = 15.5
  local over_hi = fftsa.cap_overrange(b)
  b.readings[7] = -15.0
  local at_lo = fftsa.cap_overrange(b)
  b.readings[7] = -15.5
  local over_lo = fftsa.cap_overrange(b)
  b.readings[7] = 0.5
  b.n = 0                                     -- getstats leaves every field nil at n = 0
  local empty = fftsa.cap_overrange(b)
  buffer.delete(b)
  return clean == false and hi == true and lo == true
         and inrange == false and empty == false and fftsa.cap_overrange(nil) == false
         and headroom == false
         and at_hi == false and over_hi == true
         and at_lo == false and over_lo == true,
         string.format('clean=%s +sentinel=%s -sentinel=%s 11V=%s 12V=%s empty=%s; '
                       .. '+15.0=%s +15.5=%s -15.0=%s -15.5=%s',
                       tostring(clean), tostring(hi), tostring(lo),
                       tostring(inrange), tostring(headroom), tostring(empty), tostring(at_hi),
                       tostring(over_hi), tostring(at_lo), tostring(over_lo))
end)())
-- The claim is that detection is free. It is only free because it asks the firmware for
-- statistics it already keeps current, so the call count is what the test can check.
check('detection is one getstats call, not a pass over the record', (function()
  local b = buffer.make(64, buffer.STYLE_WRITABLE_FULL)
  local i
  for i = 1, 40 do b.n = i  b.readings[i] = 0.1 end
  local before = GETSTATS_CALLS
  fftsa.cap_overrange(b)
  local used = GETSTATS_CALLS - before
  buffer.delete(b)
  return used == 1, 'getstats calls = ' .. used
end)())
-- A firmware without getstats must lose the warning, not the app: this runs inside the frame,
-- and a raise here would halt it after twenty failures over a feature it could not offer.
check('a firmware without getstats loses the warning, not the frame', (function()
  local real = buffer.getstats
  buffer.getstats = nil
  local ok, got = pcall(function() return fftsa.cap_overrange(fftsa.cap) end)
  buffer.getstats = real
  return ok == true and got == false, tostring(ok) .. ' / ' .. tostring(got)
end)())
check('the banner names the range in force', (function()
  local r0 = fftsa.range
  fftsa.range = 1
  local one = fftsa.sg_overrange_text(fftsa.range)
  fftsa.range = 0.1
  local tenth = fftsa.sg_overrange_text(fftsa.range)
  fftsa.range = r0
  -- Short enough for the settings line it replaces, which runs to about 74 characters.
  -- And the advice has to be possible: on the top range there is nothing to raise to.
  fftsa.range = 10
  local top = fftsa.sg_overrange_text(fftsa.range)
  fftsa.range = r0
  return string.find(one, '1 V range', 1, true) ~= nil
         and string.find(tenth, '0.1 V range', 1, true) ~= nil
         and string.find(one, 'OVERRANGE', 1, true) == 1
         and string.find(one, 'raise the range', 1, true) ~= nil
         and string.find(top, 'reduce the input', 1, true) ~= nil
         and string.find(top, 'raise', 1, true) == nil
         and string.len(one) <= 78 and string.len(top) <= 78,
         string.format('[%s] %d chars / [%s] / top [%s]', one, string.len(one), tenth, top)
end)())
-- NoSig is the opposite diagnosis -- a quiet input -- so reusing it here would send an
-- operator looking for a missing signal rather than a clipped one.
check('the distortion line dashes under over-range rather than reading NoSig', (function()
  local over = fftsa.sg_thd_text(0.42, 86.3, -102.3, 16384, true)
  local nosig = fftsa.sg_thd_text(nil, nil, nil, 16384, false)
  return over == 'THD: ---    S/N: ---    Noise Floor: --- dBV'
         and string.find(nosig, 'NoSig', 1, true) ~= nil,
         string.format('[%s] vs the NoSig case [%s]', over, nosig)
end)())
-- The volt column sits at a fixed x, so an unbounded %.4f would overwrite the dB field.
check('the volt column cannot print a 45-character field', (function()
  -- Through pk_hz/pk_v, which is the frame's own path into the formatter, so the amplitude
  -- under test is the one the table would really be handed.
  fftsa.sg_show_peaks_now(nil, nil, 1, 195.3125, {12500}, {9.9e37})
  local vtxt = obj_at(fftsa.sg_pk_v[1]).text
  local dtxt = obj_at(fftsa.sg_pk_d[1]).text
  fftsa.sg_pk_last, fftsa.sg_pk_lf, fftsa.sg_pk_lv = nil, {}, {}
  -- Unbounded, %.4f of the sentinel is 45 characters and the dB field 759.9 dBV. Both
  -- dash, so the two columns cannot disagree about whether the figure means anything.
  return vtxt == '---' and dtxt == '--- dBV',
         string.format('volt [%s] %d chars, dB [%s]', tostring(vtxt),
                       string.len(tostring(vtxt)), tostring(dtxt))
end)())
-- The quiet ranges get one microvolt decimal, and the width is the reason the column can
-- take it: driven through the frame's own path into the formatter, and asserted against the
-- widest string the field already prints rather than a pinned character count.
--
-- One decimal and not two, which is a judgement the gate records rather than enforces: the
-- digitizer is 4.5 digits and the measured per-bin floor 2.95 uV, so the second decimal
-- would be below the measurement's own uncertainty.
check('the microvolt column gains one decimal on the quiet ranges, within its width',
      (function()
  local r0 = fftsa.range
  local widest = string.len(string.format('%.2f mVrms', 999.99))
  local want = {{0.1, '999.9 uVrms'}, {1, '999.9 uVrms'}, {10, '1000 uVrms'}}
  local i
  for i = 1, table.getn(want) do
    fftsa.range = want[i][1]
    -- 999.94 uV reads differently at every precision, so a formatter that ignored the
    -- range cannot print the expected string for more than one of these three.
    fftsa.sg_show_peaks_now(nil, nil, 1, 195.3125, {12500}, {999.94e-6 * math.sqrt(2)})
    local got = obj_at(fftsa.sg_pk_v[1]).text
    fftsa.sg_pk_last, fftsa.sg_pk_lf, fftsa.sg_pk_lv = nil, {}, {}
    if got ~= want[i][2] or string.len(got) > widest then
      fftsa.range = r0
      return false, string.format('%g V gave [%s] (%d chars), wanted [%s] within %d',
                                  want[i][1], tostring(got), string.len(tostring(got)),
                                  want[i][2], widest)
    end
  end
  -- A range the list never produces, and a part-built app with no range at all, both take
  -- the whole-microvolt format: this runs from the frame path, so it may not raise.
  fftsa.range = 100
  local off = fftsa.sg_uv_fmt(fftsa.range)
  fftsa.range = nil
  local none = fftsa.sg_uv_fmt(fftsa.range)
  fftsa.range = r0
  return off == fftsa.sg_uv_fmt_std and none == fftsa.sg_uv_fmt_std
         and fftsa.sg_uv_fmt_fine == '%0.1f uVrms',
         string.format('0.1 V and 1 V take %s within %d chars; 100 V [%s], nil [%s]',
                       fftsa.sg_uv_fmt_fine, widest, off, none)
end)())
check('peak voltage is RMS while dBV uses the graph reference', (function()
  -- The FFT returns peak voltage. 4 Vpk -> 2.8284 Vrms but 12.0 dBV.
  -- 1 Vpk must stay below 1 Vrms, including when choosing the printed prefix.
  fftsa.sg_show_peaks_now(nil, nil, 2, 195.3125, {12500, 25000}, {4, 1})
  local a, b = obj_at(fftsa.sg_pk_v[1]).text, obj_at(fftsa.sg_pk_d[1]).text
  local c, d = obj_at(fftsa.sg_pk_v[2]).text, obj_at(fftsa.sg_pk_d[2]).text
  fftsa.sg_pk_last = nil
  return a == '2.8284 Vrms' and b == '12.0 dBV'
         and c == '707.11mVrms' and d == '0.0 dBV', a .. ' ' .. b .. ' / ' .. c .. ' ' .. d
end)())

check('the RMS readouts fit both peak groups before the next field or lock button', (function()
  local range, dbmin = fftsa.range, fftsa.sg_dbmin
  fftsa.range, fftsa.sg_dbmin = 1, -140
  local f = {12500, 25000, 37500, 50000, 62500, 75000}
  -- Exercise the longest mV format, a two-digit voltage,
  -- and the deepest floor. FONT_1 averages about 8 px per character on the panel.
  local a, b, c = 0.99999 * math.sqrt(2), 14.99, 1e-8
  fftsa.sg_show_peaks_now(nil, nil, 6, 195.3125, f, {a, b, c, a, b, c})
  local ok, i = obj_at(fftsa.sg_pk_v[1]).text == '999.99mVrms', nil
  for i = 1, 6 do
    local v, d = obj_at(fftsa.sg_pk_v[i]), obj_at(fftsa.sg_pk_d[i])
    local right = i <= 3 and obj_at(fftsa.sg_pk_f[4]).x or obj_at(fftsa.lockbtn).x
    ok = ok and v.font == display.FONT_1 and d.font == display.FONT_1
         and v.x + string.len(v.text) * 8 < d.x and d.x + string.len(d.text) * 8 < right
  end
  fftsa.sg_show_peaks_now(nil, nil, 1, 195.3125, f, {0.999999 * math.sqrt(2)})
  ok = ok and obj_at(fftsa.sg_pk_v[1]).text == '1.0000 Vrms'
  fftsa.range, fftsa.sg_dbmin = range, dbmin
  fftsa.sg_pk_last = nil
  return ok
end)())
-- End to end, through a real frame: the capture is clipped the way the instrument clips it,
-- and the banner, its colour, the dashed table and the dashed distortion line all follow.
check('a clipped capture reports over-range on every field it should', (function()
  local xh, th = fftsa.sg_xunit, fftsa.sg_thd
  if xh == nil or th == nil then return false, 'no settings line or THD object' end
  SIG.over = true
  fftsa.sg_ev = 0
  tick_due()
  fftsa.frame_body()
  local flag = fftsa.overrange
  local banner, colour = OBJ[xh].text, OBJ[xh].color
  local thd = OBJ[th].text
  local row1 = obj_at(fftsa.sg_pk_f[1]).text
  local row1v = obj_at(fftsa.sg_pk_v[1]).text
  -- And back: the latch has to let the real block and the cyan line return.
  SIG.over = false
  fftsa.sg_ev = 0
  tick_due()
  fftsa.frame_body()
  tick_due()
  fftsa.frame_body()
  local back_flag, back_colour = fftsa.overrange, OBJ[xh].color
  local back_banner = OBJ[xh].text
  return flag == true
         and string.find(banner, 'OVERRANGE', 1, true) == 1
         and colour == fftsa.sg_over_c
         and thd == 'THD: ---    S/N: ---    Noise Floor: --- dBV'
         and row1 == '1  ---' and row1v == ''
         and back_flag == false and back_colour == fftsa.sg_xunit_c
         and string.find(back_banner, 'pts', 1, true) ~= nil,
         string.format('over: flag=%s colour=%s [%s] [%s] [%s/%s] | back: flag=%s colour=%s [%s]',
                       tostring(flag), tostring(colour), banner, thd, row1, row1v,
                       tostring(back_flag), tostring(back_colour), back_banner)
end)())

-- A garbage read-back must not become a span. NaN survives every comparison in span_clamp,
-- so without the refusal it would reach the axis write, pick_fs and both Options fields --
-- and one NaN limit beside a real one that moved is enough to get here.
check('a NaN read-back is refused rather than clamped', (function()
  local nan = 0 / 0
  if nan == nan then return false, 'this host does not produce a NaN from 0/0' end
  local lo, hi, pend = fftsa.flo, fftsa.fhi, fftsa.retune_pending
  local p = (OBJ[gh].pins or 0)
  local a = fftsa.sg_adopt_x(nan, 40000)
  local b = fftsa.sg_adopt_x(12000, nan)
  return a == false and b == false and fftsa.flo == lo and fftsa.fhi == hi
         and fftsa.retune_pending == pend and (OBJ[gh].pins or 0) == p,
         string.format('took %s/%s, span %s..%s, pins %d/%d', tostring(a), tostring(b),
                       tostring(fftsa.flo), tostring(fftsa.fhi), (OBJ[gh].pins or 0), p)
end)())
-- sg_bind() re-registers the report, and a count left over from before the rebind would
-- make the next tick settle for a gesture that has already been dealt with.
check('registering the report clears the fire count with it', (function()
  fftsa.sg_ev = 9
  local ok = fftsa.sg_hook_scale()
  return ok == true and fftsa.sg_ev == 0, 'ev=' .. tostring(fftsa.sg_ev)
end)())
-- A teardown waiting under the frame wins: apply() against a torn-down app strands the
-- capture buffer it makes. stop() is stubbed so the teardown this provokes does not take
-- the app down for everything below.
check('a teardown waiting makes frame() skip the re-plan', (function()
  local realstop, stops = fftsa.stop, 0
  fftsa.stop = function() stops = stops + 1 return true end
  local rate0 = dmm.digitize.samplerate
  fftsa.retune_pending, fftsa.stop_pending = true, true
  fftsa.frame()
  local pend, rate = fftsa.retune_pending, dmm.digitize.samplerate
  fftsa.stop = realstop
  fftsa.retune_pending, fftsa.stop_pending = false, false
  return pend == true and rate == rate0 and stops == 1,
         string.format('pending=%s rate %s/%s, stops=%d', tostring(pend),
                       tostring(rate), tostring(rate0), stops)
end)())
-- A frame that gave up has to stay given up. halted is cleared after a re-plan, so a
-- gesture waiting in the flag would restart the loop that had just stopped itself and
-- write a settings line over the HALTED message.
check('a pending re-plan does not resurrect a halted app', (function()
  -- dsp.spectrum() IS the refill now, so that is what is made to raise: fftsa.sg_update no
  -- longer runs in a frame and stubbing it would make this check pass on a frame that never
  -- failed at all.
  local realupd = dsp.spectrum
  fftsa.errcount, fftsa.errrun, fftsa.retune_pending = 0, 0, false
  dsp.spectrum = function() error('raised for the halt test', 0) end
  -- Taken to one short of the limit with no gesture waiting, because the flag has to be
  -- set for the frame that gives up: that is the only frame where the two can collide.
  local i
  for i = 1, (fftsa.errmax or 20) - 1 do fftsa.frame() end
  local before = fftsa.halted
  fftsa.retune_pending = true
  fftsa.frame()
  dsp.spectrum = realupd
  local halted, pending = fftsa.halted, fftsa.retune_pending
  fftsa.halted, fftsa.errrun, fftsa.errcount, fftsa.lasterr = false, 0, 0, nil
  display.changescreen(fftsa.sg_scr)
  fftsa.retune_pending = false
  display.settext(fftsa.sg_xunit, fftsa.sg_xunit_text())
  return before == false and halted == true and pending == true,
         string.format('halted %s -> %s, pending=%s', tostring(before),
                       tostring(halted), tostring(pending))
end)())

-- Locking settles at once, which is also the only settle a halted app gets. With the lock
-- on the frequency axis goes BACK: the press is the operator saying the span in force is
-- the one they want, so a drag inside the same second is discarded, not adopted.
check('locking snaps a dragged view back instead of adopting it', (function()
  local lo, hi = fftsa.flo, fftsa.fhi
  OBJ[gh].xmin, OBJ[gh].xmax = 12345, 23456
  fftsa.sg_ev = 3
  local on = fftsa.toggle_lock()
  return on == true and fftsa.flo == lo and fftsa.fhi == hi
         and near(OBJ[gh].xmin, wx0, 1e-9) and near(OBJ[gh].xmax, wx1, 1e-9)
         and fftsa.sg_ev == 0,
         string.format('on=%s span %g/%g was %g/%g, axis %g..%g wanted %g..%g, ev=%s',
                       tostring(on), fftsa.flo, fftsa.fhi, lo, hi,
                       OBJ[gh].xmin, OBJ[gh].xmax, wx0, wx1, tostring(fftsa.sg_ev))
end)())
-- A press with nothing out of place writes no axis, so Lock does not flicker the trace: an
-- unconditional pair would be 121 ms and one visible repaint every press.
check('and a press with nothing moved writes no axis at all', (function()
  local p, yp = (OBJ[gh].pins or 0), (OBJ[gh].ypins or 0)
  fftsa.toggle_lock()                      -- off
  fftsa.toggle_lock()                      -- on again, with nothing having moved
  return (OBJ[gh].pins or 0) == p and (OBJ[gh].ypins or 0) == yp,
         string.format('pins %d/%d ypins %d/%d', (OBJ[gh].pins or 0), p,
                       (OBJ[gh].ypins or 0), yp)
end)())

-- The gesture path is a feedback loop: the axis is pinned from the span and the span is then
-- read back off the axis. Since a drag off an end narrows rather than carrying its span,
-- repeated dragging into a wall has to CONVERGE rather than run away, and every pair it
-- passes through has to be legal -- an unordered or out-of-range one reaches the Options
-- fields. Neither property shows in a single-step check.
check('dragging into a wall converges, and never leaves the legal range', (function()
  local lo0, hi0 = fftsa.flo, fftsa.fhi
  local function settle(lo, hi)
    fftsa.flo, fftsa.fhi = lo, hi
    fftsa.sg_set_xrange(lo, hi)
  end
  -- One gesture, expressed as a nudge to the limits the pin last wrote -- which is what the
  -- read-back answers with, so this is the loop the instrument closes.
  --
  -- The nil guard is not decoration: check() does not pcall, so an arithmetic-on-nil here
  -- would take the whole suite down, and a suite that dies prints no summary line and still
  -- exits 0. Removing the fhi_min clamp reproduces exactly that.
  local bad, i = nil, nil
  local function gesture(d)
    local wlo, whi = fftsa.sg_xwant()
    if wlo == nil then
      if bad == nil then bad = 'sg_xwant() went nil: the span stopped being plottable' end
      return fftsa.flo, fftsa.fhi
    end
    fftsa.sg_adopt_x(wlo + d, whi + d)
    return fftsa.flo, fftsa.fhi
  end
  local function wall(lo, hi, d, name)
    settle(lo, hi)
    local plo, phi = nil, nil
    for i = 1, 40 do
      plo, phi = gesture(d)
      if (plo < fftsa.flomin or plo > fftsa.flo_max or phi < fftsa.fhi_min
          or phi > fftsa.fhi_max or plo >= phi) and bad == nil then
        bad = string.format('%s left the range at step %d: %g..%g', name, i, plo, phi)
      end
    end
    -- Converged, not merely slow: one more gesture has to change nothing at all.
    local a, b = gesture(d)
    if (a ~= plo or b ~= phi) and bad == nil then
      bad = string.format('%s still moving after 40: %g..%g then %g..%g',
                          name, plo, phi, a, b)
    end
  end
  wall(10, 50000, -5000, 'dragging into DC')       -- default span, start on the wall
  wall(470000, 500000, 5000, 'dragging into the top limit')
  settle(lo0, hi0)
  fftsa.retune_pending = false
  return bad == nil, bad
end)())

-- A raised peak count must not ask for peaks the primitive never found. dsp.peak() refuses an
-- index above dsp.peaks.count and POSTS for it, so a count read straight from sg_npeak while
-- the attribute stayed at its Apply value costs one event per extra peak on every frame.
check('a raised peak count is clamped, and posts nothing', (function()
  local was = fftsa.sg_npeak
  local rows = table.getn(fftsa.sg_pk_f)
  fftsa.sg_npeak = rows + 2
  dsp.nevents, dsp.events = 0, {}
  local npk = fftsa.dsp_live()
  refill()
  local hz = fftsa.dsp_peaks(npk)
  local posted = dsp.nevents
  fftsa.sg_npeak = was
  fftsa.dsp_live()
  -- A nil WITHIN the count is legitimate: fewer tones than rows is the quiet-input case.
  -- What must not happen is a read past it, or a post.
  return npk == rows and posted == 0 and hz[rows + 1] == nil,
         string.format('asked %d of %d rows, %d posted, over=%s', npk, rows, posted,
                       tostring(hz[rows + 1]))
end)())
-- Expected-fail: reading sg_npeak directly, which is what the fault was, has to post.
check('and reading sg_npeak directly instead would post one per extra peak', (function()
  local was = fftsa.sg_npeak
  fftsa.sg_npeak = table.getn(fftsa.sg_pk_f) + 2
  fftsa.dsp_live()
  refill()
  dsp.nevents, dsp.events = 0, {}
  fftsa.dsp_peaks(fftsa.sg_npeak)          -- the unclamped count
  local posted = dsp.nevents
  fftsa.sg_npeak = was
  fftsa.dsp_live()
  return posted == 2, posted .. ' posted for two peaks past the count'
end)())

-- An adopted gesture has to reach the data, not just the axis. The output window is a frame
-- attribute and the app writes it per frame; written only at Apply, the axis would redraw on
-- the gesture while the trace, the peak table and the three THD figures stayed on the span
-- before it -- every frequency on the plot mislabelled, which is what this reproduced on the
-- panel at 16,384 samples before fftsa.dsp_window() existed.
--
-- Asserted against the STORED axis range rather than the numbers passed in: span_clamp sits
-- between them, so comparing with the request would fail on a clamp instead of on the fault.
check('a frame moves the output window onto an adopted span', (function()
  local lo0, hi0 = fftsa.flo, fftsa.fhi
  fftsa.sg_set_xrange(lo0, hi0)
  fftsa.retune_pending = false
  -- Inside the rate in force -- the suite runs at the 512-sample default, so 40 kHz keeps
  -- pick_fs at 100 kS/s -- which is the case where nothing else ever rewrites the window.
  local adopted = fftsa.sg_adopt_x(5000, 40000)
  local replan = fftsa.retune_pending
  dsp.out.lowfreq, dsp.out.highfreq = 1, 2      -- stale on purpose
  fftsa.frame_body()
  local got_lo, got_hi = dsp.out.lowfreq, dsp.out.highfreq
  -- The axis read BEFORE the restore below, or the comparison is against the span put back.
  local axis_lo, axis_hi = fftsa.sg_flo_hz, fftsa.sg_fhi_hz
  fftsa.sg_set_xrange(lo0, hi0)
  fftsa.flo, fftsa.fhi = lo0, hi0
  fftsa.retune_pending = false
  fftsa.frame_body()
  return adopted == true and replan == false
         and got_lo == axis_lo and got_hi == axis_hi and got_lo ~= lo0
         and dsp.out.lowfreq == lo0 and dsp.out.highfreq == hi0,
         string.format('adopted=%s replan=%s window %s..%s against axis %s..%s, restored %s..%s',
                       tostring(adopted), tostring(replan), tostring(got_lo), tostring(got_hi),
                       tostring(axis_lo), tostring(axis_hi),
                       tostring(dsp.out.lowfreq), tostring(dsp.out.highfreq))
end)())
-- Expected-fail the other way: with the per-frame write gone the check above has to go red,
-- or it is pinning nothing. Restored before anything else runs.
check('and that check fails when the per-frame write is removed', (function()
  local real = fftsa.dsp_window
  fftsa.dsp_window = function() return false end
  fftsa.sg_set_xrange(fftsa.flo, fftsa.fhi)
  fftsa.retune_pending = false
  fftsa.sg_adopt_x(5000, 40000)
  dsp.out.lowfreq, dsp.out.highfreq = 1, 2
  fftsa.frame_body()
  local stale = (dsp.out.lowfreq == 1 and dsp.out.highfreq == 2)
  fftsa.dsp_window = real
  fftsa.sg_set_xrange(10, 50000)
  fftsa.flo, fftsa.fhi = 10, 50000
  fftsa.retune_pending = false
  fftsa.frame_body()
  return stale, string.format('window %s..%s with the write stubbed out',
                              tostring(dsp.out.lowfreq), tostring(dsp.out.highfreq))
end)())

-- The opening count depends on whether the compiled path will be there, because below 4096
-- that path runs every count at one rate while the interpreted one scales with the count.
-- No firmware version is consulted: what the install needs is the blob, the sizes that
-- come with it and the memory interface. Each of the three is withdrawn in turn, so a
-- condition that stops being consulted fails this.
check('the opening count is 2048 only where the compiled path will serve it', (function()
  local nl_keep, ki_keep = fftsa.nl, ki
  fftsa.nl = {SIZEOF_REAL = 4, _DSP_CODE_B64 = 'AAAA', _DSP_CODE_B64_LEN = 3}
  ki = {memwrite = function() end, poke32 = function() end}
  local all = fftsa.native_likely()
  fftsa.nl.SIZEOF_REAL = 0
  local no_sizes = fftsa.native_likely()
  fftsa.nl.SIZEOF_REAL = 4
  fftsa.nl._DSP_CODE_B64 = nil
  local no_blob = fftsa.native_likely()
  fftsa.nl._DSP_CODE_B64 = 'AAAA'
  ki = {}
  local no_mem = fftsa.native_likely()
  -- And the state this harness actually runs in, which is why the rest of the suite opens
  -- at fftsa.n's own default: no nl module loaded at all.
  fftsa.nl, ki = nil, ki_keep
  local no_module = fftsa.native_likely()
  fftsa.nl = nl_keep
  return all == true and no_sizes == false and no_blob == false and no_mem == false
         and no_module == false and fftsa.n_compiled == 2048,
         string.format('all=%s no sizes=%s no blob=%s no memwrite=%s no module=%s',
                       tostring(all), tostring(no_sizes), tostring(no_blob),
                       tostring(no_mem), tostring(no_module))
end)())


-- The split that keeps a compiled frame out of the interpreter: dsp_live computes the
-- clamped counts and writes no dsp.* attribute, and dsp_live_push writes them. Put back the
-- other way round -- the push folded into dsp_live, as it was -- a compiled frame pays
-- eleven property writes nothing afterwards reads. Pinned on both halves, because a split
-- where the push happens to be unreachable is the same bug with the opposite symptom.
check('dsp_live computes the counts and writes no interpreted attribute', (function()
  dsp.out.segments, dsp.out.dbfloor, dsp.peaks.count = -1, -1, -1
  dsp.thd.harmonics = -1
  local npk = fftsa.dsp_live()
  local untouched = dsp.out.segments == -1 and dsp.out.dbfloor == -1
                    and dsp.peaks.count == -1 and dsp.thd.harmonics == -1
  local counted = fftsa.live_ncol == fftsa.sg_ncol and fftsa.live_npk == npk
  fftsa.dsp_live_push()
  local pushed = dsp.out.segments == fftsa.live_ncol
                 and dsp.out.dbfloor == fftsa.sg_dbmin
                 and dsp.peaks.count == fftsa.live_npk
                 and dsp.thd.harmonics == fftsa.thd_hmax_want
  return untouched and counted and pushed,
         string.format('untouched=%s counted=%s pushed=%s (segments=%s)',
                       tostring(untouched), tostring(counted), tostring(pushed),
                       tostring(dsp.out.segments))
end)())

-- And the interpreted primitive is never reached without them: spectrum_interp is the only
-- route to dsp.spectrum in the frame, so a fallback cannot run against whatever the last
-- push happened to leave behind.
check('a fallback frame pushes the attributes before the primitive runs', (function()
  dsp.out.segments, dsp.out.dbfloor = -1, -1
  fftsa.frame_body()
  return dsp.out.segments == fftsa.live_ncol and dsp.out.dbfloor == fftsa.sg_dbmin,
         string.format('segments=%s dbfloor=%s after a frame',
                       tostring(dsp.out.segments), tostring(dsp.out.dbfloor))
end)())

-- The icons, which a focus repaint covers. The frame puts them back at the peak cadence,
-- so the assertion is that a frame redraws them at all -- setstate to a state the object
-- already holds may be taken as nothing to do, hence the invisible-then-enable pair.
check('a frame redraws both icons, so a focus repaint cannot leave one blank', (function()
  local im = img_children(fftsa.sg_scr)
  local cog = im[fftsa.img_cog]
  local c0 = (cog.hides or 0)
  tick_due()
  fftsa.frame_body()
  return (cog.hides or 0) > c0, string.format('cog hides %d, was %d',
                                              (cog.hides or 0), c0)
end)())
check('and the hidden padlock stays hidden through that redraw',
      OBJ[fftsa.lockimg_o].hidden == true and OBJ[fftsa.lockimg_c].hidden == false,
      'open hidden=' .. tostring(OBJ[fftsa.lockimg_o].hidden)
      .. ' closed hidden=' .. tostring(OBJ[fftsa.lockimg_c].hidden))
-- The period itself, which nothing else pins: with the gate alone asserted, setting it to
-- a minute would leave the suite green while the manual still promised a second.
check('the slow tick runs at the cadence the manual quotes', (function()
  local im = img_children(fftsa.sg_scr)
  local cog = im[fftsa.img_cog]
  local period = fftsa.sg_pk_period
  if period == nil or period <= 0 or period > 2 then
    return false, 'period=' .. tostring(period)
  end
  -- Just inside the period: no repair. Just outside: one.
  local c0 = (cog.hides or 0)
  fftsa.sg_tick_last = os.clock() - period * 0.5
  fftsa.frame_body()
  local held = (cog.hides or 0) == c0
  fftsa.sg_tick_last = os.clock() - period * 1.5
  fftsa.frame_body()
  local fired = (cog.hides or 0) > c0
  return held and fired,
         string.format('period=%s held=%s fired=%s', tostring(period),
                       tostring(held), tostring(fired))
end)())
-- Gated, or it is the icons' five setstate calls every frame instead of one a second.
check('but not on every frame', (function()
  local im = img_children(fftsa.sg_scr)
  local cog = im[fftsa.img_cog]
  local c0 = (cog.hides or 0)
  fftsa.frame_body()
  fftsa.frame_body()
  return (cog.hides or 0) == c0, string.format('cog hides %d, was %d',
                                               (cog.hides or 0), c0)
end)())

-- A press after the screen is gone. The handles are nil by then and a nil handed to the
-- firmware is a modal dialog per call, so both halves have to test for one.
check('toggling with nothing built neither raises nor touches the firmware', (function()
  local g, c, o = fftsa.sg_graph, fftsa.lockimg_c, fftsa.lockimg_o
  fftsa.sg_graph, fftsa.lockimg_c, fftsa.lockimg_o = nil, nil, nil
  local ok, err = pcall(function() fftsa.toggle_lock() fftsa.toggle_lock() end)
  fftsa.sg_graph, fftsa.lockimg_c, fftsa.lockimg_o = g, c, o
  fftsa.sg_lock = false
  fftsa.lock_icon()
  return ok, tostring(err)
end)())
-- Left as the app would leave it: the lock off for the frames below, and the report still
-- registered, because that is now unconditional. A suite that unregistered it would hand
-- every later check a graph state the app cannot produce -- one whose scale read-back
-- answers nil.
fftsa.sg_hook_scale()
check('and the lock is back off for the frames below, report still registered',
      fftsa.sg_lock == false and display.events[gh] ~= nil
      and display.events[gh][display.EVENT_SCALE] ~= nil,
      'lock=' .. tostring(fftsa.sg_lock) .. ' ev='
      .. tostring(display.events[gh] and display.events[gh][display.EVENT_SCALE]))

-- A frame that raises part way through must still leave a usable graph.
local realupd = dsp.spectrum
dsp.spectrum = function() error('raised mid-refill', 0) end
fftsa.errcount, fftsa.errrun = 0, 0
fftsa.frame()
dsp.spectrum = realupd
check('a frame raising mid-refill still leaves a trace attached',
      OBJ[gh].traces == 1, 'traces=' .. tostring(OBJ[gh].traces))
check('and the failure was counted rather than swallowed', fftsa.errcount == 1,
      'errcount=' .. tostring(fftsa.errcount))
fftsa.errcount, fftsa.errrun, fftsa.lasterr = 0, 0, nil

-- The firmware labels the axis. X is bound to the reading's extra field, in hertz, which
-- makes this its numeric x-y plot rather than a time plot -- so the labels read +00.00kHz
-- and the app draws no label row of its own. Nor could it draw over the firmware's: a
-- child inside the graph's rectangle is painted over by its per-frame repaint.
print('\nthe firmware labels the axis (real code)')
check('X is bound to the extra field, not the timestamp',
      OBJ[fftsa.sg_graph].xelem == display.ELEMENT_EXTRA,
      'xelem=' .. tostring(OBJ[fftsa.sg_graph].xelem) .. ' time would be '
      .. tostring(display.ELEMENT_TIME))
-- Counted, not probed by name: the firmware labels both axes, so the spectrum screen's
-- only text children are the peak table and three single lines -- the distortion line, the
-- frame-timing field beside it, and the settings line -- which is eighteen peak fields and
-- three at the shipped sg_npeak. A row of tick labels coming back is eleven objects and
-- breaks it; the count is kept exact so one stray object is caught as well.
check('no label row is created at all', (function()
  local n = 0
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == fftsa.sg_scr and o.type == display.OBJ_TEXT then
      n = n + 1
    end
  end
  return n == fftsa.sg_npeak * 3 + 2,
         string.format('%d text objects on the spectrum screen, want %d',
                       n, fftsa.sg_npeak * 3 + 2)
end)())
-- THD and the noise floor against a spectrum built here, so both answers are arithmetic
-- rather than whatever the mock's generator happens to produce. Every bin is the floor
-- except two lines: 1.0 V at 6 kHz and 0.05 V at 12 kHz, which is 5.00% by definition, and
-- the floor is 1e-10 in power, which is exactly -100.0 dBV. The window stops at 13 kHz so
-- the third harmonic does not fit -- that is what keeps the harmonic set to one line.
print('\nTHD and the noise floor (real code)')
check('THD and the noise floor are the ratio and the mean put in', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local F = 1e-10
  local p, i = {}, nil
  for i = 1, 256 do p[i] = F end
  p[61]  = 1.0        -- 6 kHz at 100 Hz bins: bin 61 is (61-1)*100
  p[121] = 0.0025     -- 12 kHz, 0.05 V
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
  local thd, ndb, nh, snr = fftsa.thd_noise(256, 100)
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  -- 116 bins survive the two skirts, each 1e-10, so the integrated noise is 1.16e-8
  -- against a fundamental of 1.0: 79.36 dB. S/N is NOT the floor figure negated.
  return thd ~= nil and ndb ~= nil and nh == 1 and snr ~= nil
         and near(thd, 5.0, 0.01) and near(ndb, -100.0, 0.01) and near(snr, 79.36, 0.05),
         string.format('thd=%s want 5.00, noise=%s want -100.0, s/n=%s want 79.36, harmonics=%s',
                       tostring(thd), tostring(ndb), tostring(snr), tostring(nh))
end)())
-- The floor must not be the lines. A fundamental twelve orders of magnitude over the floor
-- would drag a mean that included it up by 20 dB, so the skirt is what makes the figure
-- mean anything.
check('the lines and their skirts stay out of the noise mean', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local p, i = {}, nil
  for i = 1, 256 do p[i] = 1e-10 end
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
  local _, flat = fftsa.thd_noise(256, 100)       -- no line at all
  p[61] = 1.0                                     -- and now a very loud one
  local _, withline = fftsa.thd_noise(256, 100)
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  -- Both -100 dBV: the only bins that changed are excluded ones.
  return near(flat, -100.0, 0.01) and near(withline, -100.0, 0.05),
         string.format('flat=%s with a 1 V line=%s, both want -100.0',
                       tostring(flat), tostring(withline))
end)())
-- A fundamental above half the window has no harmonic inside it, so there is no THD to
-- report. Reporting 0.00% there would read as a clean signal.
check('no harmonic in the window is --- and not zero per cent', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local p, i = {}, nil
  for i = 1, 256 do p[i] = 1e-10 end
  p[101] = 1.0                                    -- 10 kHz, window stops at 13 kHz
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
  local thd, ndb, nh, snr = fftsa.thd_noise(256, 100)
  local txt = fftsa.sg_thd_text(thd, snr, ndb)
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  return thd == nil and nh == 0 and ndb ~= nil
         and string.find(txt, 'THD: ---', 1, true) == 1
         and string.find(txt, 'Noise Floor: -100.0 dBV', 1, true) ~= nil,
         string.format('thd=%s harmonics=%s [%s]', tostring(thd), tostring(nh), txt)
end)())
-- Each format with the sample count that selects it, both gates asserted at the threshold and
-- below it, and the clipped case that carries no decimals at all.
check('the THD decimals follow the sample count', (function()
  -- 86.27, not 86.25: a half-way value makes the test depend on how %.1f breaks ties.
  local a = fftsa.sg_thd_text(0.4237, 86.27, -102.34, 4096)
  local a3 = fftsa.sg_thd_text(0.4237, 86.27, -102.34, fftsa.sg_thd_n3)
  local a4 = fftsa.sg_thd_text(0.4237, 86.27, -102.34, fftsa.sg_thd_n4)
  local b = fftsa.sg_thd_text(143.7, 12.04, -98.0, 16384)
  local c = fftsa.sg_thd_text(nil, nil, nil)
  local e = fftsa.sg_thd_text(nil, nil, -110.23)
  local f = fftsa.sg_thd_text(nil, 53.1, -80.2)
  -- The pair the third decimal exists for, and the same pair below the threshold, where it
  -- collapses -- without that half the gate is not a gate.
  local lo = fftsa.sg_thd_text(0.016, 90.0, -100.0, fftsa.sg_thd_n3)
  local hi = fftsa.sg_thd_text(0.019, 90.0, -100.0, fftsa.sg_thd_n3)
  -- And the pair the fourth exists for: 0.0163 % and 0.0165 % are both 0.016 % at three.
  local lo4 = fftsa.sg_thd_text(0.01632, 90.0, -100.0, fftsa.sg_thd_n4)
  local hi4 = fftsa.sg_thd_text(0.01648, 90.0, -100.0, fftsa.sg_thd_n4)
  return a == 'THD: 0.42%    S/N: 86.3 dB    Noise Floor: -102.3 dBV'
         and a3 == 'THD: 0.424%    S/N: 86.3 dB    Noise Floor: -102.3 dBV'
         and a4 == 'THD: 0.4237%    S/N: 86.3 dB    Noise Floor: -102.3 dBV'
         and b == 'THD: 144%    S/N: 12.0 dB    Noise Floor: -98.0 dBV'
         and c == 'THD: NoSig    S/N: NoSig    Noise Floor: --- dBV'
         -- Neither ratio reads NoSig; a signal with no harmonic in the window keeps its
         -- S/N and dashes the THD alone. The labels never move.
         and e == 'THD: NoSig    S/N: NoSig    Noise Floor: -110.2 dBV'
         and f == 'THD: ---    S/N: 53.1 dB    Noise Floor: -80.2 dBV'
         and string.find(lo, 'THD: 0.016%', 1, true) == 1
         and string.find(hi, 'THD: 0.019%', 1, true) == 1
         and fftsa.sg_thd_text(0.016, 90.0, -100.0, 4096)
             == fftsa.sg_thd_text(0.019, 90.0, -100.0, 4096)
         and string.find(lo4, 'THD: 0.0163%', 1, true) == 1
         and string.find(hi4, 'THD: 0.0165%', 1, true) == 1
         and fftsa.sg_thd_text(0.01632, 90.0, -100.0, fftsa.sg_thd_n3)
             == fftsa.sg_thd_text(0.01648, 90.0, -100.0, fftsa.sg_thd_n3),
         string.format('[%s] / [%s] / [%s] / [%s] / [%s] / [%s] / [%s]',
                       a, a3, a4, b, lo, lo4, hi4)
end)())
-- The gates have to be wired to the primitive and not only to the formatter: sg_show_thd reads
-- dsp.fft.samples, so a plan at each threshold prints the extra decimal on the glass and one
-- below it does not.
check('the drawn line takes its decimals from the committed plan', (function()
  if fftsa.sg_thd == nil then return false, 'no THD object on the screen' end
  local savedist, saven = dsp.distortion, dsp.fft.samples
  local sd, st, sf = dsp.dirty, dsp.dirty_tables, dsp.dirty_filter
  dsp.distortion = function() return 0.00016, 90.0, -100.0 end
  local function draw(n)
    dsp.fft.samples = n
    fftsa.sg_thd_last = nil
    fftsa.sg_show_thd()
    return OBJ[fftsa.sg_thd].text
  end
  local short, mid = draw(4096), draw(fftsa.sg_thd_n3)
  local long = draw(fftsa.sg_thd_n4)
  dsp.distortion, dsp.fft.samples = savedist, saven
  -- The sample count is a plan attribute, so the writes above dirtied it. Put the
  -- bookkeeping back as well as the value, or the next test commits when it should not.
  dsp.dirty, dsp.dirty_tables, dsp.dirty_filter = sd, st, sf
  return string.find(short, 'THD: 0.02%', 1, true) == 1
         and string.find(mid, 'THD: 0.016%', 1, true) == 1
         and string.find(long, 'THD: 0.0160%', 1, true) == 1,
         string.format('[%s] / [%s] / [%s]', short, mid, long)
end)())
-- IMD, BESIDE THD AND NEVER IN PLACE OF IT.
--
-- With a pair in the span THD is still the harmonics of the louder tone, and still dashes when
-- none of them fits the span -- which is exactly what a 19 + 20 kHz pair read over 10 Hz to
-- 24 kHz does, the 2nd harmonic of either being past the top. IMD is the figure that case was
-- missing, so it rides on the same line. And with no second tone the line must be what it
-- always was, character for character: nothing downstream parses it, but a user reads it.
check('with no second tone the line is character for character what it always was', (function()
  local nan = 0 / 0
  local cases = {
    { 0.4237, 86.27, -102.34, 4096 }, { 0.4237, 86.27, -102.34, fftsa.sg_thd_n4 },
    { 143.7, 12.04, -98.0, 16384 }, { nil, nil, nil }, { nil, nil, -110.23 },
    { nil, 53.1, -80.2 }, { nan, nan, nan },
  }
  local bad, i = nil, nil
  for i = 1, table.getn(cases) do
    local a = cases[i]
    local plain = fftsa.sg_thd_text(a[1], a[2], a[3], a[4])
    -- State nil, state 0, and a stray figure that state 0 says is not there: one line.
    if plain ~= fftsa.sg_thd_text(a[1], a[2], a[3], a[4], false, nil, nil)
       or plain ~= fftsa.sg_thd_text(a[1], a[2], a[3], a[4], false, nil, 0)
       or plain ~= fftsa.sg_thd_text(a[1], a[2], a[3], a[4], false, 0.05, 0) then
      bad = i
    end
  end
  return bad == nil, 'case ' .. tostring(bad)
end)())
check('a pair puts IMD between THD and S/N, in the decimals the record earns', (function()
  local a4 = fftsa.sg_thd_text(0.0082, 78.9, -120.8, fftsa.sg_thd_n4, false, 0.0742, 2)
  local a3 = fftsa.sg_thd_text(0.0082, 78.9, -120.8, fftsa.sg_thd_n3, false, 0.0742, 2)
  local a2 = fftsa.sg_thd_text(0.0082, 78.9, -120.8, 4096, false, 0.0742, 2)
  local big = fftsa.sg_thd_text(0.0082, 78.9, -120.8, 32768, false, 143.7, 2)
  return a4 == 'THD: 0.0082%    IMD: 0.0742%    S/N: 78.9 dB    Noise Floor: -120.8 dBV'
         and a3 == 'THD: 0.008%    IMD: 0.074%    S/N: 78.9 dB    Noise Floor: -120.8 dBV'
         and a2 == 'THD: 0.01%    IMD: 0.07%    S/N: 78.9 dB    Noise Floor: -120.8 dBV'
         and big == 'THD: 0.0082%    IMD: 144%    S/N: 78.9 dB    Noise Floor: -120.8 dBV',
         string.format('[%s] / [%s] / [%s] / [%s]', a4, a3, a2, big)
end)())
-- The capture this was built from: 19 and 20 kHz at -6 dBV through a 32,768-point Kaiser 18,
-- read over 10 Hz to 24 kHz. THD has no harmonic to read, and IMD is the 18 and 21 kHz products.
check('the 19 + 20 kHz pair over 10 Hz to 24 kHz dashes THD and reads IMD', (function()
  local t = fftsa.sg_thd_text(nil, 77.9, -120.3, 32768, false, 0.0721, 2)
  return t == 'THD: ---    IMD: 0.0721%    S/N: 77.9 dB    Noise Floor: -120.3 dBV', t
end)())
check('a pair with no product in the span dashes IMD, beside whatever THD reads', (function()
  local a = fftsa.sg_thd_text(0.0082, 78.9, -120.8, 32768, false, nil, 1)
  local b = fftsa.sg_thd_text(nil, 78.9, -120.8, 32768, false, nil, 1)
  -- A figure handed over with state 1 is not trusted: 0.0 would read as a perfect pair.
  local c = fftsa.sg_thd_text(0.0082, 78.9, -120.8, 32768, false, 0.0, 1)
  return a == 'THD: 0.0082%    IMD: ---    S/N: 78.9 dB    Noise Floor: -120.8 dBV'
         and b == 'THD: ---    IMD: ---    S/N: 78.9 dB    Noise Floor: -120.8 dBV'
         and c == a, string.format('[%s] / [%s]', a, b)
end)())
check('over-range and no-signal show no IMD, whatever state they are handed', (function()
  local over = fftsa.sg_thd_text(0.42, 86.3, -102.3, 16384, true, 0.07, 2)
  local nosig = fftsa.sg_thd_text(nil, nil, nil, 16384, false, 0.07, 2)
  return over == 'THD: ---    S/N: ---    Noise Floor: --- dBV'
         and nosig == 'THD: NoSig    S/N: NoSig    Noise Floor: --- dBV',
         string.format('[%s] / [%s]', over, nosig)
end)())
check('an IMD that is not a number reads as dashes, not as a number', (function()
  local nan = 0 / 0
  local t = fftsa.sg_thd_text(0.0082, 78.9, -120.8, 32768, false, nan, 2)
  return string.find(t, 'IMD: ---', 1, true) ~= nil and string.find(t, 'nan', 1, true) == nil,
         t
end)())
-- The longest line there can be, a pair with every figure at the most digits, against the
-- glass. The 51 characters of "THD: ---    S/N: 77.9 dB    Noise Floor: -120.3 dBV" measure 344
-- pixels on the instrument's own capture, 6.7 a character, so a hundred characters is 670 of
-- the 792 the line has before it runs off the screen.
check('the longest line with IMD on it still fits the screen', (function()
  local t = fftsa.sg_thd_text(99.9999, -120.5, -139.9, fftsa.sg_thd_n4, false, 99.9999, 2)
  local u = fftsa.sg_thd_text(0.0082, 78.9, -120.8, fftsa.sg_thd_n4, false, 0.0742, 2)
  return string.len(t) <= 100 and string.len(u) <= 100,
         string.format('%d and %d characters', string.len(t), string.len(u))
end)())
-- And through the primitive that draws it, with the fractions the DSP hands over: IMD is
-- scaled to a percentage on the way, as THD is.
check('the drawn line carries IMD as a percentage, from the fractions the DSP returns', (function()
  if fftsa.sg_thd == nil then return false, 'no THD object on the screen' end
  local keepd, saven = fftsa.distortion, dsp.fft.samples
  local sd, st, sf = dsp.dirty, dsp.dirty_tables, dsp.dirty_filter
  local answer
  fftsa.distortion = function() return answer.thd, answer.snr, answer.noise, answer.imd, answer.st end
  local function draw(a)
    answer = a
    dsp.fft.samples = fftsa.sg_thd_n4
    fftsa.sg_thd_last = nil
    fftsa.sg_show_thd()
    return OBJ[fftsa.sg_thd].text
  end
  local pair  = draw({ thd = 0.00016, snr = 90.0, noise = -100.0, imd = 0.00072, st = 2 })
  local alone = draw({ thd = 0.00016, snr = 90.0, noise = -100.0, imd = nil, st = 0 })
  local none  = draw({ thd = nil, snr = 77.9, noise = -120.3, imd = 0.000721, st = 2 })
  local dash  = draw({ thd = 0.00016, snr = 90.0, noise = -100.0, imd = nil, st = 1 })
  fftsa.distortion, dsp.fft.samples = keepd, saven
  dsp.dirty, dsp.dirty_tables, dsp.dirty_filter = sd, st, sf
  return pair == 'THD: 0.0160%    IMD: 0.0720%    S/N: 90.0 dB    Noise Floor: -100.0 dBV'
         and alone == 'THD: 0.0160%    S/N: 90.0 dB    Noise Floor: -100.0 dBV'
         and none == 'THD: ---    IMD: 0.0721%    S/N: 77.9 dB    Noise Floor: -120.3 dBV'
         and dash == 'THD: 0.0160%    IMD: ---    S/N: 90.0 dB    Noise Floor: -100.0 dBV',
         string.format('[%s] / [%s] / [%s] / [%s]', pair, alone, none, dash)
end)())
-- The DMM runs the compiled DSP it installed FIRST this power-on session, whichever build that
-- was, so a newer app can be drawing from an older image whose results lack the figure the line
-- would carry. Build 9.59 went onto an instrument that had not been power cycled since 9.58 and
-- showed no IMD, with nothing on the glass to say why. The line says so, in the place the
-- figure would have been -- and says nothing in every other case.
check('an older DSP image is named on the line, and only on the compiled path', (function()
  if fftsa.sg_thd == nil then return false, 'no THD object on the screen' end
  local keepd, keepnl, keepf, saven = fftsa.distortion, fftsa.nl, fftsa.nl_frame, dsp.fft.samples
  local keepn = fftsa.n
  local sd, st, sf = dsp.dirty, dsp.dirty_tables, dsp.dirty_filter
  fftsa.distortion = function() return 0.00016, 90.0, -100.0, nil, 0 end
  local function draw(nlt, frame)
    fftsa.nl, fftsa.nl_frame = nlt, frame
    -- The compiled path reads the size of the completed transform from fftsa.n, the interpreted
    -- one from the plan: both at the fourth decimal, so the five lines are comparable.
    dsp.fft.samples, fftsa.n = fftsa.sg_thd_n4, fftsa.sg_thd_n4
    fftsa.sg_thd_last = nil
    fftsa.sg_show_thd()
    return OBJ[fftsa.sg_thd].text
  end
  local plain  = 'THD: 0.0160%    S/N: 90.0 dB    Noise Floor: -100.0 dBV'
  local old    = draw({ image_stale = true }, true)
  local cur    = draw({ image_stale = false }, true)
  local unset  = draw({}, true)
  local nonl   = draw(nil, true)
  local interp = draw({ image_stale = true }, false)
  fftsa.distortion, fftsa.nl, fftsa.nl_frame, dsp.fft.samples = keepd, keepnl, keepf, saven
  fftsa.n = keepn
  dsp.dirty, dsp.dirty_tables, dsp.dirty_filter = sd, st, sf
  return old == plain .. '    Old DSP image: power-cycle DMM'
         and cur == plain and unset == plain and nonl == plain and interp == plain,
         string.format('[%s] / [%s] / [%s] / [%s] / [%s]', old, cur, unset, nonl, interp)
end)())
-- And it still fits: the note is added to a line that may already carry IMD, and the line has
-- 792 pixels at 6.7 a character before it runs off the screen.
check('the note on the longest line still fits the screen', (function()
  local keepnl, keepf = fftsa.nl, fftsa.nl_frame
  fftsa.nl, fftsa.nl_frame = { image_stale = true }, true
  local t = fftsa.sg_thd_text(99.9999, -120.5, -139.9, fftsa.sg_thd_n4, false, 99.9999, 2)
            .. fftsa.sg_stale_note()
  local u = fftsa.sg_thd_text(0.0082, 78.9, -120.8, fftsa.sg_thd_n4, false, 0.0742, 2)
            .. fftsa.sg_stale_note()
  fftsa.nl, fftsa.nl_frame = keepnl, keepf
  return string.len(t) <= 116 and string.len(u) <= 116,
         string.format('%d and %d characters', string.len(t), string.len(u))
end)())
-- The interpreted reference has no second-tone figure, and its fourth result is a frequency:
-- it must never be mistaken for one.
check('the interpreted path hands the line no IMD, and not its fundamental in the slot', (function()
  local keep = dsp.distortion
  dsp.distortion = function() return 0.00016, 90.0, -100.0, 6000.0 end
  local thd, snr, ndb, imd, st = fftsa.distortion()
  dsp.distortion = keep
  return thd == 0.00016 and snr == 90.0 and ndb == -100.0 and imd == nil and st == 0,
         string.format('imd=%s state=%s', tostring(imd), tostring(st))
end)())
-- Nothing to measure must not raise: thd_noise runs inside the tick, and the tick runs
-- inside the frame.
check('thd_noise is total against a missing or useless spectrum', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local cases = {
    function() fftsa.fft_pwr = nil  return fftsa.thd_noise(256, 100) end,
    function() return fftsa.thd_noise(nil, 100) end,
    function() return fftsa.thd_noise(256, nil) end,
    function() return fftsa.thd_noise(256, 0) end,
    function() return fftsa.thd_noise(4, 100) end,
    function() fftsa.fft_pwr = {} return fftsa.thd_noise(256, 100) end,
    function() local p, i = {}, nil
               for i = 1, 256 do p[i] = 0 end
               fftsa.fft_pwr = p return fftsa.thd_noise(256, 100) end,
  }
  local i, bad = nil, nil
  for i = 1, table.getn(cases) do
    local ok, t, n = pcall(cases[i])
    if not ok then bad = string.format('case %d raised: %s', i, tostring(t)) end
    fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  end
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  return bad == nil, bad or (table.getn(cases) .. ' cases, none raised')
end)())
-- A shorted input has no fundamental: the strongest bin is a noise peak, and both ratios
-- built on it are arithmetic about nothing -- 31.84% and -22.0 dB were measured on the
-- instrument at 16384 samples before the margin went in. The floor still reports, because
-- shorted it is the instrument's own.
check('a spectrum with no tone in it reports NoSig, and still the floor', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local p, i = {}, nil
  for i = 1, 256 do p[i] = 1e-10 end
  -- A noise peak 17 dB over the mean, which is what 8192 bins of noise actually produce.
  p[77] = 1e-10 * 50
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
  local thd, ndb, nh, snr = fftsa.thd_noise(256, 100)
  local txt = fftsa.sg_thd_text(thd, snr, ndb)
  -- And a real tone in the same spectrum must still be measured.
  p[60] = 1.0
  p[120] = 0.0025
  local thd2, ndb2, nh2, snr2 = fftsa.thd_noise(256, 100)
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  return thd == nil and snr == nil and nh == 0 and ndb ~= nil
         and string.find(txt, 'THD: NoSig', 1, true) == 1
         and string.find(txt, 'S/N: NoSig', 1, true) ~= nil
         and string.find(txt, 'Noise Floor: -100.0 dBV', 1, true) ~= nil
         and thd2 ~= nil and snr2 ~= nil and nh2 == 1,
         string.format('[%s]; with a tone thd=%s snr=%s harmonics=%s', txt,
                       tostring(thd2), tostring(snr2), tostring(nh2))
end)())
-- The skirt follows the WINDOW, because inside the main lobe the bins hold signal. A fixed
-- 3 capped reportable S/N at 38.5 dB on Kaiser 18 against the 124.9 dB the window allows,
-- measured in the C suite over the same arithmetic.
check('the skirt is the window lobe plus a guard bin', (function()
  local w0, b0 = fftsa.win_i, fftsa.kbeta_i
  local got, want, bad = {}, {2 + 1, 3 + 1, 4 + 1}, nil
  local i
  for i = 1, 3 do
    fftsa.win_i = i
    got[i] = fftsa.thd_skirt()
    if got[i] ~= want[i] then
      bad = string.format('window %d gave %d, want %d', i, got[i], want[i])
    end
  end
  -- Kaiser: ceil(sqrt(1 + (beta/pi)^2)) + 1, which is 7 at beta 18 and 3 at beta 4.
  fftsa.win_i = 4
  local kw = {3, 4, 5, 5, 6, 7}
  for i = 1, 6 do
    fftsa.kbeta_i = i
    local k = fftsa.thd_skirt()
    if k ~= kw[i] then
      bad = string.format('Kaiser beta %d gave %d, want %d', fftsa.kbetas[i], k, kw[i])
    end
  end
  fftsa.win_i, fftsa.kbeta_i = w0, b0
  return bad == nil, bad or string.format('%d %d %d then Kaiser 3..7', got[1], got[2], got[3])
end)())
-- And the skirt actually REACHES thd_noise, not just thd_skirt(). Two lines closer than a
-- skirt are unresolvable, so a harmonic inside it is not counted: with the fundamental four
-- bins from DC its second harmonic is eight, which Hann's skirt of 3 resolves and Kaiser
-- 18's skirt of 7 does not. Asserted through THD, which is the figure that changes.
check('the window skirt decides which harmonics are resolvable', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local w0, b0 = fftsa.win_i, fftsa.kbeta_i
  local p, i = {}, nil
  for i = 1, 256 do p[i] = 1e-10 end
  p[5] = 1.0        -- four bins from DC
  p[9] = 0.0025     -- its second harmonic, eight bins from DC: 0.05 V, so 5%
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
  fftsa.win_i = 1                            -- Hann, skirt 3: 9 > 5 + 3, so resolvable
  local hann = fftsa.thd_noise(256, 100)
  fftsa.win_i, fftsa.kbeta_i = 4, 6          -- Kaiser 18, skirt 7: 9 <= 5 + 7, so not
  local kaiser = fftsa.thd_noise(256, 100)
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  fftsa.win_i, fftsa.kbeta_i = w0, b0
  return hann ~= nil and near(hann, 5.0, 0.05)
         and (kaiser == nil or kaiser < 0.1),
         string.format('Hann %s%%, Kaiser 18 %s%%', tostring(hann), tostring(kaiser))
end)())
-- A shorted input has no fundamental: the strongest bin is a noise peak, and both ratios
-- built on it are arithmetic about nothing -- 31.84% and -22.0 dB were measured on the
-- instrument at 16384 samples before the margin went in. The floor still reports, because
-- shorted it is the instrument's own.
check('a spectrum with no tone in it reports NoSig, and still the floor', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local p, i = {}, nil
  for i = 1, 256 do p[i] = 1e-10 end
  -- A noise peak 17 dB over the mean, which is what 8192 bins of noise actually produce.
  p[77] = 1e-10 * 50
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
  local thd, ndb, nh, snr = fftsa.thd_noise(256, 100)
  local txt = fftsa.sg_thd_text(thd, snr, ndb)
  -- And a real tone in the same spectrum must still be measured.
  p[60] = 1.0
  p[120] = 0.0025
  local thd2, ndb2, nh2, snr2 = fftsa.thd_noise(256, 100)
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  return thd == nil and snr == nil and nh == 0 and ndb ~= nil
         and string.find(txt, 'THD: NoSig', 1, true) == 1
         and string.find(txt, 'S/N: NoSig', 1, true) ~= nil
         and string.find(txt, 'Noise Floor: -100.0 dBV', 1, true) ~= nil
         and thd2 ~= nil and snr2 ~= nil and nh2 == 1,
         string.format('[%s]; with a tone thd=%s snr=%s harmonics=%s', txt,
                       tostring(thd2), tostring(snr2), tostring(nh2))
end)())
-- The skirt follows the WINDOW, because inside the main lobe the bins hold signal. A fixed
-- 3 capped reportable S/N at 38.5 dB on Kaiser 18 against the 124.9 dB the window allows,
-- measured in the C suite over the same arithmetic.
check('the skirt is the window lobe plus a guard bin', (function()
  local w0, b0 = fftsa.win_i, fftsa.kbeta_i
  local got, want, bad = {}, {2 + 1, 3 + 1, 4 + 1}, nil
  local i
  for i = 1, 3 do
    fftsa.win_i = i
    got[i] = fftsa.thd_skirt()
    if got[i] ~= want[i] then
      bad = string.format('window %d gave %d, want %d', i, got[i], want[i])
    end
  end
  -- Kaiser: ceil(sqrt(1 + (beta/pi)^2)) + 1, which is 7 at beta 18 and 3 at beta 4.
  fftsa.win_i = 4
  local kw = {3, 4, 5, 5, 6, 7}
  for i = 1, 6 do
    fftsa.kbeta_i = i
    local k = fftsa.thd_skirt()
    if k ~= kw[i] then
      bad = string.format('Kaiser beta %d gave %d, want %d', fftsa.kbetas[i], k, kw[i])
    end
  end
  fftsa.win_i, fftsa.kbeta_i = w0, b0
  return bad == nil, bad or string.format('%d %d %d then Kaiser 3..7', got[1], got[2], got[3])
end)())
-- The firmware implements a >= b as not (a < b), so every NON-STRICT comparison with a NaN
-- comes out TRUE: measured, nan >= 0 and nan <= 1/0 are both true while nan > 0 is false.
-- Host Lua is IEEE and cannot reproduce that, so these cases pass here either way -- they
-- pin the intended behaviour, and the explicit p == p guards are what deliver it on the
-- instrument.
check('a NaN bin does not take the noise figures down with it', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local nan, inf = 0 / 0, 1 / 0
  local bad, which = nil, nil
  for which = 1, 2 do
    local p, i = {}, nil
    for i = 1, 256 do p[i] = 1e-10 end
    p[60] = 1.0
    p[120] = 0.0025
    p[90] = (which == 1) and nan or inf
    fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 100
    fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 13000, 0
    local thd, ndb, nh, snr = fftsa.thd_noise(256, 100)
    -- The other 115 good bins must still give a floor, and none of the three may be a
    -- NaN or an infinity on the glass.
    if ndb == nil then bad = 'case ' .. which .. ': one bad bin lost the floor entirely'
    elseif ndb ~= ndb or ndb >= 1e308 then bad = 'case ' .. which .. ': floor is ' .. tostring(ndb)
    elseif not near(ndb, -100.0, 0.5) then bad = 'case ' .. which .. ': floor ' .. tostring(ndb)
    elseif snr ~= nil and snr ~= snr then bad = 'case ' .. which .. ': snr is a NaN'
    elseif thd ~= nil and thd ~= thd then bad = 'case ' .. which .. ': thd is a NaN' end
  end
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  return bad == nil, bad or 'a NaN bin and an infinite bin, both survived'
end)())
-- Mains pickup is not the signal. A floating input read 60 Hz at -25.4 dBV with harmonics
-- out to 540, and reported the hum's own distortion as 11.04% over a -105.2 dBV floor.
-- Bins at 10 Hz here, so 50 and 60 Hz and their multiples all land on bin centres.
check('mains and its harmonics do not become the fundamental', (function()
  local pwr, nb, bh = fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz
  local lo, hi, kdc = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc
  local bad = nil
  local function spectrum(fill)
    local p, i = {}, nil
    for i = 1, 256 do p[i] = 1e-12 end
    fill(p)
    fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = p, 256, 10
    fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = 0, 2550, 0
    return p
  end
  -- 60 Hz hum with harmonics, every one under -22 dBV: nothing here is a signal.
  spectrum(function(p) p[7], p[13], p[19], p[55] = 1e-3, 1e-5, 1e-6, 1e-7 end)
  local t, nd, nh, s = fftsa.thd_noise(256, 10)
  if t ~= nil or s ~= nil then
    bad = string.format('60 Hz hum read as a signal: thd=%s snr=%s', tostring(t), tostring(s))
  elseif nd == nil then bad = '60 Hz hum lost the floor' end
  -- 50 Hz, for Europe, with its harmonics.
  spectrum(function(p) p[6], p[11], p[16] = 1e-3, 1e-5, 1e-6 end)
  local t2, nd2, _, s2 = fftsa.thd_noise(256, 10)
  if bad == nil and (t2 ~= nil or s2 ~= nil) then
    bad = string.format('50 Hz hum read as a signal: thd=%s snr=%s', tostring(t2), tostring(s2))
  end
  -- A real tone WEAKER than the hum still wins, because the hum is passed over.
  spectrum(function(p) p[7], p[13], p[124] = 1e-3, 1e-5, 1e-4 end)
  local t3, _, _, s3 = fftsa.thd_noise(256, 10)
  local f3 = fftsa.thd_f0_hz
  if bad == nil and s3 == nil then bad = 'a 1230 Hz tone under the hum was missed' end
  -- A LOUD mains-frequency tone is a tone: -22 dBV is the line, and 0 dBV is over it.
  spectrum(function(p) p[7] = 1.0 end)
  local _, _, _, s4 = fftsa.thd_noise(256, 10)
  if bad == nil and s4 == nil then bad = 'a 0 dBV 60 Hz tone was discounted as hum' end
  -- And a quiet tone on a mains multiple ABOVE the cutoff is a tone: 1200 Hz is 20 x 60.
  spectrum(function(p) p[121] = 1e-4 end)
  local _, _, _, s5 = fftsa.thd_noise(256, 10)
  if bad == nil and s5 == nil then bad = 'a 1200 Hz tone was discounted as a mains multiple' end
  fftsa.fft_pwr, fftsa.sg_nbins, fftsa.binhz = pwr, nb, bh
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.fft_kdc = lo, hi, kdc
  return bad == nil, bad or 'hum at 50 and 60 discounted, real tones kept'
end)())
-- A NaN must not reach the glass as "nan". This firmware's >= is true for a NaN, so every
-- formatter that branches on a magnitude takes its first branch and prints one; the
-- explicit v == v tests are what give dashes instead. Host Lua is IEEE and takes the LAST
-- branch, which prints "nan" too, so this case is meaningful in both.
check('a NaN never reaches a formatted field', (function()
  local nan = 0 / 0
  local bad = nil
  local t = fftsa.sg_thd_text(nan, nan, nan)
  if string.find(t, 'nan', 1, true) ~= nil then bad = 'thd line: ' .. t end
  if bad == nil and string.find(t, 'THD: ---', 1, true) ~= 1 then bad = 'thd not dashed: ' .. t end
  -- The peak table's own two formatters, through the real draw.
  local h = fftsa.sg_pk_f[1]
  local bi, bv = {1}, {nan}
  local ok, err = pcall(function() fftsa.sg_show_peaks_now(bi, bv, 1, nan) end)
  if bad == nil and not ok then bad = 'the peak draw raised: ' .. tostring(err) end
  if bad == nil and string.find(OBJ[h].text or '', 'nan', 1, true) ~= nil then
    bad = 'peak field: ' .. tostring(OBJ[h].text)
  end
  return bad == nil, bad or string.format('[%s] and peak [%s]', t, tostring(OBJ[h].text))
end)())
-- The settings line records every input when it fails, so a recurrence of the format error
-- that could not be explained comes with the values attached.
check('a failed settings line records the state, not just the message', (function()
  local real = fftsa.sg_xunit_text
  fftsa.sg_xunit_text = function() error('forced', 0) end
  fftsa.sg_write_xunit()
  fftsa.sg_xunit_text = real
  local e = tostring(fftsa.lasterr)
  fftsa.sg_write_xunit()
  local want = {'forced', 'n=', 'fs=', 'fs_acq=', 'range=', 'binhz=', 'term='}
  local i, bad = nil, nil
  for i = 1, table.getn(want) do
    if string.find(e, want[i], 1, true) == nil then bad = 'missing ' .. want[i] .. ': ' .. e end
  end
  return bad == nil, bad or e
end)())
-- The whole line, against a literal, for a state pinned here. Probing for the pieces one
-- at a time passes on a line that has them in any arrangement, and the arrangement is the
-- feature: this is the only place the applied settings read back without opening Options.
check('the legend carries the settings, not the axis units', (function()
  local fs, n, r, w = fftsa.fs, fftsa.n, fftsa.range, fftsa.win_i
  local lo, hi = fftsa.sg_flo_hz, fftsa.sg_fhi_hz
  local term = dmm.terminals
  fftsa.fs, fftsa.n, fftsa.range, fftsa.win_i = 100000, 512, 10, 1
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz = 10, 50000
  dmm.terminals = dmm.TERMINALS_FRONT
  local t = fftsa.sg_xunit_text()
  fftsa.fs, fftsa.n, fftsa.range, fftsa.win_i = fs, n, r, w
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz = lo, hi
  dmm.terminals = term
  -- The terminal selection is last on the line.
  return t == '512 pts   fs 100 kS/s   bin 195.31 Hz   acq 5.12 ms   Hann   10 V   FRONT', t
end)())
check('the graph starts at the top of the object area', fftsa.sg_gy == 0,
      'gy=' .. fftsa.sg_gy)
check('the graph and the peak table both fit the panel',
      fftsa.sg_gy + fftsa.sg_gh < fftsa.sg_pky
      and fftsa.sg_pky + (fftsa.sg_npeak / 2 - 1) * fftsa.sg_pkdy < fftsa.sg_xunit_y,
      string.format('graph %d..%d, peaks %d, legend %d', fftsa.sg_gy,
                    fftsa.sg_gy + fftsa.sg_gh, fftsa.sg_pky, fftsa.sg_xunit_y))
-- Measured noise floors are what pick both numbers: a DMM7510 reads -134 dBV on its 0.1 V
-- range and -129 on 1 V, where a DMM6500 reads -123 and -121. So -120 holds a DMM6500's own
-- floor within a few dB of the axis, and would leave the 7510's two quiet ranges underneath
-- it altogether.
check('a DMM6500 plots to -120 dBV on every range at the wide-bin counts', (function()
  local save = fftsa.model_str
  fftsa.model_str = 'DMM6500'
  local a, b, c = fftsa.sg_dbmin_for(0.1, 2048), fftsa.sg_dbmin_for(1, 2048),
                  fftsa.sg_dbmin_for(10, 2048)
  fftsa.model_str = save
  return a == -120 and b == -120 and c == -120,
         string.format('0.1 V %g, 1 V %g, 10 V %g at 2048', a, b, c)
end)())
-- The whole grid, because the rule has two inputs and a single pair of calls cannot show
-- which one carried the answer. Both halves of each count are asserted: the deeper floor on
-- 1 V and below, the shallow one on 10 V, whose own noise is nowhere near -120.
check('a narrow bin takes a DMM6500 1 V and below to -140', (function()
  local save = fftsa.model_str
  fftsa.model_str = 'DMM6500'
  local deep, shallow, i = 0, 0, nil
  for i = 1, table.getn(fftsa.sample_counts) do
    local n, j = fftsa.sample_counts[i], nil
    for j = 1, table.getn(fftsa.ranges) do
      local r = fftsa.ranges[j]
      local expect = -120
      if r <= fftsa.sg_dbmin_deep_vmax and n >= fftsa.sg_dbmin_deep_n then expect = -140 end
      local got = fftsa.sg_dbmin_for(r, n)
      if got ~= expect then
        fftsa.model_str = save
        return false, string.format('%g V at %d gave %g, wanted %g', r, n, got, expect)
      end
      if got == -140 then deep = deep + 1 else shallow = shallow + 1 end
    end
  end
  fftsa.model_str = save
  -- Pinned, so a threshold that swallows the whole list or none of it is caught: two counts
  -- at or above 16384, two ranges at or under 1 V.
  return deep == 4 and shallow == 14,
         string.format('%d deep, %d shallow over %d counts x %d ranges', deep, shallow,
                       table.getn(fftsa.sample_counts), table.getn(fftsa.ranges))
end)())
check('a DMM7510 plots to -140 on 1 V and below at every count, and -120 on 10 V',
      (function()
  local save = fftsa.model_str
  fftsa.model_str = 'DMM7510'
  local a, b, c = fftsa.sg_dbmin_for(0.1, 1024), fftsa.sg_dbmin_for(1, 1024),
                  fftsa.sg_dbmin_for(10, 32768)
  -- A range the list cannot produce takes the shallow floor, which is the one that cannot
  -- hide a trace under the bottom of the plot.
  local none, off = fftsa.sg_dbmin_for(nil, 32768), fftsa.sg_dbmin_for(100, 32768)
  fftsa.model_str = save
  return a == -140 and b == -140 and c == -120 and none == -120 and off == -120,
         string.format('0.1 V %g, 1 V %g, 10 V %g, nil %g, 100 V %g', a, b, c, none, off)
end)())
-- The model comes off the instrument and is read once. Without the re-read half, a cache
-- that never populated would pass the two checks above from their own assignments.
check('the model is read from localnode, once', (function()
  local save, node = fftsa.model_str, localnode
  fftsa.model_str = nil
  localnode = {model = 'DMM7510'}
  local first = fftsa.is_7510()
  localnode = {model = 'DMM6500'}
  local cached = fftsa.is_7510()                 -- the attribute moved; the answer must not
  fftsa.model_str = nil
  local reread = fftsa.is_7510()
  -- An instrument with no localnode at all must not raise: this runs inside apply().
  localnode, fftsa.model_str = nil, nil
  local ok, bare = pcall(function() return fftsa.sg_dbmin_for(0.1) end)
  localnode, fftsa.model_str = node, save
  return first == true and cached == true and reread == false
         and ok == true and bare == -120,
         string.format('7510 %s, cached %s, re-read %s, no localnode %s/%s',
                       tostring(first), tostring(cached), tostring(reread),
                       tostring(ok), tostring(bare))
end)())
-- Matched on the digits wherever they sit in the string, so a variant or a prefixed form is
-- still a DMM7510. The empty name and '751' are the two that must not match: a name too short
-- to hold the digits is what an instrument that answers oddly looks like.
check('the model match finds the digits anywhere in the name', (function()
  local save = fftsa.model_str
  local function is(m) fftsa.model_str = m return fftsa.is_7510() end
  local bare, pre, post = is('DMM7510'), is('MODEL DMM7510'), is('DMM7510-01')
  local other, empty, short = is('DMM6500'), is(''), is('751')
  fftsa.model_str = save
  return bare == true and pre == true and post == true
         and other == false and empty == false and short == false,
         string.format('bare %s prefixed %s suffixed %s, 6500 %s empty %s 751 %s',
                       tostring(bare), tostring(pre), tostring(post),
                       tostring(other), tostring(empty), tostring(short))
end)())
-- Against the floor in force, whichever model set it: at -140 a vfloor above it would clamp
-- every quiet bin 40 dB up and the deeper axis would be empty space.
check('the voltage floor is below the dB floor, so log10 never sees a zero',
      20 * math.log10(fftsa.sg_vfloor) < fftsa.sg_dbmin_deep
      and fftsa.sg_dbmin_deep < fftsa.sg_dbmin_std,
      string.format('vfloor %g = %.0f dBV against %g and %g', fftsa.sg_vfloor,
                    20 * math.log10(fftsa.sg_vfloor), fftsa.sg_dbmin_deep,
                    fftsa.sg_dbmin_std))
check('a bin under the floor is plotted AT the floor, not dropped', (function()
  local save = fftsa.fft_pwr
  fftsa.fft_pwr = {}
  for k = 1, fftsa.sg_nbins do fftsa.fft_pwr[k] = 1e-30 end   -- -300 dBV
  refill()
  local lo = nil
  for i = 1, fftsa.sg_buf.n do
    local v = fftsa.sg_buf.readings[i]
    if lo == nil or v < lo then lo = v end
  end
  fftsa.fft_pwr = save
  return lo == fftsa.sg_dbmin, 'lowest written = ' .. tostring(lo)
end)())
-- Every comparison with a NaN is false, so a `db < dbmin` test lets one through to
-- buffer.write.reading. Hardening only: no reachable NaN was found, so this feeds
-- one in by hand.
check('a NaN power bin is plotted at the floor, not written as a NaN', (function()
  local save = fftsa.fft_pwr
  fftsa.fft_pwr = {}
  for k = 1, fftsa.sg_nbins do fftsa.fft_pwr[k] = 1e-4 end
  fftsa.fft_pwr[40] = 0 / 0
  local ok = refill()
  local bad, seen = 0, nil
  for i = 1, fftsa.sg_buf.n do
    local v = fftsa.sg_buf.readings[i]
    if not (v >= fftsa.sg_dbmin and v <= fftsa.sg_dbmax) then
      bad = bad + 1
      seen = v
    end
  end
  fftsa.fft_pwr = save
  -- The premise: 0/0 really is a NaN in this interpreter, so the input was one.
  local nan = 0 / 0
  return ok and bad == 0 and not (nan == nan),
         string.format('%d written outside the axis (%s), 0/0 is %s', bad,
                       tostring(seen), tostring(nan))
end)())
-- A bin below the plot floor stays at that floor in the table.
check('the peak table dB column uses the same floor as the plot', (function()
  local save = fftsa.fft_pwr
  fftsa.fft_pwr = {}
  for k = 1, fftsa.sg_nbins do fftsa.fft_pwr[k] = 1e-30 end
  fftsa.fft_pwr[40] = 1e-26
  fftsa.sg_show_peaks_now({40}, {1e-26}, 1, 195.3125)
  local txt = obj_at(fftsa.sg_pk_d[1]).text
  fftsa.fft_pwr = save
  fftsa.sg_pk_last = nil                 -- let the next frame redraw the block
  return txt == '-120.0 dBV', tostring(txt)
end)())
-- Start 1999 / Stop 2000 is legal and leaves one plotted point, so the trace is a
-- dot and five peak rows read ---. The legend is the only place that can say why.
check('a span with almost no bins in it says so in the legend', (function()
  local lo, hi, bz = fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.binhz
  fftsa.binhz = 195.3125
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz = 1999, 2000
  local narrow = fftsa.sg_xunit_text()
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz = 10, 50000
  local wide = fftsa.sg_xunit_text()
  fftsa.sg_flo_hz, fftsa.sg_fhi_hz, fftsa.binhz = lo, hi, bz
  return string.find(narrow, 'only 1 bin in the span', 1, true) ~= nil
         and string.find(wide, 'in the span', 1, true) == nil,
         narrow .. ' | wide: ' .. wide
end)())
-- Pinned IN HERTZ, which is what makes the firmware's own labels read as frequency.
-- Scaled limits would still draw a trace -- the data is in the extra field -- but the
-- axis would be labelled in the wrong units, and that is invisible from inside Lua.
-- Read off what the WRITE recorded, not through display.graph.scalex's read-back: that
-- answers only on a graph with event generation enabled, so a test using it is asserting
-- the precondition as much as the pin, and gets nil the moment the app stops enabling it.
--
-- The wanted low edge comes from fftsa.sg_xwant(), the app's own function, rather than
-- being re-derived here. A copy of the rule in the test is a second rule: this check
-- carried `sg_flo_hz < binhz`, the bin-width test the source explicitly rejects in favour
-- of the plot-width one, and it agreed only because the suite runs at Start = 10 Hz.
check('the X axis is pinned to the window in hertz, not auto-ranged', (function()
  local lo, hi = OBJ[fftsa.sg_graph].xmin, OBJ[fftsa.sg_graph].xmax
  local want_lo, want_hi = fftsa.sg_xwant()
  if lo == nil or want_lo == nil then return false, 'no pin recorded' end
  return near(lo, want_lo, 1e-9) and near(hi, want_hi, 1e-9),
         string.format('pinned %g..%g, wanted %g..%g', lo, hi, want_lo, want_hi)
end)())
check('a changed span re-pins in hertz', (function()
  local g = fftsa.sg_graph
  fftsa.sg_set_xrange(8000, 16000)
  local ok1 = near(OBJ[g].xmin, 8000, 1e-9) and near(OBJ[g].xmax, 16000, 1e-9)
  fftsa.sg_set_xrange(8000, 8200)
  return ok1 and near(OBJ[g].xmin, 8000, 1e-9) and near(OBJ[g].xmax, 8200, 1e-9),
         string.format('narrow pinned to %g..%g', OBJ[g].xmin, OBJ[g].xmax)
end)())
-- The read-back and its precondition: "return values are only valid when the objects
-- event generation is set to ALL". The app registers EVENT_SCALE on the graph, so it
-- answers here; stripped of events it answers nil, and on the instrument -- before
-- anything was ever registered -- nil is exactly what it gave, with no event posted.
-- A view lock that skipped its pin on that nil did nothing at all on the glass and the
-- suite cannot see it through a mock that answers unconditionally.
check('a scale read-back answers only while event generation is on', (function()
  local g = fftsa.sg_graph
  local saved = display.events[g]
  -- Registered here rather than relying on whatever the app left behind: the point is
  -- the precondition, so the test has to set both sides of it itself.
  display.events[g] = nil
  local off_x, off_y = display.graph.scalex(g), display.graph.scaley(g)
  fftsa.sg_hook_scale()
  local on_x, on_y = display.graph.scalex(g), display.graph.scaley(g)
  display.events[g] = nil                  -- the app never does this; the firmware did
  local back_x = display.graph.scalex(g)
  display.events[g] = saved
  return off_x == nil and off_y == nil and on_x ~= nil and on_y ~= nil
         and back_x == nil,
         string.format('off %s, on %s, off again %s', tostring(off_x),
                       tostring(on_x), tostring(back_x))
end)())
-- Re-pinning makes the firmware redraw its own axis labels, which shows as flicker on
-- hardware, so only a changed span may pin.
check('setting a new span DOES re-pin', (function()
  local before = OBJ[fftsa.sg_graph].pins or 0
  fftsa.sg_set_xrange(4000, 20000)
  return (OBJ[fftsa.sg_graph].pins or 0) > before
end)())
fftsa.sg_set_xrange(fftsa.flo, fftsa.fhi)

-- a short capture must be REJECTED, not zero-padded into a false spectrum
SIG.short = true
local before = fftsa.shortreads
for _ = 1, 3 do fftsa.frame() end
check('short captures are rejected, not transformed', fftsa.shortreads == before + 3,
      'shortreads=' .. fftsa.shortreads)
check('a rejected short capture is not an error frame', fftsa.errcount == 0,
      'errcount=' .. fftsa.errcount)
SIG.short = false

-- A shorted input is a spectrum with no tone in it: every bin at the floor, no peak over the
-- threshold, the whole trace clamped to the axis minimum. Nothing else here drives that --
-- SIG.amp has never been zero in this file -- and it is the condition the instrument
-- bluescreens under, at pc=00318FC0 inside the graph widget's trace code. These cases say
-- whether the Lua path survives it, which is the half that can be answered offline.
local sf0, sa0, sd0 = SIG.f, SIG.amp, SIG.dc
SIG.f, SIG.amp, SIG.dc = 1000, 0, 0
local flat_ec, flat_er = fftsa.errcount, fftsa.errrun
local flat_raised, flat_why = false, nil
for _ = 1, 3 do
  local ok, err = pcall(function() fftsa.frame() end)
  if not ok then flat_raised, flat_why = true, err end
end
check('a capture with no tone in it draws frames without raising',
      not flat_raised and fftsa.errcount == flat_ec and fftsa.errrun == flat_er,
      string.format('raised=%s (%s), errcount %d->%d, errrun %d->%d',
                    tostring(flat_raised), tostring(flat_why), flat_ec, fftsa.errcount,
                    flat_er, fftsa.errrun))
-- The trace still has to be a full one at the floor. An empty or part-filled trace buffer is
-- the state the widget would be drawing when it died, so this is the case worth pinning.
check('and the trace is full, every point at the axis floor', (function()
  local tb = fftsa.sg_buf
  if tb == nil then return false, 'no trace buffer' end
  local n, i, off = tb.n, nil, 0
  for i = 1, n do
    if tb.readings[i] ~= fftsa.sg_dbmin then off = off + 1 end
  end
  return n == fftsa.sg_ncol and off == 0,
         string.format('%d of %d points written, %d not at the %g dB floor', n,
                       fftsa.sg_ncol, off, fftsa.sg_dbmin)
end)())
-- Six rows of a noise peak would be six arbitrary picks from a spectrum whose bins are equal.
check('and the peak table reports nothing rather than noise', (function()
  local shown, p = 0, nil
  for p = 1, fftsa.sg_npeak do
    local t = obj_at(fftsa.sg_pk_v[p]).text
    if t ~= nil and t ~= '' and t ~= '---' then shown = shown + 1 end
  end
  return shown == 0, shown .. ' of ' .. fftsa.sg_npeak .. ' rows carry a voltage'
end)())
SIG.f, SIG.amp, SIG.dc = sf0, sa0, sd0
fftsa.frame()

-- Nothing may be assembled where the operator can watch it happen. The cover is
-- what prevents it, and the mock's born_on is the only thing that can see it.
print('\nloading cover (real code)')
check('nothing on the spectrum screen was created while it was on show',
      born_in_view(fftsa.sg_scr) == 0, 'in view=' .. born_in_view(fftsa.sg_scr))
check('nothing on the options form was created while it was on show',
      born_in_view(fftsa.optscr) == 0, 'in view=' .. born_in_view(fftsa.optscr))
-- The cover is allocated once and outlives the build, because Apply raises it again
-- for the 0.3 s the window tables take to rebuild. Creating and deleting one per
-- raise would cycle two pool objects every time.
check('the cover is still allocated after start()', fftsa.loadscr ~= nil)
check('and the spectrum screen is the one on show', display.active == fftsa.sg_scr)
check('raising the cover creates nothing', (function()
  local before = live()
  fftsa.loading_front()
  local mid = live()
  fftsa.show_main()
  return mid == before and live() == before
end)())
check('intentional loading disarms Back until Apply leaves the cover', (function()
  local cover = fftsa.loadscr
  local apply = fftsa.apply
  local safe = false
  fftsa.apply = function()
    safe = display.active == cover and display.events[cover][display.EVENT_PRESS] == nil
    return apply()
  end
  fftsa.options()
  local applied = fftsa.options_apply()
  fftsa.apply = apply
  return applied and safe and display.active == fftsa.sg_scr
         and type(display.events[cover][display.EVENT_PRESS]) == 'string'
end)())

check('hardware Back from spectrum to the cover exits instead of leaving Loading', (function()
  local cover = fftsa.loadscr
  local handler = display.events[cover][display.EVENT_PRESS]
  -- Firmware selects its previous screen, then dispatches the screen's on-show event.
  -- This intentionally bypasses loading_front(), the app's own way of showing it.
  display.changescreen(cover)
  if handler ~= nil then assert(loadstring(handler))() end
  local exited = display.active == display.SCREEN_HOME and fftsa.loadscr == nil
                 and fftsa.sg_scr == nil and live('timer') == 0
  fftsa.start()
  return exited
end)())
-- The control: without the cover both screens build in full view. Without this the
-- two checks above pass whether the cover works or not.
check('and that check has teeth -- without the cover, both screens build in view',
      (function()
  local real = fftsa.loading_front
  fftsa.loading_front = function() return false end
  fftsa.stop()
  fftsa.start()
  local n = born_in_view(fftsa.sg_scr) + born_in_view(fftsa.optscr)
  fftsa.loading_front = real
  fftsa.stop()
  fftsa.start()
  return n > 0, 'in view=' .. n
end)())
check('and the cover is raised again after the rebuild',
      born_in_view(fftsa.sg_scr) + born_in_view(fftsa.optscr) == 0)
-- A press must only ever switch screens: with everything built at launch, a nil
-- handle means the pool refused and building it now would fail the same way.
check('options() creates nothing when the form handle is nil', (function()
  local keep = fftsa.optscr
  fftsa.optscr = nil
  local before = live()
  local r = fftsa.options()
  fftsa.optscr = keep
  return r == false and live() == before
end)())

-- The scaled-timestamp encoding is gone with the time axis, and with it the event-1131
-- hazard its carry existed for: the fractional-seconds field is refused above 0.9999999,
-- and a frequency landing an ulp below an integer after the divide produced exactly that.
-- The timestamp is the slot number, an integer, so the fraction is always 0. The mock
-- counts a refused fraction and the BADFRAC check below is what catches one creeping
-- back in.

-- Every timestamp this suite wrote was above the one before it, within its fill.
check('no buffer fill anywhere in this suite went back in time', NONMONO == 0,
      'out-of-order writes: ' .. NONMONO)
check('no fractional timestamp was ever written', BADFRAC == 0,
      'fractions the firmware would refuse: ' .. BADFRAC)

-- the options round trip, including an inverted span
print('\noptions form (real code)')
-- Two columns, six fields, three rows.
local nrows, pitch, top = fftsa.opt_layout()
check('six fields lay out as three rows in two columns', nrows == 3,
      'nrows=' .. nrows)
check('the last box ends above the button row',
      top + (nrows - 1) * pitch + fftsa.opt_edit_dy + fftsa.opt_edit_h
        <= fftsa.opt_btn_y,
      string.format('bottom=%d btn=%d',
                    top + (nrows - 1) * pitch + fftsa.opt_edit_dy
                      + fftsa.opt_edit_h, fftsa.opt_btn_y))
check('the pitch is at least the box height, so boxes cannot overlap',
      pitch >= fftsa.opt_edit_h, 'pitch=' .. pitch .. ' box=' .. fftsa.opt_edit_h)
-- The readback line's y is its BASELINE, so clearing it means clearing opt_info_h above
-- that, which is the ceiling opt_layout() clamps the pitch against.
check('the readback line clears the last box and the buttons',
      fftsa.opt_info_y - fftsa.opt_info_h
        >= top + (nrows - 1) * pitch + fftsa.opt_edit_dy + fftsa.opt_edit_h
        and fftsa.opt_info_y < fftsa.opt_btn_y,
      string.format('bottom=%d, line clears at %d, buttons at %d',
                    top + (nrows - 1) * pitch + fftsa.opt_edit_dy + fftsa.opt_edit_h,
                    fftsa.opt_info_y - fftsa.opt_info_h, fftsa.opt_btn_y))
check('the readout is centered and five pixels lower', (function()
  local o = obj_at(fftsa.opt_info)
  return o.x == 400 and o.y == 323 and o.justify == display.JUST_CENTER
end)())
-- Nine fields, five rows: a count past the live seven, so the clamp is exercised beyond
-- what the form actually carries. Asserted against the readback line, which is the real
-- ceiling -- clearing the button row is not enough and was what let seven fields lay the
-- bottom box over the top of the line.
check('a field count that overruns is clamped to fit above the readback line',
      (function()
  local keep = fftsa.opt_nf
  fftsa.opt_nf = 9
  local r, p, t = fftsa.opt_layout()
  fftsa.opt_nf = keep
  fftsa.opt_layout()
  local bottom = t + (r - 1) * p + fftsa.opt_edit_dy + fftsa.opt_edit_h
  local ceiling = fftsa.opt_info_y - fftsa.opt_info_h
  return r == 5 and p < fftsa.opt_dy and bottom <= ceiling,
         string.format('%d rows, pitch %d of %d asked, bottom %d vs ceiling %d',
                       r, p, fftsa.opt_dy, bottom, ceiling)
end)())
check('the first three fields are in column one at opt_x', (function()
  local x = fftsa.opt_x
  return obj_at(fftsa.opt_flo).x == x and obj_at(fftsa.opt_fhi).x == x
         and obj_at(fftsa.opt_rng).x == x
end)(), 'x=' .. tostring(obj_at(fftsa.opt_flo).x))
check('the window and sample fields are in column two at opt_x_c2', (function()
  local x = fftsa.opt_x_c2
  return obj_at(fftsa.opt_win).x == x and obj_at(fftsa.opt_beta).x == x
         and obj_at(fftsa.opt_n).x == x
end)(), 'x=' .. tostring(obj_at(fftsa.opt_win).x))
check('each column runs top to bottom at the layout pitch', (function()
  return obj_at(fftsa.opt_fhi).y - obj_at(fftsa.opt_flo).y == pitch
         and obj_at(fftsa.opt_rng).y - obj_at(fftsa.opt_fhi).y == pitch
         and obj_at(fftsa.opt_beta).y - obj_at(fftsa.opt_win).y == pitch
         and obj_at(fftsa.opt_n).y - obj_at(fftsa.opt_beta).y == pitch
end)())
check('the two columns start on the same row',
      obj_at(fftsa.opt_win).y == obj_at(fftsa.opt_flo).y)
-- opt_layout() derives the pitch from opt_nf, so a count that disagrees with the
-- fields actually created lays the form out for a field that is not there.
check('opt_nf matches the number of fields actually created', (function()
  local n = 0
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == fftsa.optscr
       and (o.type == display.OBJ_EDIT_NUMBER or o.type == display.OBJ_EDIT_OPTION) then
      n = n + 1
    end
  end
  return n == fftsa.opt_nf, 'created ' .. n .. ', opt_nf ' .. fftsa.opt_nf
end)())
-- A press is dispatched by the firmware evaluating a command string, so an error
-- raised in a handler becomes a dialog over the app rather than a return value.
check('a handler that raises is caught instead of reaching the panel', (function()
  local before = fftsa.lasterr
  local ok = fftsa.guard(function() error('boom', 0) end)
  local caught = fftsa.lasterr ~= before and
                 string.find(tostring(fftsa.lasterr), 'boom', 1, true) ~= nil
  fftsa.lasterr = before
  return ok == false and caught, tostring(fftsa.lasterr)
end)())
-- A failure that is only recorded is invisible: the operator sees a press that did
-- nothing and the previous spectrum still running.
check('a caught handler failure is also said on the glass', (function()
  fftsa.guard(function() error('visible-boom', 0) end)
  local said = obj_at(fftsa.sg_xunit).text
  pcall(function() display.settext(fftsa.sg_xunit, fftsa.sg_xunit_text()) end)
  return string.find(tostring(said), 'visible-boom', 1, true) ~= nil, tostring(said)
end)())
check('a failed Apply says so, and a good one restores the legend', (function()
  local real = fftsa.apply
  fftsa.apply = function() error('apply-boom', 0) end
  fftsa.options_apply()
  local bad = obj_at(fftsa.sg_xunit).text
  -- No halt asserted here: this failure does not resize, so frames must survive it.
  -- 'a buffer allocation failure halts frames' covers the resize case.
  fftsa.apply = real
  fftsa.options_apply()
  local good = obj_at(fftsa.sg_xunit).text
  return string.find(tostring(bad), 'apply-boom', 1, true) ~= nil
         and not fftsa.halted and good == fftsa.sg_xunit_text(),
         tostring(bad) .. ' | then ' .. tostring(good)
end)())
-- The check above stubs fftsa.apply out, so it never reaches the real body. This
-- one drives it with a capture that raises, after the rate has been written.
check('a capture that raises leaves binhz describing the rate in force', (function()
  local rate0, bin0 = dmm.digitize.samplerate, fftsa.binhz
  display.setvalue(fftsa.opt_fhi, 200000)              -- pick_fs() -> 500 kS/s
  local realread = dmm.digitize.read
  dmm.digitize.read = function() error('trigger timeout', 0) end
  local ok = fftsa.options_apply()
  dmm.digitize.read = realread
  local rate1 = dmm.digitize.samplerate
  -- The premises first: the Apply really failed, and the rate really did move.
  return (not ok) and rate1 ~= rate0
         and math.abs(fftsa.binhz - rate1 / fftsa.n) < 1e-9,
         string.format('ok=%s, rate %g -> %g, binhz %.4f -> %.4f (want %.4f)',
                       tostring(ok), rate0, rate1, bin0, fftsa.binhz,
                       rate1 / fftsa.n)
end)())
-- The operator-visible half: with binhz left at the old rate's value a 12.5 kHz
-- tone read 2500.0 Hz, the ratio 976.5625/195.3125, with errcount 0.
check('and the frames after it report the tone at its real frequency', (function()
  fftsa.errcount = 0
  SIG.f, SIG.amp = 12500, 1.0
  fftsa.frame()
  local bi_ = fftsa.find_peaks(fftsa.fft_m, 6,
                               fftsa.sg_window_bins(fftsa.fft_m, fftsa.binhz))
  local k  = bi_[1]
  local dk = fftsa.peak_interp(k, fftsa.fft_m)
  local f  = (k - 1 + dk) * fftsa.binhz
  return fftsa.errcount == 0 and math.abs(f - 12500) < 50,
         string.format('%.1f Hz, errcount %d, binhz %.4f', f, fftsa.errcount,
                       fftsa.binhz)
end)())
display.setvalue(fftsa.opt_fhi, 50000)                 -- back to the default span
fftsa.options_apply()
check('every button press goes through the guard', (function()
  local bad = nil
  for h, evs in pairs(display.events) do
    local c, o = evs[display.EVENT_PRESS], OBJ[h]
    if c ~= nil and o ~= nil and o.type == display.OBJ_BUTTON
       and string.find(c, 'fftsa.guard(', 1, true) == nil then
      bad = c
    end
  end
  return bad == nil, tostring(bad)
end)())
check('the form carries no instruction text', (function()
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == fftsa.optscr and o.type == display.OBJ_TEXT
       and o.text ~= nil and string.find(o.text, 'Touch') ~= nil then
      return false
    end
  end
  return true
end)())
fftsa.options()
check('options() switches to the form', display.active == fftsa.optscr)
check('the readback line names the window in use',
      string.find(obj_at(fftsa.opt_info).text, fftsa.win_label(), 1, true) ~= nil,
      obj_at(fftsa.opt_info).text)
-- A round trip through the form with nothing touched must change nothing, and must
-- allocate nothing: Apply raises the cover rather than creating one.
check('Apply with nothing changed leaves every setting alone, and allocates nothing',
      (function()
  local flo, fhi, rng, wi = fftsa.flo, fftsa.fhi, fftsa.range, fftsa.win_i
  local before = live()
  fftsa.options_apply()
  return fftsa.flo == flo and fftsa.fhi == fhi and fftsa.range == rng
         and fftsa.win_i == wi and live() == before
         and display.active == fftsa.sg_scr,
         string.format('%g..%g %gV %s, live %d -> %d', fftsa.flo, fftsa.fhi,
                       fftsa.range, fftsa.win_label(), before, live())
end)())
fftsa.options()
display.setvalue(fftsa.opt_flo, 8000)
display.setvalue(fftsa.opt_fhi, 16000)
fftsa.options_apply()
check('a zoom applies', fftsa.flo == 8000 and fftsa.fhi == 16000,
      string.format('%g..%g', fftsa.flo, fftsa.fhi))
check('apply returns to the spectrum', display.active == fftsa.sg_scr)
-- The window fields have to reach the transform, not just the setting: every
-- reading comes out of tables fft_init() rebuilds, so a field that set only
-- fftsa.win_i would leave the previous window in the data it reports.
check('the Window field reaches the transform', (function()
  local cg0 = fftsa.fft_cg
  -- Looked up rather than hardcoded: the list has lost an entry once already.
  local want = 'Blackman'
  local j
  for j = 1, table.getn(fftsa.win_names) do
    if fftsa.win_names[j] == want then display.setvalue(fftsa.opt_win, j) end
  end
  fftsa.options_apply()
  return fftsa.win_name() == want and math.abs(fftsa.fft_cg - cg0) > 1e-6,
         fftsa.win_label() .. ' cg=' .. string.format('%.6f', fftsa.fft_cg)
end)())
check('the Kaiser Beta field reaches the transform', (function()
  display.setvalue(fftsa.opt_win, table.getn(fftsa.win_names))   -- Kaiser is last
  display.setvalue(fftsa.opt_beta, 1)
  fftsa.options_apply()
  local cg4 = fftsa.fft_cg
  local b4  = fftsa.kbeta()
  display.setvalue(fftsa.opt_beta, 6)
  fftsa.options_apply()
  return b4 == 4 and fftsa.kbeta() == 18 and math.abs(fftsa.fft_cg - cg4) > 1e-6,
         string.format('beta %g cg %.6f -> beta %g cg %.6f', b4, cg4,
                       fftsa.kbeta(), fftsa.fft_cg)
end)())
check('an out-of-range option index clamps instead of fetching a nil window',
      (function()
  display.setvalue(fftsa.opt_win, 99)
  fftsa.options_apply()
  local hi = fftsa.win_i
  display.setvalue(fftsa.opt_win, 0)
  fftsa.options_apply()
  return hi == table.getn(fftsa.win_names) and fftsa.win_i == 1,
         'hi=' .. hi .. ' lo=' .. fftsa.win_i
end)())
check('an option field read back as its own label still selects it', (function()
  display.setvalue(fftsa.opt_win, 'Blk-Harris')
  fftsa.options_apply()
  return fftsa.win_name() == 'Blk-Harris', fftsa.win_label()
end)())
display.setvalue(fftsa.opt_win, 1)
fftsa.options_apply()
check('the form returns to Hann', fftsa.win_name() == 'Hann')

-- Reset. Every field is moved off its shipped value first: a check that starts at the
-- default passes whether the button works or does nothing at all.
check('Reset restores every field the form offers', (function()
  fftsa.options()
  display.setvalue(fftsa.opt_flo, 4000)
  display.setvalue(fftsa.opt_fhi, 20000)
  display.setvalue(fftsa.opt_rng, 1)
  display.setvalue(fftsa.opt_win, 2)
  display.setvalue(fftsa.opt_beta, 1)
  display.setvalue(fftsa.opt_n, 3)
  local moved = obj_at(fftsa.opt_flo).value == 4000 and obj_at(fftsa.opt_n).value == 3
  fftsa.options_reset()
  local d = fftsa.defaults
  local got = string.format('%s..%s rng=%s win=%s beta=%s n=%s moved=%s',
                            tostring(obj_at(fftsa.opt_flo).value),
                            tostring(obj_at(fftsa.opt_fhi).value),
                            tostring(obj_at(fftsa.opt_rng).value),
                            tostring(obj_at(fftsa.opt_win).value),
                            tostring(obj_at(fftsa.opt_beta).value),
                            tostring(obj_at(fftsa.opt_n).value), tostring(moved))
  return moved
         and obj_at(fftsa.opt_flo).value == d.flo
         and obj_at(fftsa.opt_fhi).value == d.fhi
         and obj_at(fftsa.opt_rng).value == fftsa.range_to_idx(d.range)
         and obj_at(fftsa.opt_win).value == d.win_i
         and obj_at(fftsa.opt_beta).value == d.kbeta_i
         and obj_at(fftsa.opt_n).value == fftsa.sample_to_idx(d.n), got
end)())
-- The press writes the form and leaves the instrument alone. A Reset that reconfigured
-- acquisition would charge a mis-press the full commit, which is 2.667 s at 16,384 samples.
check('Reset changes the form and not what is in force', (function()
  fftsa.options()
  display.setvalue(fftsa.opt_n, 5)
  display.setvalue(fftsa.opt_flo, 1234)
  local n, flo, fhi, rng, wi = fftsa.n, fftsa.flo, fftsa.fhi, fftsa.range, fftsa.win_i
  local cnt, fs = dmm.digitize.count, dmm.digitize.samplerate
  local before = live()
  local ok = fftsa.options_reset()
  return ok and fftsa.n == n and fftsa.flo == flo and fftsa.fhi == fhi
         and fftsa.range == rng and fftsa.win_i == wi
         and dmm.digitize.count == cnt and dmm.digitize.samplerate == fs
         and live() == before and display.active == fftsa.optscr,
         string.format('%g..%g %gV n=%d, count=%s rate=%s, live %d -> %d',
                       fftsa.flo, fftsa.fhi, fftsa.range, fftsa.n,
                       tostring(dmm.digitize.count), tostring(dmm.digitize.samplerate),
                       before, live())
end)())
-- And it is abandonable, because it only writes fields: Cancel after Reset is Cancel.
check('Cancel after Reset keeps what was in force', (function()
  fftsa.options()
  display.setvalue(fftsa.opt_fhi, 23000)
  fftsa.options_apply()                       -- a span that is not the default
  local flo, fhi = fftsa.flo, fftsa.fhi
  fftsa.options()
  fftsa.options_reset()
  fftsa.options_cancel()
  return fhi == 23000 and fftsa.flo == flo and fftsa.fhi == fhi
         and display.active == fftsa.sg_scr,
         string.format('%g..%g, wanted %g..%g', fftsa.flo, fftsa.fhi, flo, fhi)
end)())
-- opt_nf is what opt_layout() lays the form out for, so it is also the count of fields the
-- button has to reach. A seventh field added without a seventh default would quietly keep
-- whatever was in it.
check('the defaults cover every field the form offers', (function()
  local n, k = 0, nil
  for k in pairs(fftsa.defaults) do n = n + 1 end
  return n == fftsa.opt_nf, n .. ' defaults, opt_nf ' .. fftsa.opt_nf
end)())
fftsa.options()        -- the form back to what is in force, so nothing below inherits a
fftsa.show_main()      -- field left at a default the hardware was never given

print('\nFFT sample selection and preview (real code)')
check('sample-rate labels use SI prefixes', (function()
  return fftsa.sample_rate_text(512) == '512 S/s'
         and fftsa.sample_rate_text(25000) == '25 kS/s'
         and fftsa.sample_rate_text(50000) == '50 kS/s'
         and fftsa.sample_rate_text(100000) == '100 kS/s'
         and fftsa.sample_rate_text(200000) == '200 kS/s'
         and fftsa.sample_rate_text(500000) == '500 kS/s'
         and fftsa.sample_rate_text(1000000) == '1 MS/s'
end)())
check('all count/rate combinations preview bin spacing and record duration', (function()
  local count0, fs0, n0 = dmm.digitize.count, dmm.digitize.samplerate, fftsa.n
  local objects0, buffers0 = live(), livebufs()
  for i = 1, table.getn(fftsa.sample_counts) do
    local n = fftsa.sample_counts[i]
    display.setvalue(fftsa.opt_n, i)
    for j = 1, table.getn(fftsa.rates) do
      local fs = fftsa.rates[j]
      -- The stop that rate declares, not its Nyquist: 25 kS/s stops at 12 kHz, so a
      -- Nyquist stop here would preview the rate above it.
      display.setvalue(fftsa.opt_fhi, fftsa.rate_fhi[j])
      fftsa.options_preview()
      local text = obj_at(fftsa.opt_info).text
      if string.find(text, 'fs ' .. fftsa.sample_rate_text(fs), 1, true) == nil
         or string.find(text, string.format('bin %.2f Hz', fs / n), 1, true) == nil
         or string.find(text, string.format('acq %.2f ms', 1000 * n / fs), 1, true) == nil
      then return false, text end
    end
  end
  return dmm.digitize.count == count0 and dmm.digitize.samplerate == fs0
         and fftsa.n == n0 and live() == objects0 and livebufs() == buffers0
end)())
check('unchanged previews do not redraw the info line', (function()
  local before = obj_at(fftsa.opt_info).sets
  fftsa.options_preview()
  return obj_at(fftsa.opt_info).sets == before
end)())
-- The measured rate the preview starts from is the DIGITIZER's, fs_acq, because that is
-- what the timestamps measure and what pick_fs answers; the decimation divides it
-- afterwards. Perturbing fftsa.fs instead would prove nothing now: fftsa.fs is the
-- derived rate the transform sees.
check('the preview uses the timestamp-measured rate for the active rate', (function()
  local acq = fftsa.fs_acq
  fftsa.fs_acq = acq - 0.25
  display.setvalue(fftsa.opt_fhi, fftsa.fhi)
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_preview()
  local text = obj_at(fftsa.opt_info).text
  local expected = fftsa.opt_info_text(fftsa.fs_acq, fftsa.sample_counts[1])
  fftsa.fs_acq = acq
  return text == expected, tostring(text) .. ' | wanted ' .. tostring(expected)
end)())
check('preview and Apply share stop-frequency clamping', (function()
  display.setvalue(fftsa.opt_fhi, 1)
  fftsa.options_preview()
  local low = obj_at(fftsa.opt_info).text
  display.setvalue(fftsa.opt_fhi, fftsa.fhi_max * 2)
  fftsa.options_preview()
  local high = obj_at(fftsa.opt_info).text
  -- Derived: each end clamps to its own field's limit and then takes whatever rate the
  -- ladder gives it, which a literal would pin to one ladder.
  local lowfs = fftsa.sample_rate_text(fftsa.pick_fs(fftsa.fhi_min))
  local highfs = fftsa.sample_rate_text(fftsa.pick_fs(fftsa.fhi_max))
  return string.find(low, 'fs ' .. lowfs, 1, true) ~= nil
         and string.find(high, 'fs ' .. highfs, 1, true) ~= nil,
         string.format('[%s] wanted %s | [%s] wanted %s', low, lowfs, high, highfs)
end)())
check('Cancel discards a pending sample-count edit', (function()
  local n = fftsa.n
  fftsa.options_cancel()
  fftsa.options()
  return fftsa.n == n and display.getvalue(fftsa.opt_n) == fftsa.sample_to_idx(n)
end)())
check('the preview timer is attached to the options screen and refreshes the readout',
      (function()
  for h, o in pairs(OBJ) do
    if o.alive and o.type == display.OBJ_TIMER and o.parent == fftsa.optscr then
      display.setvalue(fftsa.opt_n, '16384')
      display.setvalue(fftsa.opt_fhi, 50000)
      local callback = loadstring(display.events[h][display.EVENT_PRESS])
      callback()
      return string.find(obj_at(fftsa.opt_info).text, 'bin 6.10 Hz', 1, true) ~= nil
             and string.find(obj_at(fftsa.opt_info).text, 'acq 163.84 ms', 1, true) ~= nil
    end
  end
  return false
end)())
check('the graph mock rejects empty bindings until explicitly rebound', (function()
  local b = buffer.make(16, buffer.STYLE_WRITABLE_FULL)
  local g = display.create(fftsa.loadscr, display.OBJ_GRAPH, 0, 0, 100, 100)
  display.graph.add(g, b, display.ELEMENT_DATA, b, display.ELEMENT_TIME)
  fftsa.sg_write_point(b, -20, 1)
  local rejected = OBJ[g].buffer == nil and (OBJ[g].traces or 0) == 0
  display.graph.add(g, b, display.ELEMENT_DATA, b, display.ELEMENT_TIME)
  local rebound = OBJ[g].buffer == b and OBJ[g].traces == 1
  display.graph.removeall(g)
  display.delete(g)
  buffer.delete(b)
  return rejected and rebound
end)())
-- One buffer, bound for the life of the app, so its identity IS the invariant: it must
-- be the same object, still alive, still the one the graph holds, at the same capacity,
-- with adds and removes unmoved and no object or buffer created along the way.
-- THE LIST AND THE ARENA MUST AGREE, and nothing else checks it. nl.init sizes the arena for
-- fftsa.nl_nmax and nl.reinit re-plans inside it for any count at or below; a count ABOVE it
-- has no arena, so nl_usable() refuses and that size runs interpreted -- seconds a frame, with
-- nothing on the panel to say why. So the largest count offered may never exceed nl_nmax.
--
-- The ceiling is not arbitrary. dsp_plan_segs(n, 1, FOURSTEP, 32736) computed on the host:
-- 16384 needs 13 segments, 32768 needs 26, and DSPN_MAX_SEGS is 32 -- so 32768 is the largest
-- the arena can ever serve, and 65536 does not lay out at all. Raising this list needs that
-- arithmetic redone, not a guess.
check('every offered sample count is one the native arena can serve', (function()
  local counts = fftsa.sample_counts
  local nc = table.getn(counts)
  local biggest, i = 0, nil
  for i = 1, nc do
    if counts[i] > biggest then biggest = counts[i] end
  end
  -- The labels are a parallel list and the option field enumerates six of them by hand, so
  -- both the count and the pairing are asserted.
  local paired = true
  for i = 1, nc do
    if counts[i] ~= tonumber(fftsa.sample_labels[i]) then paired = false end
  end
  -- Ascending, because opt_index and the preview both take the list's order on trust.
  local ordered = true
  for i = 2, nc do
    if counts[i] <= counts[i - 1] then ordered = false end
  end
  return nc == 6 and table.getn(fftsa.sample_labels) == 6 and paired and ordered
         and biggest <= fftsa.nl_nmax and biggest == 32768
         and fftsa.cap_floor_n == fftsa.nl_nmax,
         string.format('%d counts, largest %d, nl_nmax %s, cap_floor %s, paired=%s'
                       .. ' ordered=%s', nc, biggest, tostring(fftsa.nl_nmax),
                       tostring(fftsa.cap_floor_n), tostring(paired), tostring(ordered))
end)())

-- THE SHIPPED CONFIGURATION, which no other case covers. tsp/fft_interp.tsp is loaded by this
-- harness and is NOT in the archive, so every case above drives an implementation the
-- instrument does not have. These assert what the shipped modules do when it is absent:
-- commit still settles the plan the caller needs before it acquires, spectrum REFUSES by
-- posting rather than indexing a nil, and both cost models go to zero instead of describing a
-- transform that cannot run.
check('without the interpreted transform, dsp commits and refuses to run', (function()
  local keep = fftsa.fft_init
  fftsa.fft_init = nil
  local rc_commit = dsp.commit()
  local src = dsp.fft.srclength
  -- committime has to be read with the tables DIRTY, or the guard being tested is bypassed:
  -- after a clean commit the cost is zero whether or not the transform exists. A write in the
  -- 'tables' class dirties it and recomputes the estimate -- and it has to be a DIFFERENT
  -- value, because the setter returns early on a write of what is already there.
  local n0 = dsp.fft.samples
  dsp.fft.samples = fftsa.sample_counts[2]
  if dsp.fft.samples == n0 then dsp.fft.samples = fftsa.sample_counts[3] end
  local ctime, stime = dsp.fft.committime, dsp.fft.spectrumtime
  dsp.fft.samples = n0
  local rc_spec = dsp.spectrum(fftsa.cap, fftsa.sg_buf, nil)
  -- lastevent() returns ONE value, the {code, why} record post() stored.
  local ev = dsp.lastevent()
  local why = ev and ev.why
  fftsa.fft_init = keep
  dsp.commit()
  return rc_commit == dsp.OK and src == fftsa.n
         and ctime == 0 and stime == 0
         and rc_spec == dsp.EUNSUPPORTED
         and string.find(tostring(why), 'no interpreted transform', 1, true) ~= nil,
         string.format('commit=%s srclength=%s committime=%s spectrumtime=%s spectrum=%s (%s)',
                       tostring(rc_commit), tostring(src), tostring(ctime), tostring(stime),
                       tostring(rc_spec), tostring(why))
end)())

-- And start() refuses outright rather than running frames that cannot compute: with no
-- compiled path and no interpreted one there is nothing to draw, and twenty posted events a
-- second behind a working-looking panel is the failure this avoids.
check('without either implementation, start refuses and says so', (function()
  local keepi, keepnl = fftsa.fft_init, fftsa.nl
  fftsa.fft_init, fftsa.nl = nil, nil
  local ok = fftsa.start()
  local why = tostring(fftsa.lasterr)
  fftsa.fft_init, fftsa.nl = keepi, keepnl
  fftsa.start()
  fftsa.frame()
  return ok == false and string.find(why, 'NODSP nofallback', 1, true) ~= nil,
         'start=' .. tostring(ok) .. ' lasterr=' .. why
end)())
-- A DEFECT IN nl.init MUST REACH THE ERROR PAGE, NOT KILL THE APP. init is several hundred
-- lines of our own arithmetic over tables, byte offsets and strings, and one defect in it was
-- real -- a negative byte reaching string.char in the ring finder, which raises. Unprotected
-- that raise escapes start() and leaves the app on screen and dead, with nothing to
-- photograph on a model nobody here can run. The boundary turns it into a named refusal.
check('a raise inside nl.init becomes a named refusal, not a dead app', (function()
  local keepi, keepnl = fftsa.fft_init, fftsa.nl
  fftsa.fft_init = nil
  fftsa.nl = {ready = false, entry = nil, why = nil,
              init = function() error('boom in init', 0) end,
              diag = function() return 'why=' .. tostring(fftsa.nl.why) end,
              win_to_native = function() return 0 end,
              FFT_FOURSTEP = 1}
  local ok = fftsa.start()
  local why = tostring(fftsa.lasterr)
  local recorded = tostring(fftsa.nl.why)
  fftsa.fft_init, fftsa.nl = keepi, keepnl
  fftsa.start()
  fftsa.frame()
  -- start() has to RETURN, the reason has to name the raise, and it has to be on the page.
  return ok == false and string.find(recorded, 'init raised', 1, true) ~= nil
         and string.find(why, 'boom in init', 1, true) ~= nil,
         'start=' .. tostring(ok) .. ' why=' .. recorded
end)())

-- The other side of that refusal, and the one it got wrong. An installed, planned compiled
-- path must start even when the per-frame descriptor cache is cold: nl_bind() rebuilds
-- fftsa.nl_cap on every Apply, so a nil one is recoverable and not an absent implementation.
-- Gating the launch on fftsa.nl_usable() refused a working install on the instrument, with
-- nl.ready true, nl.n matching and nl.entry resolved.
check('a cold capture descriptor does not stop a compiled launch', (function()
  local keepi, keepcap, keepnl = fftsa.fft_init, fftsa.nl_cap, fftsa.nl
  -- There is no native link offline, so the installed state has to be stood up: ready,
  -- planned, entry resolved. No init or reinit member, so start() skips the install block
  -- and nl_replan() returns early -- this case is about the guard and nothing else.
  fftsa.fft_init, fftsa.nl_cap = nil, nil
  fftsa.nl = {ready = true, entry = 999, last_rc = 0, n = fftsa.n,
              nmax = fftsa.nl_nmax}
  local usable = fftsa.nl_usable()
  local ok = fftsa.start()
  local why = tostring(fftsa.lasterr)
  fftsa.fft_init, fftsa.nl = keepi, keepnl
  if fftsa.nl_cap == nil then fftsa.nl_cap = keepcap end
  fftsa.start()
  fftsa.frame()
  -- usable must be false or the case is vacuous: it has to be the cold-cache state that
  -- start() is being asked to tolerate.
  return usable == false and ok == true,
         string.format('nl_usable=%s start=%s lasterr=%s', tostring(usable), tostring(ok),
                       why)
end)())

-- A DEMOTION MID-SESSION has nowhere to go in the shipped archive, and must halt rather than
-- spin. Without the guard the frame posts EUNSUPPORTED and then "no spectrum yet" once per
-- peak per frame -- six events a frame behind a panel that still looks alive.
check('a demotion with no interpreted transform halts instead of spinning', (function()
  local keep = fftsa.fft_init
  fftsa.fft_init = nil
  fftsa.halted = false
  dsp.nevents = 0
  local rc = fftsa.spectrum_interp(fftsa.cap, fftsa.sg_buf)
  local halted, why, posted = fftsa.halted, tostring(fftsa.lasterr), dsp.nevents
  local banner = tostring(obj_at(fftsa.sg_xunit).text)
  fftsa.fft_init = keep
  fftsa.halted = false
  fftsa.start()
  fftsa.frame()
  return rc == nil and halted and posted == 0
         and string.find(why, 'no interpreted fallback', 1, true) ~= nil
         and string.find(banner, 'HALTED', 1, true) ~= nil,
         string.format('rc=%s halted=%s posted=%d banner=[%s]',
                       tostring(rc), tostring(halted), posted, banner)
end)())

check('all size transitions keep the original trace bound and plot without leaks',
      (function()
  display.setvalue(fftsa.opt_flo, 10)
  local objects0, buffers0 = live(), livebufs()
  local graph0, screen0 = fftsa.sg_graph, fftsa.sg_scr
  local graphbuf0 = fftsa.sg_buf
  local adds0, removes0 = OBJ[graph0].adds, OBJ[graph0].removes
  local transitions = {1, 2, 1, 3, 1, 4, 1, 5, 1, 6, 1, 6, 5, 4, 3, 2, 1}
  -- The acquisition buffer's capacity is four times the record, floored at four times
  -- fftsa.cap_floor_n and never shrunk. With the floor at the longest record the app offers
  -- that is one capacity for every count, so the buffer is allocated once and its identity
  -- never changes -- which is the point, because a replacement is what moves its storage and
  -- finding storage again is a heap sweep of seconds. Tracked rather than restated per size,
  -- so the arithmetic still holds if the floor is ever lowered.
  local capmax = 0
  local cap0 = fftsa.cap
  for _, i in ipairs(transitions) do
    local oldcap = fftsa.cap
    local n = fftsa.sample_counts[i]
    -- From the multiplier the app uses, not a literal 4: the capacity is bounded above by
    -- what nl.describe() can resolve, so it is a number that moves.
    local wantcap = n * fftsa.cap_cap_mult
    if wantcap < fftsa.cap_floor_n * fftsa.cap_cap_mult then
      wantcap = fftsa.cap_floor_n * fftsa.cap_cap_mult
    end
    if wantcap < capmax then wantcap = capmax end
    capmax = wantcap
    display.setvalue(fftsa.opt_n, fftsa.sample_labels[i])
    if not fftsa.options_apply() then
      local why = tostring(fftsa.lasterr)
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      -- Which size, always: lasterr is nil for a refusal that posted rather than raised, and
      -- this case then failed with no message at all.
      return false, string.format('apply refused at N=%d (lasterr %s)',
                                  fftsa.sample_counts[i], why)
    end
    if fftsa.n ~= n or fftsa.fft_n ~= n or fftsa.sg_nbins ~= n / 2
       or dmm.digitize.count ~= n or fftsa.cap.cap ~= wantcap
       or fftsa.sg_buf.capacity ~= fftsa.sg_capacity()
       or OBJ[graph0].buffer ~= graphbuf0
       or fftsa.sg_buf ~= graphbuf0 or not graphbuf0.alive
       or OBJ[graph0].adds ~= adds0 or OBJ[graph0].removes ~= removes0
       or live() ~= objects0 or livebufs() ~= buffers0
       or fftsa.busy_max < 2.0
       or fftsa.busy_max < 3.0 * fftsa.frame_estimate(n) - 1e-9
    then
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      return false, string.format('N=%d: same buffer=%s cap=%d adds %s/%s'
                                  .. ' objs %d/%d bufs %d/%d', n,
                                  tostring(fftsa.sg_buf == graphbuf0),
                                  fftsa.sg_buf.capacity,
                                  tostring(OBJ[graph0].adds), tostring(adds0),
                                  live(), objects0, livebufs(), buffers0)
    end
    if oldcap ~= fftsa.cap and oldcap.alive then
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      return false, 'old buffer still alive at N=' .. n
    end
    -- The capacity serves every count, so no size change may replace the buffer. Asserted on
    -- identity and not on .cap alone: a replacement with the same capacity reads identical
    -- there and still costs the sweep.
    if fftsa.cap ~= cap0 then
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      return false, 'acquisition buffer was replaced at N=' .. n
    end
    fftsa.frame()
    local kmin, kmax = fftsa.sg_window_bins(n / 2, fftsa.binhz)
    -- Exactly the column count, at every sample count.
    local want = fftsa.sg_ncol
    if fftsa.errrun ~= 0 or fftsa.sg_buf.n ~= want then
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      return false, string.format('frame at N=%d: %d points, wanted %d (%s)',
                                  n, fftsa.sg_buf.n, want, tostring(fftsa.lasterr))
    end
    local bi, bv = fftsa.find_peaks(n / 2, 1)
    local dk = fftsa.peak_interp(bi[1], n / 2)
    if not near((bi[1] - 1 + dk) * fftsa.binhz, SIG.f, 0.1) then
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      return false, 'incorrect peak at N=' .. n
    end
  end
  display.setvalue(fftsa.opt_n, 1)
  local ok = fftsa.options_apply()
  fftsa.frame()
  -- The list's first count, not a literal: this returned WITHOUT A MESSAGE and so failed
  -- silently when 512 left the list.
  local want_n = fftsa.sample_counts[1]
  return (ok and fftsa.n == want_n and fftsa.sg_nbins == want_n / 2
          and OBJ[graph0].buffer == fftsa.sg_buf and OBJ[graph0].traces == 1
          and fftsa.sg_buf.n > 0 and fftsa.errrun == 0
          and fftsa.sg_graph == graph0 and fftsa.sg_scr == screen0
          and live() == objects0 and livebufs() == buffers0),
         string.format('back to N=%s/%s nbins=%s, objs %d/%d bufs %d/%d, errrun %s',
                       tostring(fftsa.n), tostring(want_n), tostring(fftsa.sg_nbins),
                       live(), objects0, livebufs(), buffers0, tostring(fftsa.errrun))
end)())
check('unchanged sample counts reuse acquisition and graph buffers', (function()
  local cap, graphbuf = fftsa.cap, fftsa.sg_buf
  return fftsa.options_apply() and fftsa.cap == cap and fftsa.sg_buf == graphbuf
end)())
check('a buffer allocation failure halts frames and allows recovery', (function()
  display.setvalue(fftsa.opt_n, 2)
  -- The recorded capacity is what decides whether the acquisition buffer is replaced, and
  -- a count below the one already allocated for replaces nothing. Zeroed so that apply()
  -- reaches buffer.make, which is where the failure is injected.
  fftsa.cap_cap = 0
  local real = buffer.make
  buffer.make = function() error('resize-boom', 0) end
  local ok = fftsa.options_apply()
  buffer.make = real
  local halted = fftsa.halted
  local message = obj_at(fftsa.sg_xunit).text
  fftsa.frame()
  display.setvalue(fftsa.opt_n, 1)
  local recovered = fftsa.options_apply()
  fftsa.frame()
  local want_n = fftsa.sample_counts[1]
  return (not ok and halted and string.find(message, 'resize-boom', 1, true) ~= nil
          and recovered and not fftsa.halted and fftsa.errrun == 0
          and fftsa.n == want_n and fftsa.sg_nbins == want_n / 2),
         string.format('refused=%s halted=%s recovered=%s back to N=%s/%s',
                       tostring(not ok), tostring(halted), tostring(recovered),
                       tostring(fftsa.n), tostring(want_n))
end)())
-- The buffer object itself must survive a sample change, still bound to the graph: the
-- capacity is the ceiling at every size, so a resize has nothing to reallocate.
check('sample changes never allocate or replace a graph buffer', (function()
  local buffers0 = livebufs()
  local trace = fftsa.sg_buf
  display.setvalue(fftsa.opt_n, 2)
  local real, calls = buffer.make, 0
  buffer.make = function(cap, style)
    calls = calls + 1
    if style == buffer.STYLE_WRITABLE_FULL then error('graph buffer replaced', 0) end
    return real(cap, style)
  end
  local ok = fftsa.options_apply()
  buffer.make = real
  local allocations = calls
  display.setvalue(fftsa.opt_n, 1)
  local recovered = fftsa.options_apply()
  fftsa.frame()
  local shown = OBJ[fftsa.sg_graph].buffer
  -- Nothing at all is allocated: a count within the native ceiling fits the acquisition
  -- buffer already there, and the graph buffer is the one the hook above refuses outright.
  return ok and allocations == 0 and recovered and not fftsa.halted and fftsa.errrun == 0
         and livebufs() == buffers0 and fftsa.sg_buf == trace and shown == trace,
         string.format('allocs=%d same=%s bound=%s bufs %d/%d',
                       allocations, tostring(fftsa.sg_buf == trace),
                       tostring(shown == trace), livebufs(), buffers0)
end)())

-- The trace buffer is made when the app starts and freed when it ends, with nothing
-- created or deleted in between. Hooked at both calls rather than compared by count,
-- because a make paired with a delete leaves livebufs() unchanged and passes a count
-- unnoticed -- which is how the 61-live-buffer leak got as far as the glass.
check('the trace buffer is never allocated or freed while the app runs', (function()
  local trace = fftsa.sg_buf
  if trace == nil then return false, 'no trace buffer at the start' end
  local realmake, realdel = buffer.make, buffer.delete
  local madefull, freed = 0, 0
  buffer.make = function(cap, style)
    if style == buffer.STYLE_WRITABLE_FULL then madefull = madefull + 1 end
    return realmake(cap, style)
  end
  buffer.delete = function(b)
    if b == trace then freed = freed + 1 end
    return realdel(b)
  end
  local i, err
  for i = 1, table.getn(fftsa.sample_counts) do
    display.setvalue(fftsa.opt_n, i)
    if not fftsa.options_apply() then err = fftsa.lasterr end
    fftsa.frame()
    fftsa.frame()
  end
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  buffer.make, buffer.delete = realmake, realdel
  if err ~= nil then return false, tostring(err) end
  return madefull == 0 and freed == 0 and trace.alive
         and fftsa.sg_buf == trace
         and trace.capacity == fftsa.sg_capacity(),
         string.format('made %d freed %d, alive %s, capacity %d of %d',
                       madefull, freed, tostring(trace.alive),
                       trace.capacity, fftsa.sg_capacity())
end)())
-- The guard inside sg_make_buffer, called directly. sg_build() is its only caller and
-- start() the only caller of that, so nothing in the app reaches it a second time, and
-- a guard nothing reaches is a guard nothing checks. A buffer remade here would also be
-- detached from the graph on the way, so the binding is asserted too.
check('making the trace buffer again at the same size keeps the one in use', (function()
  local trace = fftsa.sg_buf
  local realmake, made = buffer.make, 0
  buffer.make = function(cap, style)
    if style == buffer.STYLE_WRITABLE_FULL then made = made + 1 end
    return realmake(cap, style)
  end
  local got = fftsa.sg_make_buffer(fftsa.sg_nbins, fftsa.sg_capacity())
  buffer.make = realmake
  return made == 0 and got == trace and fftsa.sg_buf == trace and trace.alive
         and OBJ[fftsa.sg_graph].buffer == trace,
         string.format('made %d, same %s, still bound %s', made,
                       tostring(got == trace),
                       tostring(OBJ[fftsa.sg_graph].buffer == trace))
end)())

-- Each trace buffer has a global naming it, and a build leaves both of them on the
-- buffers in use. display.graph.add subscribes the display task to a buffer by name, and a
-- buffer reachable only through fftsa.* does not resolve to itself: on the instrument a
-- graph bound to a ramp held in a table field painted the app's spectrum instead, and a
-- relaunched app came up with a blank plot and its dB axis relabelled in volts. Nothing
-- offline can see that, so what is asserted here is the contract that avoids it.
--
-- Both branches of sg_make_buffer, because the reuse branch returns early: the first case
-- covers the branch that allocates, the second the branch that keeps what it has.
check('the live trace handles are the globals, through both branches', (function()
  -- The globals are set when the buffers are created and fftsa.sg_buf is a copy, so what
  -- matters is that the two never diverge. sg_name_buffers() reports agreement rather than
  -- restoring it: a bare global pointed at an already-created buffer was measured not to
  -- give the display task a name, so there is nothing to restore it to.
  local built = FFTSA_TRACE == fftsa.sg_buf and FFTSA_MARK == fftsa.sg_mk
                and FFTSA_TRACE ~= nil and fftsa.sg_name_buffers() == true
  fftsa.sg_make_buffer(fftsa.sg_nbins, fftsa.sg_maxpts)   -- the reuse branch
  local reused = FFTSA_TRACE == fftsa.sg_buf and FFTSA_MARK == fftsa.sg_mk
  -- And the branch that allocates, which a different capacity is the only way to reach.
  fftsa.sg_make_buffer(fftsa.sg_nbins, fftsa.sg_maxpts - 1)
  local allocated = FFTSA_TRACE == fftsa.sg_buf and FFTSA_MARK == fftsa.sg_mk
                    and fftsa.sg_buf.capacity == fftsa.sg_maxpts - 1
  -- Put it back and leave the app as the cases below expect it.
  fftsa.sg_make_buffer(fftsa.sg_nbins, fftsa.sg_maxpts)
  fftsa.sg_bind()
  fftsa.frame_body()
  return built and reused and allocated
         and fftsa.sg_buf.capacity == fftsa.sg_maxpts
         and OBJ[fftsa.sg_graph].buffer == fftsa.sg_buf,
         string.format('build %s, reuse %s, allocate %s', tostring(built),
                       tostring(reused), tostring(allocated))
end)())

-- An exit makes defbuffer1 current BEFORE deleting the trace buffers, and that order is the
-- requirement: the front panel adopts a user buffer as its current one, and deleting the one
-- it is pointing at is the case to avoid. Asserted by order of calls, because the harness's
-- digitizer refuses a read into defbuffer1 and the app swallows that -- what can be checked
-- offline is that the attempt comes first and that both buffers then go.
check('an exit makes defbuffer1 current before dropping the trace buffers', (function()
  fftsa.start()
  fftsa.frame()
  local tr, mk = FFTSA_TRACE, FFTSA_MARK
  if tr == nil or mk == nil then return false, 'no trace buffers to drop' end
  local order = {}
  local realread, realdel = dmm.digitize.read, buffer.delete
  dmm.digitize.read = function(b)
    if b == defbuffer1 then order[table.getn(order) + 1] = 'defbuffer1' end
    return realread(b)
  end
  buffer.delete = function(b)
    if b == tr or b == mk then order[table.getn(order) + 1] = 'drop' end
    return realdel(b)
  end
  local df0 = defbuffer1.n
  fftsa.stop()
  dmm.digitize.read, buffer.delete = realread, realdel
  local n = table.getn(order)
  local drops = 0
  local i
  for i = 1, n do
    if order[i] == 'drop' then drops = drops + 1 end
  end
  local ok = order[1] == 'defbuffer1' and drops == 2
             and FFTSA_TRACE == nil and FFTSA_MARK == nil
             and fftsa.sg_defbuf_ok == true and defbuffer1.n == 1 and defbuffer1.alive
  local why = table.concat(order, ' then ') .. ', globals=' .. tostring(FFTSA_TRACE)
              .. ', defbuffer1.n ' .. tostring(df0) .. ' -> ' .. tostring(defbuffer1.n)
  -- Leave the app up: a torn-down app is what the next case finds, and a case that indexes
  -- OBJ[fftsa.sg_graph] then dies on a nil with no summary printed. That is how 8.5's suite
  -- stopped after 409 of its cases while reporting no failure.
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- And a failing start must keep the reason it failed. The teardown runs inside
-- start_failed(), which has just put that reason where the panel reads it, so a note about
-- the current buffer must not replace it, which is what the pool-exhaustion case catches.
check('the exit teardown does not overwrite the reason a start failed', (function()
  fftsa.start()
  fftsa.lasterr = nil
  local real = dmm.digitize.read
  dmm.digitize.read = function() error('no digitizer', 0) end
  fftsa.stop()
  dmm.digitize.read = real
  local ok = fftsa.lasterr == nil and fftsa.sg_defbuf_ok == false
  local why = string.format('lasterr=%s defbuf_ok=%s', tostring(fftsa.lasterr),
                            tostring(fftsa.sg_defbuf_ok))
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- The X axis is PINNED, and an auto method is a regression rather than an improvement.
-- XSCALE_ALL does make the trace redraw -- it reads the whole buffer, so it has to
-- notice new writes -- but it derives the range from the buffer's own timestamps, and
-- those move while a frame refills. A paint landing mid-fill computes a different range,
-- so the axis walks and the trace slides
-- left and right as though its point count were changing. Measured on the glass twice.
-- Both halves are asserted: the method, and that the limits really are the span.
-- Pinned, never auto-ranged, and the low limit is DC when Start falls inside the first
-- bin -- which is what gets the firmware's own ticks onto round numbers. Both halves
-- asserted, because using DC unconditionally would squash a zoomed span into the right
-- of the plot and nothing else here would notice.
check('the X axis is pinned, from dc when the shift is under a pixel', (function()
  fftsa.sg_pin_x()
  local o = OBJ[fftsa.sg_graph]
  return o.xmethod == display.XSCALE_OFF
         and near(o.xmin, 0, 1e-9) and near(o.xmax, fftsa.sg_fhi_hz, 1e-9),
         string.format('Start %g over a %g Hz span -> pinned %g..%g',
                       fftsa.sg_flo_hz, fftsa.sg_fhi_hz, o.xmin, o.xmax)
end)())
-- The rule is against the PLOT WIDTH, not the bin width, and this is the case that
-- distinguishes them, and bin width does not: 10 Hz sits inside a 195 Hz bin at 512 samples,
-- where the labels come out round, and outside a 6.1 Hz bin at 16384, where they do not. A
-- bin-width test therefore leaves the offset at every large count.
check('and from dc at every sample count, not just where Start is inside bin one',
      (function()
  local keep = fftsa.n
  local i, worst
  for i = 1, table.getn(fftsa.sample_counts) do
    display.setvalue(fftsa.opt_n, i)
    if not fftsa.options_apply() then
      display.setvalue(fftsa.opt_n, 1); fftsa.options_apply()
      return false, fftsa.lasterr
    end
    local o = OBJ[fftsa.sg_graph]
    if not near(o.xmin, 0, 1e-9) then
      worst = string.format('N=%d with %g Hz bins pinned from %g',
                            fftsa.sample_counts[i], fftsa.binhz, o.xmin)
    end
  end
  display.setvalue(fftsa.opt_n, fftsa.sample_to_idx(keep))
  fftsa.options_apply()
  return worst == nil, worst or 'every count pins from dc'
end)())
check('a zoom well above the first bin keeps its own low limit', (function()
  local flo0, fhi0 = fftsa.sg_flo_hz, fftsa.sg_fhi_hz
  fftsa.sg_set_xrange(8000, 16000)
  local o = OBJ[fftsa.sg_graph]
  -- Captured BEFORE the range is put back: reading o in the message would report the
  -- restored span and print a failure-looking line on a pass.
  local lo, hi = o.xmin, o.xmax
  local kept = near(lo, 8000, 1e-9) and near(hi, 16000, 1e-9)
  fftsa.sg_set_xrange(flo0, fhi0)
  return kept, string.format('pinned %g..%g, wanted 8000..16000', lo, hi)
end)())

-- THE GRID IS 10 ms AND THE FLOOR IS 50 ms, and those are two different numbers. They used
-- to be the same one: the period could only be a multiple of 0.05, so a frame needing 205 ms
-- was armed at 250 and lost a fifth of its rate to rounding alone. 0.05 is the timer's
-- minimum, which is not its resolution. Pinned either side of a boundary so the rounding
-- cannot drift unnoticed, and at the floor so a short frame cannot ask for less than the
-- timer will take.
-- A DMM7510 puts event 1727 on the glass as a modal prompt rather than in the log, so every
-- period it is armed with has to be a multiple of 0.05 -- which is exactly when 1727 does not
-- fire. Measured on a 6500: ten periods, the seven non-multiples warned and 0.05/0.10/0.25
-- did not.
check('on a DMM7510 every armed period is a multiple of 50 ms', (function()
  local keep = fftsa.model_str
  fftsa.model_str = 'DMM7510'
  local bad, b = nil, nil
  for b = 0.001, 0.400, 0.003 do
    local p = fftsa.tick_period(b)
    -- Integer multiple to within a rounding step, the arithmetic being in floating point.
    local k = p / 0.05
    if math.abs(k - math.floor(k + 0.5)) > 0.001 or p < fftsa.tick_min then
      bad = string.format('busy %.3f armed %.4f', b, p)
      break
    end
  end
  local g7, g65 = nil, nil
  g7 = fftsa.tick_grid_now()
  fftsa.model_str = 'DMM6500'
  g65 = fftsa.tick_grid_now()
  fftsa.model_str = keep
  return bad == nil and g7 == 0.050 and g65 == fftsa.tick_grid,
         bad or string.format('7510 grid %g, 6500 grid %g', g7, g65)
end)())
-- NO SETTING OF THE TWO LIVE KNOBS MAY STARVE THE INTERPRETER. A period that does not exceed
-- the work leaves no idle, and every button handler and socket statement is Lua -- measured on
-- the instrument as a total lockout that only ABORT recovered, taking the app with it.
check('no grid or slack setting lets the period fall to the work', (function()
  local kg, ki2, k7 = fftsa.tick_grid, fftsa.tick_idle, fftsa.tick_grid_7510
  local bad, g, i, b = nil, nil, nil, nil
  for _, g in ipairs({0.001, 0.01, 0.05, 0.1}) do
    for _, i in ipairs({-1, 0, 0.0001, 0.02}) do
      fftsa.tick_grid, fftsa.tick_grid_7510, fftsa.tick_idle = g, g, i
      for b = 0.01, 0.60, 0.007 do
        local p = fftsa.tick_period(b)
        if p < b + fftsa.tick_floor then
          bad = string.format('grid %g idle %g busy %.3f -> %.4f, only %.4f of room',
                              g, i, b, p, p - b)
        end
      end
      -- And a period on the floor is still on the grid, or 1727 fires on a 7510.
      local p = fftsa.tick_period(0.05)
      local k = p / g
      if math.abs(k - math.floor(k + 0.5)) > 0.001 then
        bad = bad or string.format('grid %g idle %g gives %.4f, off its own grid', g, i, p)
      end
      if bad ~= nil then break end
    end
    if bad ~= nil then break end
  end
  fftsa.tick_grid, fftsa.tick_idle, fftsa.tick_grid_7510 = kg, ki2, k7
  return bad == nil, bad or string.format('16 knob pairs x 85 work times, always at least '
                                          .. '%.0f ms of room and on the grid',
                                          1000 * fftsa.tick_floor)
end)())
check('tick_period rounds up to the 10 ms grid and never below the 50 ms floor', (function()
  -- near(), not equality: ticks * grid does not reproduce the literal exactly.
  --
  -- The slack is 0.5 ms on this grid -- a twentieth of a 10 ms step, where it was a
  -- twentieth of a 50 ms one -- so 80.1 ms still fits the 0.10 period it would have had
  -- without the idle floor, and 81 ms does not. Both are pinned: that pair is what stops the
  -- slack from quietly becoming a rule that always rounds down.
  --
  -- Everything at or under 30 ms of work lands on the floor, because 30 + 20 of idle is
  -- exactly it.
  return near(fftsa.tick_period(0.080), 0.10, 1e-9)
         and near(fftsa.tick_period(0.0801), 0.10, 1e-9)
         and near(fftsa.tick_period(0.081), 0.11, 1e-9)
         and near(fftsa.tick_period(0.085), 0.11, 1e-9)
         and near(fftsa.tick_period(0.040), 0.06, 1e-9)
         and near(fftsa.tick_period(0.029), 0.05, 1e-9)
         and near(fftsa.tick_period(0.005), 0.05, 1e-9)
         and near(fftsa.tick_period(0), 0.05, 1e-9)
         and near(fftsa.tick_period(0.185), 0.21, 1e-9),
         string.format('80 ms -> %.2f, 80.1 -> %.2f, 85 -> %.2f, 40 -> %.2f, 29 -> %.2f,'
                       .. ' 185 -> %.2f',
                       fftsa.tick_period(0.080), fftsa.tick_period(0.0801),
                       fftsa.tick_period(0.085), fftsa.tick_period(0.040),
                       fftsa.tick_period(0.029), fftsa.tick_period(0.185))
end)())

-- Why the rule is an amount and not a fraction. What the idle is for -- dispatching a press
-- the frame would otherwise swallow -- costs about the same whatever the frame cost, so the
-- period must leave at least fftsa.tick_idle free at every frame length, less the slack it
-- is allowed to spend on rate. A fifth-of-the-frame rule held back 85 ms at the long counts
-- and under a tenth of this floor at the short ones, which is the wrong way round.
-- THE DELIVERED GAP MUST NOT DRIVE THE PERIOD. 8.9 made it a floor, because plain_peak
-- under-reports the worst frame -- 0.110 armed against a measured 0.153 at 4096 -- and it
-- RATCHETED: fftsa.arm() deletes and recreates a display timer, that re-arm delays the next
-- frame, the delayed frame sets gap_peak above the period just armed, and nothing lowers it
-- again. On the glass 2048 went from 10.7 fps to 3. This pins the absence, and the deadband
-- that keeps a converged period from re-arming at all.
check('a long delivered gap does not ratchet the period, and converged periods settle',
      (function()
  fftsa.start()
  local realclock, realarm = os.clock, fftsa.arm
  local arms = 0
  fftsa.arm = function(p) arms = arms + 1 return realarm(p) end
  local t = 0
  os.clock = function()
    t = t + 0.001
    return t
  end
  -- Forty frames, each entered 300 ms apart: far longer than any period the work justifies,
  -- which is exactly the input that ratcheted. The period must not climb, and once it has
  -- settled the re-arms must stop.
  local i, seen = nil, {}
  for i = 1, 40 do
    t = t + 0.300
    fftsa.frame()
    seen[i] = fftsa.period
  end
  local armed_early = arms
  for i = 1, 40 do
    t = t + 0.300
    fftsa.frame()
  end
  local armed_late = arms - armed_early
  os.clock, fftsa.arm = realclock, realarm
  -- A stubbed clock makes the real work a few milliseconds, so the period belongs at the
  -- floor. The ratchet drove it past 0.3; anything near the floor is the fix holding.
  local ok = fftsa.period ~= nil and fftsa.period <= 0.10 and armed_late == 0
  local why = string.format('period=%s after 80 frames 300 ms apart,'
                            .. ' re-arms %d then %d, first=%s',
                            tostring(fftsa.period), armed_early, armed_late,
                            tostring(seen[1]))
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- A MODELLED PERIOD IS CORRECTED AT ONCE, AND A CONVERGED ONE IS NOT.
--
-- frame_estimate is a model, and the deadband used to gate the first correction after it. The
-- asymmetry made that worst in the direction that hurts: a model short of the truth by less
-- than tick_rise was never corrected, so the timer fired into a frame still running, the tick
-- was dropped, and the cadence was uneven at an effectively halved rate. Measured on the glass
-- at 8.97 in both directions of a size change -- several seconds of slow, uneven frames with
-- the F lit throughout, so the fast path was carrying every one of them.
--
-- The re-arm count is the assertion and not the period, because what the period converges to
-- depends on this harness's stubbed clock. A re-arm while modelled, none while converged.
check('a modelled period is corrected in one window; a converged one holds', (function()
  fftsa.start()
  local realclock, realarm = os.clock, fftsa.arm
  local arms = 0
  fftsa.arm = function(p) arms = arms + 1 return realarm(p) end
  local t = 0
  os.clock = function()
    t = t + 0.001
    return t
  end
  local i
  -- Converge, so what follows starts from a measured period and not a modelled one.
  for i = 1, 40 do
    t = t + 0.300
    fftsa.frame()
  end
  local base = fftsa.period
  -- BELOW the truth by less than tick_rise, which is the move the deadband refuses: raising
  -- needs tick_rise where dropping needs one grid step, so this is the direction that stalls.
  local short = (base or 0.05) - fftsa.tick_rise * 0.5
  if short < 0.005 then short = 0.005 end
  -- Converged: left alone, which is what stops a converged period chasing jitter.
  fftsa.period, fftsa.period_modelled, fftsa.work_seen = short, false, 0
  local a0 = arms
  for i = 1, 16 do
    t = t + 0.300
    fftsa.frame()
  end
  local held = arms - a0
  -- Modelled: adopted, in the same direction and by the same amount.
  fftsa.period, fftsa.period_modelled, fftsa.work_seen = short, true, 0
  local a1 = arms
  for i = 1, 16 do
    t = t + 0.300
    fftsa.frame()
  end
  local corrected = arms - a1
  os.clock, fftsa.arm = realclock, realarm
  local ok = held == 0 and corrected > 0 and base ~= nil
  local why = string.format('from %s set to %s: converged re-armed %d, modelled re-armed %d',
                            tostring(base), tostring(short), held, corrected)
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- A DEADBAND GOVERNS SLACK AND NEVER THE FLOOR.
--
-- Rising is deadbanded so a converged period stops chasing jitter, which is right for the slack
-- ABOVE the work. Below it there is no slack to trade: the timer fires into a frame still
-- running, the tick is dropped, frames run back to back, and the idle a press needs does not
-- exist -- so the operator reported every button on the screen starved, worst at 4096 and
-- stochastic, which is the ratchet arriving in some jitter orders and not others.
--
-- The asymmetry is what gets it there: falling takes one 10 ms grid step and rising takes the
-- 50 ms tick_rise, so work swinging between those two bounds walks the period down to the
-- fastest frame with no way back. At 4096 the capture alone varies 42 to 74 ms, inside that
-- window exactly.
--
-- Driven at the decision rather than through jitter, because what has to hold is the invariant
-- and not one sequence that reaches it: a 100 ms peak against an 80 ms period wants 120 ms, and
-- that 40 ms rise is refused by the 50 ms threshold. The period is then 20 ms SHORT of the
-- work, which is the state this forbids.
check('the deadband may not hold the period below the measured work', (function()
  fftsa.start()
  local realclock, realarm = os.clock, fftsa.arm
  local armed = nil
  fftsa.arm = function(pp) armed = pp return realarm(pp) end
  local t = 0
  os.clock = function() t = t + 0.001 return t end
  -- The starved state, injected: the frame's own work under a stubbed clock is a few
  -- milliseconds and the peaks are taken with max(), so these survive into the deadband.
  fftsa.period, fftsa.period_modelled = 0.080, false
  fftsa.plain_peak, fftsa.work_peak = 0.100, 0.100
  fftsa.work_seen, fftsa.ph_tick = 7, false
  local want_was = fftsa.tick_period(0.100)
  fftsa.frame()
  local per, wanted = fftsa.period, fftsa.armed_want
  os.clock, fftsa.arm = realclock, realarm
  -- Covered means the period leaves room for the work plus the floor. 0.080 is the refusal.
  local ok = per ~= nil and per >= 0.100 + fftsa.tick_floor and armed == per
  local why = string.format('peak 100 ms, period was 80: now %s (wanted %s, rise needs %s,'
                            .. ' so the move of %s would be refused), armed=%s',
                            tostring(per), tostring(wanted), tostring(fftsa.tick_rise),
                            tostring(want_was - 0.080), tostring(armed))
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- THE DMM7510's GRID IS 50 ms, AND EVERYTHING THAT COMPARES PERIODS HAS TO USE IT.
--
-- A period off the 50 ms grid raises event 1727. On a DMM6500 that goes to the event log and
-- the app runs on; on a DMM7510 it is a MODAL prompt over the running app -- it covers the
-- trace, waits for a press, and makes the control socket refuse every statement until it is
-- answered. That instrument is reached by a screen grab from another continent.
check('the grid is the one the model in force uses', (function()
  local save = fftsa.model_str
  fftsa.model_str = 'DMM6500' ; local g65 = fftsa.tick_grid_now()
  fftsa.model_str = 'DMM7510' ; local g75 = fftsa.tick_grid_now()
  -- An instrument that did not identify itself takes the measured 10 ms rather than guessing
  -- the stricter grid: the 6500 is what every figure in this app was measured on.
  fftsa.model_str = 'SOMETHINGELSE' ; local gun = fftsa.tick_grid_now()
  fftsa.model_str = save
  return g65 == 0.010 and g75 == 0.050 and gun == 0.010,
         string.format('6500 %s, 7510 %s, unidentified %s',
                       tostring(g65), tostring(g75), tostring(gun))
end)())

-- A ONE-STEP FALL MUST ACTUALLY BE TAKEN, and on this grid that is not free. Both sides of
-- the deadband's compare are grid multiples held as binary floats, and 0.05 is a decimal
-- fraction no binary float holds: of the twelve adjacent periods tick_period produces over
-- 0 to 600 ms of work, SEVEN measure one step apart as 0.04999999999999998890 -- under the
-- stored 0.05. An exact compare rejects those seven, and the period then sticks where it is
-- for the life of the app.
--
-- Driven through fftsa.frame rather than by re-testing the arithmetic here, which would only
-- check this gate's own copy of the rule. 0.200 down to 0.150 is one of the seven.
check('a one-step fall is taken where the step is 0.05', (function()
  fftsa.start()
  local keepmodel = fftsa.model_str
  fftsa.model_str = 'DMM7510'
  local realclock, realarm = os.clock, fftsa.arm
  local armed = nil
  fftsa.arm = function(pp) armed = pp return realarm(pp) end
  local t = 0
  os.clock = function() t = t + 0.001 return t end
  -- A 100 ms peak wants 150 ms on a 50 ms grid, against a period of 200: exactly one step
  -- down. The period is above the work, so the deadband proper decides this and not the floor
  -- rule, which would set need to 0 and pass it for the wrong reason.
  local want = fftsa.tick_period(0.100)
  local measured = 0.200 - want
  fftsa.period, fftsa.period_modelled = 0.200, false
  fftsa.plain_peak, fftsa.work_peak = 0.100, 0.100
  fftsa.work_seen, fftsa.ph_tick = 7, false
  fftsa.frame()
  local per = fftsa.period
  os.clock, fftsa.arm = realclock, realarm
  fftsa.model_str = keepmodel
  -- Against the grid multiple and not the literal: 3 * 0.05 is 0.15000000000000002 and the
  -- literal 0.150 is 0.14999999999999999, so an exact compare here fails for the same reason
  -- the deadband's did.
  local ok = math.abs(want - 3 * 0.05) < 1e-12 and per == want and armed == want
             and not (measured >= 0.050)
  local why = string.format('200 ms -> %s (one step measures %.17f, under the stored 0.05),'
                            .. ' period now %s, armed %s',
                            tostring(want), measured, tostring(per), tostring(armed))
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- AND THE COMPILED CONSTANT IS NOT READ ANYWHERE THE GRID IS MEANT. A behavioural gate cannot
-- reach the line: fftsa.frame returns on fftsa.halted, which earlier halt cases leave set, and
-- the deadband sits behind a window count as well. So this reads the source. Occurrence-precise
-- rather than line-matching, so a reformat that is still correct survives it.
check('fftsa.tick_grid is read only inside fftsa.tick_grid_now', (function()
  local fh = io.open('tsp/spectrum_app.tsp', 'r')
  if fh == nil then return false, 'cannot open tsp/spectrum_app.tsp' end
  local src = fh:read('*a')
  fh:close()
  local bad, nline, inacc, line = {}, 0, false, nil
  for line in string.gfind(src, '([^\n]*)\n') do
    nline = nline + 1
    if string.find(line, 'function fftsa.tick_grid_now', 1, true) ~= nil then inacc = true end
    -- tick_grid_7510 and tick_grid_now both contain the name, so the needle is the bare field
    -- followed by something that cannot continue an identifier -- OR by the end of the line,
    -- which is where the deadband's own read sits and which a trailing-character pattern
    -- alone walks straight past.
    local hit = string.find(line, 'fftsa%.tick_grid[^%w_]')
    if hit == nil then hit = string.find(line, 'fftsa%.tick_grid$') end
    if hit ~= nil then
      local decl = string.find(line, '^fftsa%.tick_grid%s*=') ~= nil
      local comment = string.find(line, '^%s*%-%-') ~= nil
      if not (decl or comment or inacc) then
        bad[table.getn(bad) + 1] = nline .. ': ' .. line
      end
    end
    if inacc and string.find(line, '^end', 1, true) ~= nil then inacc = false end
  end
  return table.getn(bad) == 0,
         string.format('%d line(s) scanned, %s', nline,
                       table.getn(bad) == 0 and 'no read outside the accessor'
                       or table.concat(bad, ' | '))
end)())

check('every frame length keeps the idle floor, and the long ones do not overpay',
      (function()
  local busy = {0.005, 0.02, 0.05, 0.08, 0.12, 0.2, 0.26, 0.34, 0.5, 0.9}
  local slack = 0.0025
  -- The floor itself, or this case compares the rule against whatever the rule used: at
  -- tick_idle = 0 every period trivially keeps a floor of nothing. The boundary case above
  -- pins the value; this pins that there is one.
  if not (fftsa.tick_idle >= 0.012) then
    return false, 'tick_idle is ' .. tostring(fftsa.tick_idle)
            .. ', at or under the 12 ms measured as too little to dispatch a press'
  end
  local i
  for i = 1, 10 do
    local b = busy[i]
    local p = fftsa.tick_period(b)
    local idle = p - b
    if idle < fftsa.tick_idle - slack - 1e-9 then
      return false, string.format('busy %g: period %g leaves %g, under the %g floor',
                                  b, p, idle, fftsa.tick_idle)
    end
    -- And never more than the floor plus a whole tick, or the rule has started reserving a
    -- proportion again: the tick rounding is the only thing allowed to add to the floor.
    if idle > fftsa.tick_idle + 0.05 + 1e-9 then
      return false, string.format('busy %g: period %g leaves %g, over a tick of overpay',
                                  b, p, idle)
    end
  end
  return true
end)())

-- Which frames count as carrying the display block, because the period is paced from the
-- worst frame that does NOT. sg_slow_tick answers two questions and the gesture clock in it
-- fires every 0.15 s, so keying on "did anything run" marks every frame at any count whose
-- period exceeds 150 ms -- every count from 4096 up -- as a block frame. plain_peak then
-- stays nil for the life of the setting and the period silently reverts to the worst frame
-- of all, at exactly the counts pacing from the plain frame was aimed at.
check('only the one-a-second block marks a frame as carrying it', (function()
  -- The gesture clock due, the one-a-second block not.
  fftsa.sg_scale_last, fftsa.sg_tick_last = nil, os.clock()
  local ran, heavy = fftsa.sg_slow_tick()
  local gesture = (ran == true and not heavy)
  -- Both due.
  fftsa.sg_scale_last, fftsa.sg_tick_last = nil, nil
  local ran2, heavy2 = fftsa.sg_slow_tick()
  local both = (ran2 == true and heavy2 == true)
  -- And the frame records the second answer, not the first.
  fftsa.sg_scale_last, fftsa.sg_tick_last = nil, os.clock()
  fftsa.ph_tick = true
  fftsa.frame_body()
  local framed = (fftsa.ph_tick == false or fftsa.ph_tick == nil)
  return gesture and both and framed,
         string.format('gesture ran=%s heavy=%s / both ran=%s heavy=%s / frame ph_tick=%s',
                       tostring(ran), tostring(heavy), tostring(ran2), tostring(heavy2),
                       tostring(fftsa.ph_tick))
end)())

-- An Apply that leaves the sample count alone keeps a period measured from real frames, so
-- it must not be flagged modelled: the flag makes the next frame re-arm from a single frame,
-- which deletes and recreates the timer and throws the measurement away. Reachable from an
-- adopted gesture, a span change or a window change -- every Apply that is not a count press.
check('an Apply that does not change the count keeps its measured period', (function()
  display.setvalue(fftsa.opt_n, 1)
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  display.setvalue(fftsa.opt_n, 2)
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  local on_change = fftsa.period_modelled
  fftsa.period_modelled = false
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  local on_same = fftsa.period_modelled
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  return on_change == true and on_same == false,
         string.format('count changed=%s, count unchanged=%s',
                       tostring(on_change), tostring(on_same))
end)())

-- The period is re-armed from frames that actually ran, not from frame_estimate(). The
-- model is a fit at one point count and one draw path: it predicted 80.4 ms at 512 and
-- 216 ms at 2048 against 212 measured. Divided by the occupancy target an error of that
-- size can land either side of a tick boundary, which is a 50 % swing in displayed rate. The mock's frames are far faster than the instrument's, so a
-- measured period must fall to the 0.05 s floor while the model still asks for 0.15 --
-- which is also what makes this fail if the re-arm is removed.
check('the timer period follows measured work, not the model', (function()
  display.setvalue(fftsa.opt_n, 1)
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  local modelled = fftsa.period
  local i
  for i = 1, 10 do fftsa.frame() end
  local measured = fftsa.period
  fftsa.options_apply()
  -- The model's own value is not pinned: it follows dsp.fft.spectrumtime and the sample
  -- count, and pinning it tests the mock. What matters is that it over-predicts and that
  -- measurement pulls the period down to the floor.
  return modelled > measured and near(measured, 0.05, 1e-9),
         string.format('model armed %.2f, measurement armed %.2f', modelled, measured)
end)())

-- The trace buffer is FILL_ONCE by choice, not by default. The widget draws a
-- continuous-fill buffer as a WRAPPING trace, joining its newest point back to its
-- oldest: a straight line across the whole plot, with the buffer itself perfectly
-- aligned while that line is on the glass, so the line is the fill mode and not a
-- rotation.
check('the fill mode on the buffer matches the one chosen', (function()
  display.setvalue(fftsa.opt_n, 1)
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  local want = buffer.FILL_ONCE
  if fftsa.sg_ring then want = buffer.FILL_CONTINUOUS end
  return fftsa.sg_buf.fillmode == want
         and buffer.FILL_ONCE ~= buffer.FILL_CONTINUOUS,
         string.format('ring=%s fillmode=%s wanted %s',
                       tostring(fftsa.sg_ring),
                       tostring(fftsa.sg_buf.fillmode), tostring(want))
end)())

-- The shipped fill mode, pinned deliberately rather than left to drift. 8.40 ships the ring
-- ON, which is the build that puts it in front of the operator; it goes back to false if the
-- axis moves or the seam draws inside the plot. Either way the value is a decision and this
-- is where it is recorded, so a change to it cannot be silent.
check('the shipped fill mode is the ring', (function()
  return fftsa.sg_ring == true, string.format('sg_ring=%s', tostring(fftsa.sg_ring))
end)())

-- Capacity has to equal the writes a pass makes, or the ring's cursor walks and the window
-- the widget draws sweeps instead of staying parked. That is the whole difference from the
-- ring that was tried and abandoned, so it gets its own case -- expressed against
-- sg_ring_cap rather than a literal, so it holds whichever way sg_fold is set.
check('a ring pass writes exactly its capacity', (function()
  local cap = fftsa.sg_ring_cap(200)
  local b = buffer.make(cap, buffer.STYLE_WRITABLE_FULL)
  b.fillmode = buffer.FILL_CONTINUOUS
  local keep, kb = fftsa.sg_ring, fftsa.sg_buf
  fftsa.sg_ring, fftsa.sg_buf = true, b
  local db, hz, i = {}, {}, nil
  for i = 1, 200 do db[i], hz[i] = -50 - i, 1000 * i end
  local wrote = fftsa.sg_fill(db, hz, 200)
  local n1, s1, e1 = b.n, b.startindex, b.endindex
  fftsa.sg_fill(db, hz, 200)
  local n2, s2, e2 = b.n, b.startindex, b.endindex
  fftsa.sg_ring, fftsa.sg_buf = keep, kb
  fftsa.del_buf(b)
  local want_cap = 200
  if fftsa.sg_fold then want_cap = 400 end
  return cap == want_cap and wrote == 200 and n1 == cap and n2 == cap
         and s1 == s2 and e1 == e2,
         string.format('cap=%d wrote=%s pass1=%d/%s..%s pass2=%d/%s..%s',
                       cap, tostring(wrote), n1, tostring(s1), tostring(e1),
                       n2, tostring(s2), tostring(e2))
end)())

-- What a pass looks like in each mode, and which one ships.
--
-- The widget CLOSES the trace -- it draws an edge from the last point back to the first, and
-- over points that rise monotonically in frequency that edge crosses the whole band.
-- Confirmed on the glass: a one-lap pass drew a line from the start of the trace to the end
-- of it. The fold removes it by making both joins a repeated point.
--
-- A straight-line spectrum cannot test this. A ramp's return edge is collinear with the ramp,
-- so the seam is invisible and one lap looks clean when it is not -- which is how the fold
-- came to be removed for one build. Use a shape with different values at the two ends.
--
-- Both modes stay exercised, because sg_fold switches the pass from one place.
check('a pass is a fold as shipped, and one lap when sg_fold is cleared', (function()
  local keepf, keep, kb = fftsa.sg_fold, fftsa.sg_ring, fftsa.sg_buf
  local n = 16
  local run = function(fold)
    fftsa.sg_fold = fold
    local cap = fftsa.sg_ring_cap(n)
    local b = buffer.make(cap, buffer.STYLE_WRITABLE_FULL)
    b.fillmode = buffer.FILL_CONTINUOUS
    fftsa.sg_ring, fftsa.sg_buf = true, b
    fftsa.sg_up = true
    local db, hz, i = {}, {}, nil
    for i = 1, n do db[i], hz[i] = -100 + i, 100 * i end
    local wrote = fftsa.sg_fill(db, hz, n)
    local s1, e1 = b.startindex, b.endindex
    -- Checked on the FIRST pass: with alternation the second one writes the band backwards,
    -- which is the point of it, so reading slot order after two passes proves nothing.
    local asc = true
    for i = 1, n do
      if b.readings[i] ~= db[i] or b.extravalues[i] ~= hz[i] then asc = false end
    end
    fftsa.sg_fill(db, hz, n)
    local s2, e2 = b.startindex, b.endindex
    -- A fold mirrors it into the second half; one lap has no second half to check.
    local mirrored = true
    if fold then
      for i = 1, n do
        if b.readings[cap + 1 - i] ~= db[i] or b.extravalues[cap + 1 - i] ~= hz[i] then
          mirrored = false
        end
      end
    end
    local r = { cap = cap, wrote = wrote, nn = b.n, asc = asc, mirrored = mirrored,
                parked = (s1 == s2 and e1 == e2) }
    fftsa.del_buf(b)
    return r
  end
  local one = run(false)
  local two = run(true)
  fftsa.sg_fold, fftsa.sg_ring, fftsa.sg_buf = keepf, keep, kb
  return one.cap == n and one.wrote == n and one.nn == n and one.asc and one.parked
         and two.cap == 2 * n and two.wrote == n and two.nn == 2 * n and two.asc
         and two.mirrored and two.parked and fftsa.sg_fold == true,
         string.format('one lap cap=%d n=%d asc=%s parked=%s | fold cap=%d n=%d '
                       .. 'mirrored=%s parked=%s | shipped fold=%s',
                       one.cap, one.nn, tostring(one.asc), tostring(one.parked),
                       two.cap, two.nn, tostring(two.mirrored), tostring(two.parked),
                       tostring(fftsa.sg_fold))
end)())

-- The property the one-lap pass rests on: the display task accumulates points into its own
-- 720-record ring across frames, so where one pass ENDS and the next BEGINS is an edge it
-- draws. Alternating direction makes every such join a repeated point. Checked on the real
-- buffer contents, pass after pass, because this is the thing that was wrong in 8.48 and 8.49.
check('consecutive one-lap passes join at a repeated point', (function()
  local keepf, keep, kb, keepu = fftsa.sg_fold, fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_up
  local n = 16
  fftsa.sg_fold, fftsa.sg_up = false, true
  local cap = fftsa.sg_ring_cap(n)
  local b = buffer.make(cap, buffer.STYLE_WRITABLE_FULL)
  b.fillmode = buffer.FILL_CONTINUOUS
  fftsa.sg_ring, fftsa.sg_buf = true, b
  local db, hz, i = {}, {}, nil
  for i = 1, n do db[i], hz[i] = -100 + i, 100 * i end
  -- Four passes, recording the first and last point each one wrote.
  local firsts, lasts, k = {}, {}, nil
  for k = 1, 4 do
    fftsa.sg_fill(db, hz, n)
    firsts[k] = { b.readings[1], b.extravalues[1] }
    lasts[k]  = { b.readings[cap], b.extravalues[cap] }
  end
  -- Pass k ends where pass k+1 begins, for every join.
  local joined = true
  for k = 1, 3 do
    if lasts[k][1] ~= firsts[k + 1][1] or lasts[k][2] ~= firsts[k + 1][2] then
      joined = false
    end
  end
  -- And the direction really does alternate, or the joins above would be a coincidence.
  local flipped = (firsts[1][2] ~= firsts[2][2]) and (firsts[1][2] == firsts[3][2])
  fftsa.sg_fold, fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_up = keepf, keep, kb, keepu
  fftsa.del_buf(b)
  return joined and flipped and cap == n,
         string.format('cap=%d joins=%s alternating=%s (pass starts at hz %s %s %s %s)',
                       cap, tostring(joined), tostring(flipped),
                       tostring(firsts[1][2]), tostring(firsts[2][2]),
                       tostring(firsts[3][2]), tostring(firsts[4][2]))
end)())

-- A short spectrum repeats its last point to fill the lap, so the pass is still exactly
-- capacity and the cursor still returns to slot 1. The repeats are zero-length edges.
check('a short ring pass is padded, not left short', (function()
  local cap = fftsa.sg_ring_cap(10)
  local b = buffer.make(cap, buffer.STYLE_WRITABLE_FULL)
  b.fillmode = buffer.FILL_CONTINUOUS
  local keep, kb, keepu = fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_up
  fftsa.sg_ring, fftsa.sg_buf = true, b
  fftsa.sg_up = true
  local db, hz, i = {}, {}, nil
  for i = 1, 4 do db[i], hz[i] = -70 - i, 250 * i end
  local wrote = fftsa.sg_fill(db, hz, 4)
  local n1, s1, e1 = b.n, b.startindex, b.endindex
  -- The ascending pass pads its tail with the last real point; read it before the next pass
  -- runs the other way.
  local tail = b.readings[10] == db[4] and b.extravalues[10] == hz[4]
  fftsa.sg_fill(db, hz, 4)
  local s2, e2 = b.startindex, b.endindex
  fftsa.sg_up = keepu
  fftsa.sg_ring, fftsa.sg_buf = keep, kb
  fftsa.del_buf(b)
  return wrote == 4 and n1 == cap and s1 == s2 and e1 == e2 and tail,
         string.format('wrote=%s n=%d cursor %s..%s then %s..%s padded tail=%s',
                       tostring(wrote), n1, tostring(s1), tostring(e1),
                       tostring(s2), tostring(e2), tostring(tail))
end)())

-- AN INTERRUPTED FILL MUST NOT LEAVE THE STAMP BEHIND THE RING.
--
-- buffer.write.reading refuses a timestamp below the one in the slot it overwrites, and the
-- firmware raises that refusal as event 4924 in a MODAL DIALOG over the running app -- which
-- also makes the control socket answer "a command from another interface is running" for every
-- statement, so the cause cannot be read back. Measured on the instrument after a socket ABORT
-- cut a fill in half: the app stopped drawing and needed an injected EXIT press to clear it.
--
-- So the stamp range is reserved BEFORE the first write. This drives that by raising inside
-- the fill, which is what an abort does, and then asking whether the stamp is clear of every
-- timestamp the half-finished pass already wrote.
check('a fill cut off part-way leaves sg_stamp above every timestamp it wrote', (function()
  local cap = 20
  local b = buffer.make(cap, buffer.STYLE_WRITABLE_FULL)
  b.fillmode = buffer.FILL_CONTINUOUS
  local keep, kb, keepf, keeps = fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_fold, fftsa.sg_stamp
  fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_fold = true, b, true
  fftsa.sg_stamp = 1000
  local db, hz, i = {}, {}, nil
  for i = 1, 10 do db[i], hz[i] = -70 - i, 250 * i end
  -- Fail the fifth append, the way an abort lands mid-loop. The real write is restored
  -- immediately after, so nothing below this case sees the stub.
  local realwr = buffer.write.reading
  local seen, hit = 0, 0
  buffer.write.reading = function(bb, v, x, t, st)
    seen = seen + 1
    if seen == 5 then error('aborted mid-fill') end
    hit = t
    return realwr(bb, v, x, t, st)
  end
  local ok = pcall(fftsa.sg_fill, db, hz, 10)
  buffer.write.reading = realwr
  local after = fftsa.sg_stamp
  fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_fold = keep, kb, keepf
  fftsa.sg_stamp = keeps
  fftsa.del_buf(b)
  return (not ok) and after > hit and hit > 0,
         string.format('raised=%s highest timestamp written=%d, sg_stamp now %d',
                       tostring(not ok), hit, after)
end)())

-- Off, sg_fill is the shipped fill and nothing else: a clear, then one append a point.
check('with the ring off sg_fill clears and writes nseg', (function()
  local b = buffer.make(300, buffer.STYLE_WRITABLE_FULL)
  local keep, kb = fftsa.sg_ring, fftsa.sg_buf
  fftsa.sg_ring, fftsa.sg_buf = false, b
  local db, hz, i = {}, {}, nil
  for i = 1, 40 do db[i], hz[i] = -60 - i, 50 * i end
  fftsa.sg_fill(db, hz, 40)
  local a = b.n
  fftsa.sg_fill(db, hz, 40)
  local c = b.n
  fftsa.sg_ring, fftsa.sg_buf = keep, kb
  fftsa.del_buf(b)
  return a == 40 and c == 40, string.format('first=%d second=%d, a missing clear gives 80',
                                            a, c)
end)())

-- ---------------------------------------------------------------------------
-- The pixel fill's place in the frame, with the pixel path itself stubbed.
--
-- fftsa.nl.px_* is gated in tools/test_nl_reattach.lua against a real ring image. What belongs
-- here is the other half: that THE APPEND PATH IS STILL THE FALLBACK, and that it is reached
-- in every case where the pixel path does not draw -- switched off, no nl module at all, not
-- engaged, declining a frame, or raising.
-- ---------------------------------------------------------------------------

-- A trace buffer and a stub nl, returned so each case can drive one frame and put it all back.
local function pixbed(pxstate, frameresult, framebody)
  local b = buffer.make(fftsa.sg_ring_cap(20), buffer.STYLE_WRITABLE_FULL)
  b.fillmode = buffer.FILL_CONTINUOUS
  local saved = { ring = fftsa.sg_ring, buf = fftsa.sg_buf, pix = fftsa.sg_pix,
                  nl = fftsa.nl, stamp = fftsa.sg_stamp, wr = buffer.write.reading }
  local log = { appends = 0, armed_after = nil, frames = 0 }
  buffer.write.reading = function(bb, v, x, t, st)
    log.appends = log.appends + 1
    return saved.wr(bb, v, x, t, st)
  end
  fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_pix = true, b, true
  fftsa.nl = {
    px = { state = pxstate },
    px_frame = function(db, hz, nseg, tb, t)
      log.frames = log.frames + 1
      log.frame_tb, log.frame_t = tb, t
      if framebody ~= nil then return framebody(db, hz, nseg, tb, t) end
      return frameresult
    end,
    px_try = function(db, hz, nseg, tb, t)
      -- When the search ran, measured in appends already made. The needle is db[1] and the
      -- only thing that puts it into the ring is the fill, so a search that runs before the
      -- appends would be matching this frame's needle against last frame's records.
      log.armed_after = log.appends
      return nil
    end,
    px_off = function(why) fftsa.nl.px.state = 'off'; fftsa.nl.px.why = why end,
    px_restart = function(why) fftsa.nl.px.state = 'idle'; fftsa.nl.px.why = why end,
  }
  local db, hz, i = {}, {}, nil
  for i = 1, 20 do db[i], hz[i] = -60 - i, 50 * i end
  return b, saved, log, db, hz
end

local function pixbed_done(b, saved)
  fftsa.sg_ring, fftsa.sg_buf, fftsa.sg_pix = saved.ring, saved.buf, saved.pix
  fftsa.nl, fftsa.sg_stamp = saved.nl, saved.stamp
  buffer.write.reading = saved.wr
  fftsa.del_buf(b)
end

check('the search runs after the fill, never before it', (function()
  local b, saved, log, db, hz = pixbed('seek', nil, nil)
  local n = fftsa.sg_fill(db, hz, 20)
  local want = fftsa.sg_ring_cap(20)
  pixbed_done(b, saved)
  return n == 20 and log.appends == want and log.armed_after == want,
         string.format('appends=%d, the search saw %s of them, a pass is %d',
                       log.appends, tostring(log.armed_after), want)
end)())

check('an engaged pixel path replaces the pass, and the fill appends nothing', (function()
  local b, saved, log, db, hz = pixbed('on', 20, nil)
  fftsa.sg_stamp = 1000
  local n = fftsa.sg_fill(db, hz, 20)
  local st = fftsa.sg_stamp
  pixbed_done(b, saved)
  -- One timestamp, reserved before px_frame is handed it. The append inside px_frame is
  -- stubbed out here, so the appends counted are the fill's, and there must be none.
  return n == 20 and log.frames == 1 and log.appends == 0
         and log.frame_t == 1001 and st == 1001,
         string.format('n=%s frames=%d appends=%d t=%s sg_stamp=%d', tostring(n),
                       log.frames, log.appends, tostring(log.frame_t), st)
end)())

check('a pixel frame that raises falls back to appends and switches itself off', (function()
  local b, saved, log, db, hz = pixbed('on', nil, function() error('ring went away', 0) end)
  local n = fftsa.sg_fill(db, hz, 20)
  local want = fftsa.sg_ring_cap(20)
  local state, why = fftsa.nl.px.state, fftsa.nl.px.why
  pixbed_done(b, saved)
  return n == 20 and log.appends == want and state == 'off'
         and string.find(tostring(why), 'raised', 1, true) ~= nil,
         string.format('n=%s appends=%d of %d, state=%s why=%s', tostring(n), log.appends,
                       want, tostring(state), tostring(why))
end)())

check('a pixel frame that declines the frame falls back to appends and stays on', (function()
  local b, saved, log, db, hz = pixbed('on', nil, nil)
  local n = fftsa.sg_fill(db, hz, 20)
  local want = fftsa.sg_ring_cap(20)
  local state = fftsa.nl.px.state
  pixbed_done(b, saved)
  return n == 20 and log.appends == want and state == 'on',
         string.format('appends=%d of %d, state=%s', log.appends, want, tostring(state))
end)())

check('with the switch off nothing of the pixel path is reached', (function()
  local b, saved, log, db, hz = pixbed('on', 20, nil)
  fftsa.sg_pix = false
  local n = fftsa.sg_fill(db, hz, 20)
  local want = fftsa.sg_ring_cap(20)
  pixbed_done(b, saved)
  return n == 20 and log.frames == 0 and log.armed_after == nil and log.appends == want,
         string.format('frames=%d appends=%d of %d', log.frames, log.appends, want)
end)())

check('with no nl module at all the fill is the one that always worked', (function()
  local b, saved, log, db, hz = pixbed('on', 20, nil)
  fftsa.nl = nil
  local n = fftsa.sg_fill(db, hz, 20)
  local want = fftsa.sg_ring_cap(20)
  pixbed_done(b, saved)
  return n == 20 and log.appends == want,
         string.format('appends=%d of %d', log.appends, want)
end)())

-- FILL_ONCE never reaches the pixel path: it clears, and a clear resets the display task's own
-- ring, so the drawn window is whatever this frame has written so far rather than a full one.
check('the pixel path is not reached under FILL_ONCE', (function()
  local b, saved, log, db, hz = pixbed('on', 20, nil)
  fftsa.sg_ring = false
  local n = fftsa.sg_fill(db, hz, 20)
  pixbed_done(b, saved)
  return n == 20 and log.frames == 0 and log.armed_after == nil and log.appends == 20,
         string.format('frames=%d armed=%s appends=%d', log.frames,
                       tostring(log.armed_after), log.appends)
end)())

-- THE ONE FAILURE THAT CANNOT BE FALLEN BACK FROM. The ring belongs to a trace object; freeing
-- that object frees the ring, and a frame that then writes 40 KB into it is writing into the
-- heap's free list -- which is how 0x318FC0, PegRect::operator& on a freed widget, is reached.
-- Every place that removes a trace or replaces a trace buffer has to say so first.
-- BEFORE the removeall, not merely somewhere in the same function: between the free and the
-- stop, a frame would write into memory that has gone back to the allocator. So each hook is
-- asserted against how many removeall calls had already been made when it fired.
check('every place that frees a trace stops the pixel path before it does', (function()
  local stops, nremove = {}, 0
  local saved = { nl = fftsa.nl, removeall = display.graph.removeall,
                  trace = FFTSA_TRACE, mark = FFTSA_MARK }
  local function arm(tag)
    nremove = 0
    fftsa.nl = { px = { state = 'on' },
                 px_restart = function(why) stops[tag] = nremove end }
  end

  -- A counting removeall for the bind, which has to finish: a raise there would leave the
  -- graph with no trace for every case after this one.
  display.graph.removeall = function(g) nremove = nremove + 1 end
  arm('bind')
  fftsa.sg_bind()

  -- And a RAISING one for the two that reallocate. The raise is the boundary being measured:
  -- it stops each function at its own removeall, so a stop recorded at all was recorded before
  -- the free -- and nothing past that point runs, which is what keeps these two from taking
  -- the buffers and the handover globals with them.
  display.graph.removeall = function(g)
    nremove = nremove + 1
    error('removeall reached', 0)
  end

  arm('make')
  local made, realmake = {}, buffer.make
  buffer.make = function(n, style)
    local b = realmake(n, style)
    made[table.getn(made) + 1] = b
    return b
  end
  local madeok = pcall(fftsa.sg_make_buffer, fftsa.sg_nbins, fftsa.sg_buf.capacity + 2)
  buffer.make = realmake
  local mi
  for mi = 1, table.getn(made) do fftsa.del_buf(made[mi]) end

  arm('destroy')
  local destok = pcall(fftsa.sg_destroy, false)

  display.graph.removeall = saved.removeall
  fftsa.nl = saved.nl
  FFTSA_TRACE, FFTSA_MARK = saved.trace, saved.mark
  return stops['bind'] == 0 and stops['make'] == 0 and stops['destroy'] == 0
         and not madeok and not destok,
         string.format('removeall calls already made when each fired: bind=%s make=%s '
                       .. 'destroy=%s (both reallocators stopped at it: %s %s)',
                       tostring(stops['bind']), tostring(stops['make']),
                       tostring(stops['destroy']), tostring(not madeok), tostring(not destok))
end)())

-- The shipped defaults for the pixel path, pinned where a change to either cannot be silent.
-- ON, and the repaint by cursor. Measured on the glass: it engages by pointer and draws the
-- same spectrum, for 56.8 ms a frame against the fill's 93.2. The append fill stays as the
-- fallback and every refusal returns to it, which is what makes the default safe rather than
-- the path being incapable of failing. The repaint mode is the other half: 'append' wraps the
-- trace two frames in three, so shipping ON is only defensible with 'cursor'.
-- THE SERIES THE TRACE IS WRITTEN FROM HAS TO BE BIT-STABLE. measure_fs is (n-1)/(tN-t1) off
-- each capture's own timestamps, so it moves in the last bits every frame, and the pixel path
-- keys its slot map on the frequencies the firmware stored when the appends ran -- a series
-- that moves at all invalidates the map. Measured on the instrument as the drop reason "the
-- frequency series moved under the slot map", 556 MB swept recovering from it fifteen times.
check('the bin width is held against jitter and adopts a rate that really moved', (function()
  local keepm, keepn = fftsa.measure_fs, fftsa.n
  local keeppin, keeprp = fftsa.binhz_pin, fftsa.binhz_repins
  local rate = 100000
  fftsa.n = 2048
  fftsa.binhz_pin, fftsa.binhz_repins = nil, 0
  fftsa.measure_fs = function() return rate end
  local first = fftsa.binhz_hold(nil)
  local i, same = nil, true
  for i = 1, 20 do
    -- A different number every frame, alternating sign, all well inside BINHZ_REPIN.
    local sign = 1
    if math.mod(i, 2) == 0 then sign = -1 end
    rate = 100000 * (1 + sign * 1e-5 * i)
    if fftsa.binhz_hold(nil) ~= first then same = false end
  end
  local heldrp = fftsa.binhz_repins
  rate = 100000 * 1.01
  local moved = fftsa.binhz_hold(nil)
  local movedrp = fftsa.binhz_repins
  fftsa.measure_fs, fftsa.n = keepm, keepn
  fftsa.binhz_pin, fftsa.binhz_repins = keeppin, keeprp
  return same and heldrp == 0 and moved ~= first and movedrp == 1,
         string.format('held=%s over 20 jittered frames (repins=%d), then %g -> %g (repins=%d)',
                       tostring(same), heldrp, first, moved, movedrp)
end)())

check('the shipped defaults for the pixel path are recorded here', (function()
  return fftsa.sg_pix == true and fftsa.sg_pix_repaint == 'cursor',
         string.format('sg_pix=%s repaint=%s', tostring(fftsa.sg_pix),
                       tostring(fftsa.sg_pix_repaint))
end)())

-- sg_ncol is a live knob, and changing it must not touch the allocation: the buffer stays
-- at the 680 it was made with and the frame simply writes fewer points. This is what lets
-- the point count be traded against the frame rate from the socket instead of by
-- reinstalling, so it is asserted rather than assumed.
check('the point count can be changed without reallocating anything', (function()
  local keep = fftsa.sg_ncol
  local trace = fftsa.sg_buf
  local bufs0 = livebufs()
  local made = 0
  local realmake = buffer.make
  buffer.make = function(cap, style)
    if style == buffer.STYLE_WRITABLE_FULL then made = made + 1 end
    return realmake(cap, style)
  end
  -- What a raise does depends on the mode, and THAT is the ring's one cost. FILL_ONCE has
  -- the sg_maxpts ceiling as headroom, so sg_ncol goes up to it live. A ring is exactly as
  -- big as a pass, so a raise past it is clamped and a real raise needs an Apply, which
  -- reallocates. A lower count still works live either way: under the ring the shortfall
  -- is padded with sentinels below the floor, which is what keeps the cursor stationary.
  local want_up = 340
  if fftsa.sg_ring then want_up = fftsa.sg_points_max() end
  fftsa.sg_ncol = 340
  fftsa.frame()
  local at340 = fftsa.sg_nwrote
  local full = fftsa.sg_buf.n
  fftsa.sg_ncol = keep
  fftsa.frame()
  local restored = fftsa.sg_nwrote
  buffer.make = realmake
  -- Only the compiled path goes through sg_fill. The interpreted one clears sg_buf inside
  -- dsp.spectrum, so under the ring it would leave the buffer part full -- which is why the
  -- ring requires that path, and why this asserts the ring invariant only when it ran.
  local held = full == at340
  if fftsa.sg_ring and fftsa.nl_frame then held = full == fftsa.sg_capacity() end
  return at340 == want_up and restored == keep and made == 0 and held
         and fftsa.sg_buf == trace and livebufs() == bufs0
         and trace.capacity == fftsa.sg_capacity(),
         string.format('raise -> %d (wanted %d), %d -> %d, allocations %d, n %d, capacity %d',
                       at340, want_up, keep, restored, made, full, trace.capacity)
end)())

-- THE WINDOW. The trace buffer is bound for the life of the app and refilled in place,
-- so it sits at n = 0 from the clear to the last write and a paint landing there draws a
-- blank or partial trace. Nothing can remove that window: the firmware needs the clear
-- before a FILL_ONCE buffer can be rewritten.
--
-- So the window is made as narrow as possible: every value is computed into preallocated
-- arrays BEFORE the clear, leaving only buffer.write.reading inside it. A point costs
-- about 109 us to produce and 51.6 of that is the write, so this is better than half.
--
-- Counting writes cannot see this: they land after the clear either way. Counting the dB
-- conversions can, because staging puts every log10 before it.
check('the refill stages every value before clearing, so only writes are in the window',
      (function()
  local buf = fftsa.sg_buf
  local w0 = WRITES
  refill()
  local staged_after = LOG10S - LOG10_AT_CLEAR
  local wrote_before = CLEAR_AT_WRITES - w0
  local wrote_after  = WRITES - CLEAR_AT_WRITES
  return staged_after == 0 and wrote_before == 0
         and wrote_after == fftsa.sg_nwrote and buf.n == fftsa.sg_nwrote,
         string.format('%d dB conversions inside the window, %d writes before the clear,'
                       .. ' %d after, n %d of %d', staged_after, wrote_before,
                       wrote_after, buf.n, fftsa.sg_nwrote)
end)())

-- ---------- the merge's own regressions, each failable by reverting one line ----------

-- F1. The pool refuses from the end of the create list, and opt_n / opt_info / the
-- preview timer are the last three objects build_options() makes. Unguarded, the raise
-- lands before changescreen and the Options button is dead for the life of the app.
check('a refused options handle does not kill the Options button', (function()
  local keepinfo, keepn = fftsa.opt_info, fftsa.opt_n
  local scr0 = display.active
  local r1 = fftsa.options()
  fftsa.show_main()
  fftsa.opt_info = nil                       -- settext raise site
  local r2 = fftsa.options()
  local after2 = display.active
  fftsa.show_main()
  fftsa.opt_info, fftsa.opt_n = keepinfo, nil   -- getvalue raise site
  local r3 = fftsa.options()
  local after3 = display.active
  fftsa.opt_n = keepn
  fftsa.show_main()
  return r1 and r2 and r3 and after2 == fftsa.optscr and after3 == fftsa.optscr,
         string.format('ok %s/%s/%s, screens %s/%s', tostring(r1), tostring(r2),
                       tostring(r3), tostring(after2 == fftsa.optscr),
                       tostring(after3 == fftsa.optscr))
end)())

-- F4. An off-list count can only arrive from a host assignment, but raising on it took
-- Options and Apply down together with no way back but End App.
check('an off-list sample count leaves Options and Apply working', (function()
  local keep = fftsa.n
  fftsa.n = 3000
  local opened = fftsa.options()
  local onscr = display.active == fftsa.optscr
  display.setvalue(fftsa.opt_n, 1)
  local applied = fftsa.options_apply()
  local landed = fftsa.n
  fftsa.n = keep
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  return opened and onscr and applied and landed == fftsa.sample_counts[1],
         string.format('opened=%s applied=%s n=%s', tostring(opened),
                       tostring(applied), tostring(landed))
end)())

-- A field whose handle the pool never gave us costs that field and nothing else: the
-- reads test for nil and fall back, so the span still commits and the axis, the cover and
-- the message all describe the same one.
check('a missing field costs that field alone, and the span still commits', (function()
  local flo0, fhi0 = fftsa.flo, fftsa.fhi
  local keepn, n0 = fftsa.opt_n, fftsa.n
  display.setvalue(fftsa.opt_flo, 2000)
  display.setvalue(fftsa.opt_fhi, 30000)
  fftsa.opt_n = nil                          -- the handle the pool could not give us
  local ok = fftsa.options_apply()
  fftsa.opt_n = keepn
  local kept = fftsa.n == n0
  local moved = fftsa.flo == 2000 and fftsa.fhi == 30000
  display.setvalue(fftsa.opt_flo, flo0)
  display.setvalue(fftsa.opt_fhi, fhi0)
  fftsa.options_apply()
  return ok and kept and moved,
         string.format('ok=%s n %s->%s, span %g..%g', tostring(ok), tostring(n0),
                       tostring(fftsa.n), 2000, 30000)
end)())

-- F2. The refill clears the bound buffer before rewriting it, so a raise inside it does
-- empty the buffer -- and frame()'s recovery must NOT re-add a trace over the empty one,
-- because the firmware binds nothing to an empty buffer and the trace would then never
-- draw again, silently, with the peak table still updating. Skipping the re-add needs no
-- recovery: the trace was never removed, and the next good refill draws through the
-- binding it still has. Both halves are asserted, since a re-add that bound nothing
-- would leave every other check here looking healthy.
check('a refill that raises empties the buffer, and the next frame recovers', (function()
  display.setvalue(fftsa.opt_rng, 3)
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  fftsa.errrun, fftsa.errcount = 0, 0
  local g = fftsa.sg_graph
  local adds0 = OBJ[g].adds
  local realwr = buffer.write.reading
  buffer.write.reading = function() error('refill-boom', 0) end
  fftsa.frame()
  buffer.write.reading = realwr
  local emptied = fftsa.sg_buf.n == 0 and fftsa.errrun > 0
  local noadd = OBJ[g].adds == adds0
  fftsa.frame()
  local bound = (OBJ[g].traces or 0) > 0 and OBJ[g].buffer == fftsa.sg_buf
  fftsa.errrun, fftsa.errcount = 0, 0
  return emptied and noadd and bound and fftsa.sg_buf.n > 0,
         string.format('emptied=%s re-added=%s bound=%s n=%d', tostring(emptied),
                       tostring(not noadd), tostring(bound), fftsa.sg_buf.n)
end)())

-- F8. Three quarters of the preview tracked the edit and the window label did not.
check('the preview line previews the window too, not the applied one', (function()
  local wi0 = fftsa.win_i
  local other = 1
  if wi0 == 1 then other = 2 end
  display.setvalue(fftsa.opt_win, fftsa.win_names[other])
  fftsa.options_preview()
  local shown = obj_at(fftsa.opt_info).text
  display.setvalue(fftsa.opt_win, fftsa.win_names[wi0])
  fftsa.options_preview()
  local wanted = fftsa.win_names[other]
  return string.find(shown, wanted, 1, true) ~= nil,
         'field=' .. wanted .. ' line=' .. tostring(shown)
end)())

-- T1. The hoist: sg_nbins has to describe the new size before the sg_set_xrange() at
-- the top of apply(), because the legend reports how many bins land in the span.
-- A 501 Hz span holds 2 bins at 512 samples and 82 at 16384, so the warning appears at
-- one size and not at the other. The match is on the warning's own words: the settings
-- line always carries a bin WIDTH, so a bare 'bin' matches either way.
check('the legend bin count follows a resize in the same Apply', (function()
  -- Narrow enough that the smallest count the list offers still holds only a bin or two,
  -- derived because the bin width follows both the list and the rate: a stop near 2 kHz
  -- takes the floor rate, where the smallest count gives 24.41 Hz bins and a window wide
  -- enough to hold five would not fire the message at either size.
  local w = 1.5 * fftsa.fs_min / fftsa.sample_counts[1]
  display.setvalue(fftsa.opt_flo, 1999)
  display.setvalue(fftsa.opt_fhi, 1999 + w)
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  local atsmall = fftsa.sg_xunit_text()
  local nsmall = fftsa.sg_nbins
  display.setvalue(fftsa.opt_n, 6)           -- the largest the list offers
  fftsa.options_apply()
  local atbig = fftsa.sg_xunit_text()
  local nb = fftsa.sg_nbins
  display.setvalue(fftsa.opt_n, 1)
  display.setvalue(fftsa.opt_flo, 1000)
  display.setvalue(fftsa.opt_fhi, 50000)
  fftsa.options_apply()
  -- The bin count in the message is not pinned -- it follows the count and the span, and a
  -- literal here would have to move every time the list does. What is asserted is that the
  -- narrow span reports a bin count at the smallest size and stops reporting one at the
  -- largest, and that the largest really is half the sample count.
  return nb == fftsa.sample_counts[6] / 2 and nb > nsmall
         and string.find(atsmall, 'in the span', 1, true) ~= nil
         and string.find(atbig, 'in the span', 1, true) == nil,
         'small: ' .. tostring(atsmall) .. ' | big: ' .. tostring(atbig)
end)())

-- F13. Three constants that have to agree and nothing said so.
-- ---------- the trace column cap ----------

-- The graph is 784 px wide, so above the cap the firmware is handed points to throw away
-- by a rule that can discard the bin a tone sits in.
check('the trace never exceeds the column cap at any sample count', (function()
  local worst, worstn = 0, 0
  local i
  for i = 1, table.getn(fftsa.sample_counts) do
    display.setvalue(fftsa.opt_n, i)
    if not fftsa.options_apply() then return false, fftsa.lasterr end
    fftsa.frame()
    if fftsa.sg_buf.n > worst then worst, worstn = fftsa.sg_buf.n, fftsa.sample_counts[i] end
    if fftsa.sg_buf.n > fftsa.sg_maxpts then
      return false, string.format('N=%d wrote %d > cap %d', fftsa.sample_counts[i],
                                  fftsa.sg_buf.n, fftsa.sg_maxpts)
    end
    if fftsa.sg_buf.n > fftsa.sg_buf.cap then
      return false, 'overran the buffer at N=' .. fftsa.sample_counts[i]
    end
  end
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  return true, string.format('worst %d points at N=%d, cap %d', worst, worstn,
                             fftsa.sg_maxpts)
end)())

-- EVERY BIN IS COVERED BY SOME COLUMN'S RUN, which is the real guarantee and holds at every
-- size. One bin per column holds only at the smallest count the app ever offered: at 1024 the
-- span holds 501 bins over 255 columns. Nothing is lost by that, because dsp_reduce takes the
-- maximum over each column's run of bins, so a column covering two reports the taller and
-- each column spans about the same 195 Hz. The
-- partition is what matters, so the partition is what is checked, against the same
-- quotient-and-remainder walk the C uses.
check('the column runs partition the span, so no bin escapes the maximum', (function()
  display.setvalue(fftsa.opt_rng, 3)
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  fftsa.frame()
  local nb = fftsa.sg_nbins
  local kmin, kmax = fftsa.sg_window_bins(nb, fftsa.binhz)
  local npts = kmax - kmin + 1
  local ncol = fftsa.sg_ncol
  -- dsp_reduce's walk: qstep/rstep carried as integers, segment c covering offsets
  -- [q0, q1-1]. Every offset must land in exactly one run.
  local hits = {}
  local qstep, rstep = math.floor(npts / ncol), math.mod(npts, ncol)
  local q0, q1, r1 = 0, qstep, rstep
  local c, overlap = nil, 0
  for c = 0, ncol - 1 do
    local oa, ob = q0, q1 - 1
    if ob < oa then ob = oa end
    if ob > npts - 1 then ob = npts - 1 end
    local o
    for o = oa, ob do
      if hits[o] ~= nil then overlap = overlap + 1 end
      hits[o] = true
    end
    q0 = q1
    q1 = q1 + qstep
    r1 = r1 + rstep
    if r1 >= ncol then q1 = q1 + 1; r1 = r1 - ncol end
  end
  local missing, o = 0, nil
  for o = 0, npts - 1 do
    if hits[o] == nil then missing = missing + 1 end
  end
  return missing == 0 and overlap == 0 and fftsa.sg_buf.n == ncol,
         string.format('%d bins over %d columns, %d uncovered, %d doubled, %d written',
                       npts, ncol, missing, overlap, fftsa.sg_buf.n)
end)())

-- The narrowest stop the form offers has far fewer bins than columns, so the reduce runs
-- with a zero quotient and every column carrying at most one bin. Driven through a real
-- Apply and a frame, because lowering the floor is only safe if that regime draws.
check('the narrowest stop the form offers still fills the trace', (function()
  local lo0, hi0 = fftsa.flo, fftsa.fhi
  display.setvalue(fftsa.opt_n, 1)
  display.setvalue(fftsa.opt_flo, fftsa.flomin)
  display.setvalue(fftsa.opt_fhi, fftsa.fhi_min)
  local ok = fftsa.options_apply()
  -- Only on refusal: lasterr outlives whichever earlier case last set it, and a stale
  -- string beside a successful Apply reads as the reason this one failed.
  local why = 'no refusal'
  if not ok then why = tostring(fftsa.lasterr) end
  fftsa.frame()
  local kmin, kmax = fftsa.sg_window_bins(fftsa.sg_nbins, fftsa.binhz)
  local npts, written, err = kmax - kmin + 1, fftsa.sg_buf.n, fftsa.errrun
  display.setvalue(fftsa.opt_flo, lo0)
  display.setvalue(fftsa.opt_fhi, hi0)
  fftsa.options_apply()
  return ok and err == 0 and written == fftsa.sg_ncol and npts >= 2
         and npts < fftsa.sg_ncol,
         string.format('%g to %g Hz: %d bins, %d written, errrun %d, apply %s (%s)',
                       fftsa.flomin, fftsa.fhi_min, npts, written, err, tostring(ok),
                       tostring(why))
end)())

-- The point of max-per-column: a tone in any bin reaches the trace. Stride sampling
-- would miss it, and so can the firmware's own decimation.
check('a tone survives decimation whatever bin it lands in', (function()
  display.setvalue(fftsa.opt_n, 6)                     -- 16384, 8192 bins
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  local nb = fftsa.sg_nbins
  local kmin, kmax = fftsa.sg_window_bins(nb, fftsa.binhz)
  local pwr = fftsa.fft_pwr
  local keep = {}
  local j
  for j = kmin, kmax do keep[j] = pwr[j]; pwr[j] = 1e-18 end
  local tried, found, missed = 0, 0, -1
  local off
  for off = 0, 71 do                                   -- more than one column wide
    local k = kmin + 97 + off
    if k <= kmax then
      pwr[k] = 1.0                                     -- a lone 1 V^2 tone
      refill()
      pwr[k] = 1e-18
      local want = (k - 1) * fftsa.binhz
      -- Within one column: the trace carries each column's own frequency, so a tone is
      -- drawn at its column rather than its bin. What must survive is the LEVEL --
      -- taking the column maximum is what guarantees a narrow tone is not dropped.
      local tol = 1.5 * fftsa.binhz * (kmax - kmin + 1) / fftsa.sg_ncol
      if tol < 1.5 * fftsa.binhz then tol = 1.5 * fftsa.binhz end
      local hit = false
      local q
      for q = 1, fftsa.sg_buf.n do
        if fftsa.sg_buf.readings[q] > -10
           and math.abs(fftsa.sg_buf.extra[q] - want) < tol then hit = true end
      end
      tried = tried + 1
      if hit then found = found + 1 elseif missed < 0 then missed = k end
    end
  end
  for j = kmin, kmax do pwr[j] = keep[j] end
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  return tried > 0 and found == tried,
         string.format('%d of %d bin positions reached the trace, first miss at bin %d',
                       found, tried, missed)
end)())

-- The floor reads as a band, not as its upper envelope: min and max both present.
-- The guarantee, swept over every sample count AND a range of spans: the widget is
-- never handed more segments than the budget, whatever the column arithmetic does.
check('the widget never gets more than the point budget, any size or span', (function()
  local spans = {{10, 50000}, {10, 1000}, {1000, 2000}, {1999, 2000},
                 {10, 500000}, {100000, 500000}, {10, 100}}
  local worst, worstat = 0, ''
  local i, j
  for i = 1, table.getn(fftsa.sample_counts) do
    for j = 1, table.getn(spans) do
      display.setvalue(fftsa.opt_rng, 3)
      display.setvalue(fftsa.opt_flo, spans[j][1])
      display.setvalue(fftsa.opt_fhi, spans[j][2])
      display.setvalue(fftsa.opt_n, i)
      if not fftsa.options_apply() then return false, fftsa.lasterr end
      fftsa.frame()
      local n = fftsa.sg_buf.n
      if n > worst then
        worst = n
        worstat = string.format('N=%d span %g-%g', fftsa.sample_counts[i],
                                spans[j][1], spans[j][2])
      end
      if n > fftsa.sg_maxpts then
        return false, string.format('%s wrote %d > budget %d', worstat, n,
                                    fftsa.sg_maxpts)
      end
      -- The plotted area is 680 px, measured off a capture, so the budget is the column
      -- count and 680 -- one point per pixel -- is the top of the range worth trying.
      if n > 680 then
        return false, string.format('%s wrote %d > one point per pixel', worstat, n)
      end
      if fftsa.sg_nwrote ~= n then
        return false, string.format('%s counted %d but buffer holds %d', worstat,
                                    fftsa.sg_nwrote, n)
      end
    end
  end
  display.setvalue(fftsa.opt_flo, 10)
  display.setvalue(fftsa.opt_fhi, 50000)
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  return worst <= fftsa.sg_maxpts and worst <= 680,
         string.format('worst %d of budget %d at %s, over %d configurations', worst,
                       fftsa.sg_maxpts, worstat,
                       table.getn(fftsa.sample_counts) * table.getn(spans))
end)())

-- The budget must also hold if the column arithmetic is wrong, so it is enforced by a
-- counter rather than inferred: raise ncol past the budget and the budget still wins.
-- sg_ncol is settable while the app runs, so a value past capacity has to be CLAMPED,
-- not merely survived. The frame completing is the assertion that matters: writing one
-- point past a FILL_ONCE buffer is event 4915, a modal dialog, and a dialog per frame is
-- as impossible to exit as one per point. The buffer's n cannot see it: clamped or
-- overrun, n ends at capacity either way.
check('a column count past capacity is clamped, not refused', (function()
  local keep = fftsa.sg_ncol
  fftsa.sg_ncol = 4096
  display.setvalue(fftsa.opt_n, 6)
  fftsa.options_apply()
  fftsa.errrun, fftsa.errcount = 0, 0
  fftsa.frame()
  local failed, err = fftsa.errrun, fftsa.lasterr
  local wrote = fftsa.sg_nwrote
  local n = fftsa.sg_buf.n
  -- Read before the restore, so the budget describes the frame that actually ran.
  local budget = fftsa.sg_capacity()
  local room = fftsa.sg_points_max()
  fftsa.sg_ncol = keep
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  fftsa.errrun, fftsa.errcount = 0, 0
  return failed == 0 and wrote == room and n <= budget,
         string.format('ncol=4096 wrote %s points, n=%d, budget %d, room %d, errrun %d (%s)',
                       tostring(wrote), n, budget, room, failed, tostring(err))
end)())

-- Repeated refills rewrite the SAME buffer, with the trace never detached and never
-- re-added. Over three frames: one frame cannot tell a binding that holds from one that
-- is re-added every other frame, which on the glass flickers the axes at half the rate.
check('repeated refills rewrite the same buffer, with no rebinding', (function()
  display.setvalue(fftsa.opt_rng, 3)
  display.setvalue(fftsa.opt_n, 1)
  if not fftsa.options_apply() then return false, fftsa.lasterr end
  fftsa.frame()
  local buf = fftsa.sg_buf
  local o = OBJ[fftsa.sg_graph]
  local adds, removes = (o.adds or 0), (o.removes or 0)
  refill()
  refill()
  return fftsa.sg_buf == buf
         and (o.adds or 0) == adds and (o.removes or 0) == removes
         and o.buffer == buf and buf.n == fftsa.sg_ncol,
         string.format('same buffer=%s, adds %d/%d, removes %d/%d, n %d of %d',
                       tostring(fftsa.sg_buf == buf), (o.adds or 0), adds,
                       (o.removes or 0), removes, buf.n, fftsa.sg_ncol)
end)())

check('a decimated refill writes no non-monotonic timestamp', (function()
  local i
  local worst = 0
  NONMONO = 0
  for i = 1, table.getn(fftsa.sample_counts) do
    display.setvalue(fftsa.opt_n, i)
    if not fftsa.options_apply() then return false, fftsa.lasterr end
    local before = NONMONO
    fftsa.frame()
    if NONMONO > before then
      return false, string.format('N=%d produced %d non-monotonic writes'
                                  .. ' (binhz %g, span %g-%g, cap %d)',
                                  fftsa.sample_counts[i],
                                  NONMONO - before, fftsa.binhz, fftsa.sg_flo_hz,
                                  fftsa.sg_fhi_hz, fftsa.sg_ncol)
    end
    if fftsa.sg_buf.n > worst then worst = fftsa.sg_buf.n end
  end
  local bad = NONMONO
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  NONMONO = 0
  return bad == 0, string.format('%d non-monotonic writes, worst refill %d points',
                                 bad, worst)
end)())

-- opt_nf is NOT the sample count; it was equal to it by coincidence at six fields.
check('sample_counts and sample_labels agree',
      table.getn(fftsa.sample_counts) == table.getn(fftsa.sample_labels),
      string.format('counts=%d labels=%d opt_nf=%d',
                    table.getn(fftsa.sample_counts),
                    table.getn(fftsa.sample_labels), fftsa.opt_nf))

-- An inverted span must be repaired: a stop below the start describes no bins,
-- and every frame then indexes past fft_pwr and dies on a nil comparison.
display.setvalue(fftsa.opt_flo, 8000)
display.setvalue(fftsa.opt_fhi, 5000)
fftsa.options_apply()
check('stop below start is repaired, not left inverted', fftsa.flo < fftsa.fhi,
      string.format('flo=%g fhi=%g', fftsa.flo, fftsa.fhi))
fftsa.errcount = 0
for _ = 1, 5 do fftsa.frame() end
check('frames still run after an inverted span', fftsa.errcount == 0,
      'errcount=' .. fftsa.errcount .. ' lasterr=' .. tostring(fftsa.lasterr))
-- Every value the fields can return, including ones the form cannot produce: each
-- pair must leave flo < fhi and a bin to plot. Ported from tools/test_algorithms.py,
-- which asserted it against a re-implementation that expected the start to reset to
-- 0, which flomin = 10 made impossible. fftsa.apply is replaced by its span half, so
-- the sweep costs no fft_init and the bin window still follows the repaired pair.
check('no field pair leaves an empty span or an empty bin window', (function()
  local V = {'nil', 0, -1, 1, 9, 10, 11, 1999, 2000, 2001, 8000, 49999, 50000,
             499000, 499999, 500000, 500001, 1e9, 1e300}
  local nv = table.getn(V)
  local function setf(h, v)
    if v == 'nil' then display.setvalue(h, nil) else display.setvalue(h, v) end
  end
  local realapply = fftsa.apply
  fftsa.apply = function() fftsa.sg_set_xrange(fftsa.flo, fftsa.fhi) end
  local bad, least, leastat, n = nil, 1e9, '', 0
  local a, b
  for _, st in ipairs({{10, 50000}, {8000, 16000}, {499000, 500000}}) do
    for a = 1, nv do
      for b = 1, nv do
        fftsa.flo, fftsa.fhi = st[1], st[2]
        setf(fftsa.opt_flo, V[a])
        setf(fftsa.opt_fhi, V[b])
        fftsa.options_apply()
        local k0, k1 = fftsa.sg_window_bins(fftsa.fft_m, fftsa.binhz)
        local pts = k1 - k0 + 1
        n = n + 1
        if not (fftsa.flo < fftsa.fhi) then
          bad = string.format('%s/%s from %g..%g gave %g..%g', tostring(V[a]),
                              tostring(V[b]), st[1], st[2], fftsa.flo, fftsa.fhi)
        end
        if pts < least then
          least = pts
          leastat = string.format('%g..%g', fftsa.flo, fftsa.fhi)
        end
      end
    end
  end
  fftsa.apply = realapply
  setf(fftsa.opt_flo, 10)
  setf(fftsa.opt_fhi, 50000)
  fftsa.options_apply()
  return bad == nil and least >= 1,
         string.format('%d pairs, worst %d plotted point(s) at %s%s', n, least,
                       leastat, bad and (' -- ' .. bad) or '')
end)())

-- The pool-exhaustion path is the one show_error exists for, and the one that can blank
-- the panel: display.create returns nil, every child goes to a nil parent and
-- changescreen(nil) raises inside the pcall.
print('\nstartup failure (real code)')
check('show_error survives an exhausted pool and does not blank the panel',
      (function()
  local real = display.create
  display.create = function() return nil end
  local ok, err = pcall(function() fftsa.show_error('synthetic failure') end)
  display.create = real
  return ok and fftsa.errscr == nil and display.active == display.SCREEN_HOME,
         string.format('raised=%s errscr=%s active=%s', tostring(not ok),
                       tostring(fftsa.errscr), tostring(display.active))
end)())
-- THE OPERATOR MUST NOT HAVE TO PRESS ANYTHING. A DMM7510 halted and the report that came
-- back was a flat trace and a status line cut off at "...has no interpreted f" -- the cause
-- was in fftsa.nl_lasterr, and the About pages that carry it had to be opened by someone who
-- knew they were there. The only channel is a photograph of whatever is on the glass, so a
-- halt puts the paged diagnostic up by itself.
print('\na halt reports itself (real code)')
check('a halted frame puts the error screen on the glass, carrying the cause', (function()
  local keep = {scr = display.active, halted = fftsa.halted, nlerr = fftsa.nl_lasterr,
                err = fftsa.lasterr, init = fftsa.fft_init, spec = dsp.spectrum}
  fftsa.halted, fftsa.nl_lasterr = false, 'call_dsp rc=-5 ECAPTURE'
  -- The archive's own case: no interpreted transform to fall back to, so a demotion is the
  -- end of the line. Both terms, because spectrum_interp tests both.
  fftsa.fft_init, dsp.spectrum = nil, nil
  local got = fftsa.spectrum_interp(fftsa.cap, fftsa.sg_buf)
  local scr, halted = display.active, fftsa.halted
  local hit, rows = false, 0
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == fftsa.errscr and o.type == display.OBJ_TEXT
       and o.text ~= nil then
      rows = rows + 1
      if string.find(o.text, 'ECAPTURE', 1, true) ~= nil then hit = true end
    end
  end
  fftsa.fft_init, dsp.spectrum = keep.init, keep.spec
  fftsa.halted, fftsa.nl_lasterr, fftsa.lasterr = keep.halted, keep.nlerr, keep.err
  display.changescreen(keep.scr)
  return got == nil and halted and scr == fftsa.errscr and hit,
         string.format('halted=%s on=%s (errscr=%s) %d rows, cause on the page: %s',
                       tostring(halted), tostring(scr), tostring(fftsa.errscr), rows,
                       tostring(hit))
end)())
-- And the halt does NOT reach for the home screen, whatever happens to the pool. The home
-- screen is a live measurement: switching a running app to it hands the digitizer back to the
-- front panel, so a halt that fell back to it would replace a report with a reading.
check('a halt whose error screen cannot be built stays off the home screen', (function()
  local keep = {scr = display.active, halted = fftsa.halted, create = display.create}
  -- Started from a known screen of the app's, because the case before this one deliberately
  -- leaves the panel on HOME -- and "it is still on HOME" would then pass whatever halt did.
  display.changescreen(fftsa.sg_scr)
  fftsa.halted = false
  display.create = function() return nil end
  local ok = pcall(fftsa.halt, 'synthetic halt')
  local scr = display.active
  display.create = keep.create
  fftsa.halted = keep.halted
  display.changescreen(keep.scr)
  return ok and scr == fftsa.sg_scr,
         string.format('raised=%s active=%s wanted the spectrum screen %s (home is %s)',
                       tostring(not ok), tostring(scr), tostring(fftsa.sg_scr),
                       tostring(display.SCREEN_HOME))
end)())
check('and with a working pool it builds a screen and shows it', (function()
  local h = fftsa.show_error('synthetic failure, readable')
  local on = (display.active == h)
  local txt = false
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h and o.type == display.OBJ_TEXT
       and o.text ~= nil and string.find(o.text, 'readable', 1, true) ~= nil then
      txt = true
    end
  end
  return h ~= nil and on and txt, 'screen ' .. tostring(h) .. ', message shown: '
         .. tostring(txt)
end)())
-- The native-path state on the About pages is the only report a WORKING instrument can send
-- back, and the channel is a screen grab. Three things have to hold: it is reachable by
-- paging, it starts at the top of a page so one grab is the whole of it, and a second launch
-- does not add a second copy -- fftsa.start() runs again per launch while the load-time
-- licence table does not.
print('\nthe native state on the About pages (real code)')
check('the About pages carry the native state, on a page of their own', (function()
  -- A diagnostic the size of a real one, so the padding and the wrap are both exercised:
  -- this suite loads no nl module, and a two-line state would pass a layout that a ten-line
  -- one breaks.
  local keep = fftsa.nl
  fftsa.nl = {diag = function()
    return 'model=STUB fw=9.9 ' .. string.rep('k=0123456789ABCDEF ', 40) .. 'ENDOFSTATE'
  end}
  fftsa.about_add_diag()
  fftsa.nl = keep
  local at = fftsa.about_diag_at
  if at == nil then return false, 'about_diag_at was never set' end
  -- The padded start is where the state really begins, which is the next page boundary.
  local first = at
  while fftsa.about_text[first] == '' do first = first + 1 end
  local body, i = '', nil
  for i = first, table.getn(fftsa.about_text) do
    body = body .. tostring(fftsa.about_text[i])
    if string.len(fftsa.about_text[i]) > fftsa.about_cols then
      return false, 'row ' .. i .. ' is ' .. string.len(fftsa.about_text[i]) .. ' chars'
    end
  end
  local onpage = (math.mod(first - 1, fftsa.about_rows) == 0)
  local pages = fftsa.about_pages()
  local reach = fftsa.about_show_page(pages)
  local ok = onpage and reach
             and string.find(body, tostring(fftsa.VERSION), 1, true) ~= nil
             and string.find(body, 'DMM6500', 1, true) ~= nil
             and string.find(body, 'ENDOFSTATE', 1, true) ~= nil
  fftsa.about_add_diag()
  return ok, string.format('at=%d first=%d rows=%d pages=%d body=%d chars onpage=%s',
                           at, first, fftsa.about_rows, pages, string.len(body),
                           tostring(onpage))
end)())

check('a second launch does not append a second copy of it', (function()
  local n1 = table.getn(fftsa.about_text)
  fftsa.about_add_diag()
  fftsa.about_add_diag()
  local n2 = table.getn(fftsa.about_text)
  return n1 == n2, string.format('%d rows, then %d after two more appends', n1, n2)
end)())

check('and with no native module it says so rather than leaving the page blank', (function()
  local keep = fftsa.nl
  fftsa.nl = nil
  fftsa.about_add_diag()
  fftsa.nl = keep
  local body, i = '', nil
  for i = fftsa.about_diag_at, table.getn(fftsa.about_text) do
    body = body .. tostring(fftsa.about_text[i])
  end
  fftsa.about_add_diag()
  return string.find(body, 'no native path', 1, true) ~= nil, 'body=' .. body
end)())

-- The rows are laid out from constants against an undocumented font, and the 7510 is the one
-- instrument that cannot be looked at -- so the arithmetic is checked here. An OBJ_TEXT y is
-- not its baseline: the ink starts about 37 px below for a 17 px font, and a button's face is
-- 50 px below its y. Those two offsets are why a row block that looks clear of the button row
-- by its y figures can overlap it on the glass.
check('the error page rows clear the button face and the footer', (function()
  local INK = 37                        -- measured: ink top below the stated y
  local H = 17                          -- FONT_1 ink height
  local BTN = 50                        -- button face top below its stated y
  local lastink = fftsa.err_y0 + (fftsa.err_rows - 1) * fftsa.err_dy + INK + H
  local btntop = fftsa.opt_btn_y + BTN
  local footink = fftsa.err_foot_y + INK
  local firstink = fftsa.err_y0 + INK
  -- The footer shares the button's band vertically and clears it in x, so what matters is
  -- that it is below the rows and its ink still lands on a 480 px panel.
  return lastink <= btntop and footink > lastink and footink + H <= 480
         and fftsa.err_dy >= H and firstink > 100,
         string.format('rows ink %d..%d, button face from %d, footer ink %d..%d, pitch %d',
                       firstink, lastink, btntop, footink, footink + H, fftsa.err_dy)
end)())

-- THE WRAP MUST NOT LOSE A CHARACTER. The page carries a native-path diagnostic that an
-- operator on a model we cannot test on photographs and sends back, so a line break that
-- eats a byte or splits a hex address is a wrong address in the report -- indistinguishable
-- from a wrong address on the instrument.
check('err_wrap keeps every character and breaks only on spaces', (function()
  local msgs = {
    'short',
    'a b c d e f g h i j k l m n o p q r s t u v w x y z',
    string.rep('why=0123456789ABCDEF ', 40),
    string.rep('x', 400),                          -- one run, no space to break on
    'tail ' .. string.rep('y', 200) .. ' head',
    '',
  }
  local bad = nil
  local i
  for i = 1, table.getn(msgs) do
    local lines = fftsa.err_wrap(msgs[i], 86)
    local j, joined = nil, {}
    for j = 1, table.getn(lines) do
      if string.len(lines[j]) > 86 then
        bad = 'case ' .. i .. ' line ' .. j .. ' is ' .. string.len(lines[j]) .. ' chars'
      end
      joined[j] = lines[j]
    end
    -- Spaces are what a break consumes, so the comparison is on everything else.
    local flat = string.gsub(table.concat(joined, ' '), ' ', '')
    local want = string.gsub(msgs[i], ' ', '')
    if flat ~= want then
      bad = bad or ('case ' .. i .. ' lost or gained text: ' .. string.len(flat)
                    .. ' vs ' .. string.len(want))
    end
  end
  return bad == nil, bad or (table.getn(msgs) .. ' messages, nothing lost')
end)())

-- A diagnostic longer than one page used to be cut at 13 lines with nothing to say so. The
-- report that came back from a DMM7510 was exactly that: a wall of hex with the end missing.
check('a long report is paged rather than silently cut', (function()
  local long = 'LONGREPORT ' .. string.rep('k=0123456789ABCDEF ', 120) .. 'LASTTOKEN'
  local h = fftsa.show_error(long)
  local rows, more = 0, nil
  local _, o
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h then
      if o.type == display.OBJ_TEXT and o.y ~= nil and o.y >= fftsa.err_y0
         and o.y < fftsa.err_y0 + fftsa.err_rows * fftsa.err_dy then
        rows = rows + 1
      end
      if o.type == display.OBJ_BUTTON then more = o.label end
    end
  end
  local npages = math.floor((table.getn(fftsa.err_text) + fftsa.err_rows - 1)
                            / fftsa.err_rows)
  -- The button has to reach the end: pressing it npages-1 times must land on the last page
  -- with the last token on the glass, and once more must wrap to the first rather than show
  -- a blank one.
  local i
  for i = 1, npages - 1 do fftsa.err_more() end
  local last = (fftsa.err_page == npages)
  local shown = false
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h and o.type == display.OBJ_TEXT and o.text ~= nil
       and string.find(o.text, 'LASTTOKEN', 1, true) ~= nil then shown = true end
  end
  fftsa.err_more()
  return rows == fftsa.err_rows and more == 'More' and npages > 1 and last and shown
         and fftsa.err_page == 1,
         string.format('rows=%d btn=%s pages=%d landed=%s lasttoken=%s wrapped=%s',
                       rows, tostring(more), npages, tostring(last), tostring(shown),
                       tostring(fftsa.err_page))
end)())

-- The build has to be on the page. A report that does not name its build cannot be matched
-- to a fix, and every 7510 report so far has had to be placed by hand instead.
check('the error page names the build', (function()
  local h = fftsa.show_error('synthetic failure')
  local seen = false
  local _, o
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h and o.type == display.OBJ_TEXT and o.text ~= nil
       and string.find(o.text, tostring(fftsa.VERSION), 1, true) ~= nil then seen = true end
  end
  return seen and fftsa.VERSION ~= nil, 'version=' .. tostring(fftsa.VERSION)
         .. ' on the page: ' .. tostring(seen)
end)())

-- The report comes back as a grab of whatever was on the glass, so an operator who is not
-- told there are more pages sends one of three. The hint has to appear only when there is
-- something to page to, or it is an instruction that does nothing.
check('a multi-page report tells the operator to grab every page', (function()
  local long = 'LONGREPORT ' .. string.rep('k=0123456789ABCDEF ', 120) .. 'LASTTOKEN'
  local h = fftsa.show_error(long)
  local foot = nil
  local _, o
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h and o.type == display.OBJ_TEXT and o.text ~= nil
       and string.find(o.text, 'End App', 1, true) ~= nil then foot = o.text end
  end
  local many = foot ~= nil and string.find(foot, 'every page', 1, true) ~= nil
  h = fftsa.show_error('short one')
  local short = nil
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h and o.type == display.OBJ_TEXT and o.text ~= nil
       and string.find(o.text, 'End App', 1, true) ~= nil then short = o.text end
  end
  return many and short ~= nil and string.find(short, 'every page', 1, true) == nil,
         'long=' .. tostring(foot) .. ' | short=' .. tostring(short)
end)())

-- The three facts that place a report: the app build, the model and the firmware. They are on
-- the headline rather than only inside the native diagnostic, because startup can fail where
-- that diagnostic is never built.
check('the headline carries the build, the model and the firmware', (function()
  local keep = localnode
  localnode = {model = 'DMM7510', version = '1.7.16a'}
  local h = fftsa.show_error('synthetic failure')
  localnode = keep
  local head = nil
  local _, o
  for _, o in pairs(OBJ) do
    if o.alive and o.parent == h and o.type == display.OBJ_TEXT
       and o.font == display.FONT_MEDIUM then head = o.text end
  end
  return head ~= nil
         and string.find(head, tostring(fftsa.VERSION), 1, true) ~= nil
         and string.find(head, 'DMM7510', 1, true) ~= nil
         and string.find(head, '1.7.16a', 1, true) ~= nil,
         'headline=' .. tostring(head)
end)())

-- And an instrument that will not answer either attribute still gets a page: the report is
-- the point, and a nil reaching string concatenation would raise inside the pcall and blank
-- the panel instead.
check('a silent instrument still gets a page, with the gaps named', (function()
  local keep = localnode
  localnode = nil
  local ok, h = pcall(fftsa.show_error, 'synthetic failure')
  localnode = keep
  local head = nil
  if ok and h ~= nil then
    local _, o
    for _, o in pairs(OBJ) do
      if o.alive and o.parent == h and o.type == display.OBJ_TEXT
         and o.font == display.FONT_MEDIUM then head = o.text end
    end
  end
  return ok and head ~= nil and string.find(head, '?model', 1, true) ~= nil
         and string.find(head, '?fw', 1, true) ~= nil,
         'raised=' .. tostring(not ok) .. ' headline=' .. tostring(head)
end)())

check('and stop() reclaims it', (function()
  fftsa.stop()
  return fftsa.errscr == nil and live() == 0, 'live=' .. live()
end)())
fftsa.start()

-- teardown must leave nothing behind
print('\nteardown (real code)')
fftsa.stop()
check('stop() deletes every display object', live() == 0, 'live=' .. live())
-- An exit releases the TRACE buffers and clears every global naming one, because a trace
-- buffer left alive is adopted by the front panel as its current buffer -- the home screen
-- then shows a spectrum level in dB as though it were a measurement. The handover to a next
-- launch belongs to the rebuild path only.
--
-- THE CAPTURE BUFFER IS THE ONE EXCEPTION and it is deliberate: deleting it moves its
-- storage, and nl.describe()'s sweep for a moved capture buffer comes back empty on a second
-- launch, which halts the app. It is kept for the power cycle, so exactly one buffer stands
-- above the baseline and the globals are still clear.
check('stop() frees the trace buffers and keeps only the capture buffer',
      livebufs() == base_bufs + 1 and fftsa.cap ~= nil
      and FFTSA_TRACE == nil and FFTSA_MARK == nil
      and FFTSA_OLDTRACE == nil and FFTSA_OLDMARK == nil,
      'buffers=' .. livebufs() .. ' vs baseline ' .. base_bufs .. ' cap='
      .. tostring(fftsa.cap ~= nil)
      .. ' globals=' .. tostring(FFTSA_TRACE) .. '/' .. tostring(FFTSA_OLDTRACE))
check('stop() nils every handle', fftsa.sg_scr == nil and fftsa.sg_graph == nil
      and fftsa.optscr == nil and fftsa.opt_flo == nil and fftsa.opt_fhi == nil
      and fftsa.opt_rng == nil and fftsa.opt_info == nil and fftsa.optbtn == nil
      and fftsa.optimg == nil and fftsa.lockbtn == nil and fftsa.lockimg_c == nil
      and fftsa.lockimg_o == nil
      and fftsa.opt_n == nil
      and fftsa.timer == nil and fftsa.sg_buf == nil
      and fftsa.aboutscr == nil and fftsa.about_lines == nil)
check('stop() twice is harmless', pcall(function() fftsa.stop() end))
-- The capture buffer has to be the SAME OBJECT across launches, because its storage address
-- is what nl.describe() caches against it. A replacement moves the storage, the sweep for
-- the moved buffer comes back empty on a second launch -- measured with nl._stor_elem0 nil
-- on a re-attached install -- and the app halts with the graph already drawn.
--
-- Three launches, not two, because the count has to be shown not to grow: the first attempt
-- at keeping buffers across launches leaked a pair per launch and reached 21.
check('relaunching reuses the capture buffer rather than replacing it', (function()
  fftsa.start()
  local first, n1 = fftsa.cap, livebufs()
  if first == nil then return false, 'no capture buffer after the first launch' end
  fftsa.stop()
  fftsa.start()
  local second, n2 = fftsa.cap, livebufs()
  fftsa.stop()
  fftsa.start()
  local third, n3 = fftsa.cap, livebufs()
  local alive = first.alive
  fftsa.stop()
  return second == first and third == first and alive == true
         and n2 == n1 and n3 == n1,
         string.format('same=%s/%s alive=%s buffers %d/%d/%d', tostring(second == first),
                       tostring(third == first), tostring(alive), n1, n2, n3)
end)())
-- The pending re-plan goes with the app, in BOTH directions. Two stops under one frame reach
-- the teardown from the second call, which clears stop_pending -- and frame() would then find
-- the flag set with nothing to retune into, where apply() makes a capture buffer nothing owns
-- and strands it. start() clears it for the other reason: a gesture from the previous launch.
check('a teardown clears a pending re-plan, and so does a launch', (function()
  fftsa.retune_pending = true
  fftsa.stop()
  local afterstop = fftsa.retune_pending
  fftsa.retune_pending = true
  local started = fftsa.start()
  local afterstart = fftsa.retune_pending
  return afterstop == false and started == true and afterstart == false,
         string.format('after stop=%s, started=%s, after start=%s', tostring(afterstop),
                       tostring(started), tostring(afterstart))
end)())
check('cleanup() is safe with nothing built', pcall(function() fftsa.cleanup() end))

-- ---------- the deployed launch model: opening the App re-runs the script ----------
-- This is the path a user takes, and it is not the same as calling start() twice:
-- the whole script body runs again first. If the handle declarations reset the
-- fields, the previous launch's objects become unreachable and survive until a
-- power cycle, so this reloads the real module bodies to check they do not.
print('\ninstalled-App relaunch (real code)')
fftsa.flo, fftsa.fhi, fftsa.range = 0, 50000, 10
fftsa.start()
local live_one, bufs_one = live(), livebufs()
check('first launch is live', live_one > 0 and live('timer') == 3,
      'live=' .. live_one .. ' timers=' .. live('timer'))
-- Leave by HOME / another App: EVENT_ENDAPP never fires, nothing is torn down.
for _, m in ipairs({'tsp/fft_core.tsp', 'tsp/fft_interp.tsp', 'tsp/spectrum_ui.tsp',
                    'tsp/spectrum_graph.tsp', 'tsp/dsp_lua.tsp',
                    'tsp/spectrum_app.tsp'}) do
  loadfile(m)()
end
check('a script reload keeps the live handles reachable',
      fftsa.sg_scr ~= nil and fftsa.timer ~= nil and fftsa.cap ~= nil)
fftsa.start()
check('relaunching leaks NO display objects', live() == live_one,
      'live=' .. live() .. ' vs ' .. live_one)
check('relaunching leaks NO buffers', livebufs() == bufs_one,
      'buffers=' .. livebufs() .. ' vs ' .. bufs_one)
check('exactly three timers after a relaunch', live('timer') == 3, 'timers=' .. live('timer'))

-- A REFUSED DELETE IS NOT A RAISE. The firmware posts an event and returns, and the
-- buffer stays ALIVE -- which is what put 61 live buffers on the instrument when a bound
-- buffer was remade without detaching it first, and drew two overlaid traces on the
-- glass. So the thing worth asserting is not that the app catches something, it is that
-- a delete is refused while bound and succeeds once detached.
-- An exhausted display object pool is a RETURN, not a raise: display.create answers nil
-- and posts one event. Before, the app raised on it and start()'s boundary reported the
-- message; now sg_build answers nil and a reason, which start() has to read. A return
-- nobody reads is worse than a raise, and nothing else in this suite exercises the path,
-- so this is the check that the reason still reaches the operator.
check('an exhausted object pool fails the start with a reason, and cleans up', (function()
  local objects0, buffers0 = live(), livebufs()
  fftsa.stop()
  fftsa.sg_destroy()
  fftsa.destroy_options()
  local realcreate = display.create
  -- Refuse only the spectrum screen, which is what sg_build tests for.
  display.create = function(parent, kind, ...)
    if kind == display.OBJ_SCREEN and arg[1] == 'FFT SPECTRUM ANALYSER' then return nil end
    return realcreate(parent, kind, unpack(arg))
  end
  local started = fftsa.start()
  display.create = realcreate
  local said = string.find(tostring(fftsa.lasterr), 'OBJPOOL', 1, true) ~= nil
  local cleaned = live('timer') == 0
  local ok = fftsa.start()                       -- and it recovers afterwards
  return started == false and said and cleaned and ok,
         string.format('started=%s reason=%s timers-after-fail=%s recovered=%s',
                       tostring(started), tostring(fftsa.lasterr), tostring(cleaned),
                       tostring(ok))
end)())

check('a buffer bound to a graph is not deleted, and goes once detached', (function()
  local before = REFUSED_BUF_DELETES
  -- At the firmware's floor, not under it: a capacity below BUF_MIN is refused and
  -- answers nil, which is a raise here rather than the refusal this check is about.
  local b = buffer.make(BUF_MIN, buffer.STYLE_WRITABLE_FULL)
  local g = display.create(fftsa.loadscr, display.OBJ_GRAPH, 0, 0, 120, 100)
  fftsa.sg_write_point(b, -20, 1, 1)
  display.graph.add(g, b, display.ELEMENT_DATA, b, display.ELEMENT_EXTRA)
  fftsa.del_buf(b)
  local alive_while_bound = b.alive
  local counted = REFUSED_BUF_DELETES == before + 1
  display.graph.removeall(g)
  fftsa.del_buf(b)
  local freed = not b.alive
  display.delete(g)
  return alive_while_bound and counted and freed,
         string.format('alive while bound=%s, refusals %d->%d, freed after detach=%s',
                       tostring(alive_while_bound), before, REFUSED_BUF_DELETES,
                       tostring(freed))
end)())

-- End App pressed while the OPTIONS form is on screen must still tear down.
fftsa.options()
local ev = display.events[fftsa.optscr]
-- Substring, not equality: the command is a STRING the firmware evaluates
-- later, possibly after this app's table is gone, so it is wrapped in a nil
-- guard. What matters is that cleanup is what gets called.
check('End App is hooked on the options screen too',
      ev ~= nil and ev['endapp'] ~= nil
      and string.find(ev['endapp'], 'fftsa.cleanup()', 1, true) ~= nil,
      tostring(ev and ev['endapp']))
if ev ~= nil and ev['endapp'] ~= nil then
  loadstring(ev['endapp'])()
end
-- End App tears everything down, and must: the firmware reclaims the app's display
-- objects between launches, so a handle carried across one answers 1703 and raises a
-- modal dialog over a half-built app. Parking the screen set for reuse is refused for
-- exactly that reason.
check('End App from the options screen frees every object', live() == 0, 'live=' .. live())
check('End App from the options screen frees every buffer but the capture one',
      livebufs() == base_bufs + 1 and fftsa.cap ~= nil
      and FFTSA_TRACE == nil and FFTSA_MARK == nil,
      'buffers=' .. livebufs() .. ' vs baseline ' .. base_bufs)

-- THE ORDER THE TRACE BUFFERS ARE ALLOCATED IN, which is the fix for the second launch
-- drawing a static picture with its dB axis relabelled in volts. A buffer freed before its
-- replacement exists comes back carrying the freed one's identity, and the dead launch's
-- trace subscription with it. So the new pair must exist before the old pair is deleted.
--
-- Nothing offline reuses a buffer's identity, so what is asserted is the ORDER rather than
-- the consequence: at the moment each old buffer is deleted, its replacement is already
-- allocated and already in fftsa. A mock cannot show the fault, but it can show the order
-- that avoids it.
check('the new trace buffers exist before the old ones are deleted', (function()
  -- Started first, so the branch under test is reached from a known state whatever the
  -- cases above left behind. A stopped app has no old pair to delete and the case would
  -- pass having watched nothing.
  fftsa.start()
  fftsa.frame()
  local oldbuf, oldmk = fftsa.sg_buf, fftsa.sg_mk
  if oldbuf == nil or oldmk == nil then return false, 'no live pair to replace' end
  local realdel, realmake = buffer.delete, buffer.make
  local nmade, bad, seen = 0, 0, 0
  buffer.make = function(cap, style)
    nmade = nmade + 1
    return realmake(cap, style)
  end
  buffer.delete = function(b)
    if b == oldbuf or b == oldmk then
      seen = seen + 1
      -- The two things that must hold at this instant: the replacements exist, and the
      -- live handles already point at them rather than at what is going away.
      if nmade < 2 or fftsa.sg_buf == b or fftsa.sg_mk == b then bad = bad + 1 end
    end
    return realdel(b)
  end
  -- A capacity change is the only way to reach the allocating branch.
  fftsa.sg_make_buffer(fftsa.sg_nbins, fftsa.sg_maxpts - 1)
  buffer.delete, buffer.make = realdel, realmake
  -- Put it back and leave the app as the cases below expect it.
  fftsa.sg_make_buffer(fftsa.sg_nbins, fftsa.sg_maxpts)
  fftsa.sg_bind()
  fftsa.frame_body()
  return seen == 2 and bad == 0,
         string.format('%d of the old pair deleted, %d of them too early, %d makes first',
                       seen, bad, nmade)
end)())

-- And the pair handed on is released once the next launch has its own, so launches do not
-- accumulate buffers. Two whole cycles, because one would pass with a leak of one.
-- Stability from one launch to the next is the property, not a particular total: a count
-- compared against the state before the first stop also counts whatever that state was
-- missing. Three cycles, so a leak of one per launch cannot hide in the first.
check('launches do not accumulate buffers, and the handed-on pair is released', (function()
  fftsa.stop()
  local parked = livebufs()
  -- An exit releases, so nothing is parked: the handover is the rebuild path's, and
  -- "the new pair exists before the old is deleted" covers it.
  local handed = FFTSA_OLDTRACE == nil and FFTSA_OLDMARK == nil
  fftsa.start()
  local a1, o1 = livebufs(), FFTSA_OLDTRACE
  fftsa.stop()
  fftsa.start()
  local a2 = livebufs()
  fftsa.stop()
  fftsa.start()
  local a3 = livebufs()
  fftsa.frame()
  return handed and a1 == a2 and a2 == a3 and o1 == nil and FFTSA_OLDTRACE == nil,
         string.format('parked=%d then %d/%d/%d, released=%s',
                       parked, a1, a2, a3, tostring(o1 == nil))
end)())

-- No second allocation inside one launch. Replacing the trace buffers on a live graph freezes
-- the trace at exactly the frame it happens, measured on four consecutive launches, so there
-- is no recovery path of that shape. The naming in sg_mk_trace() is what makes a relaunch draw.
--
-- What this asserts is the absence -- no retrace entry point, and a launch that runs frames
-- without ever allocating a trace buffer after the first one. An absence is worth a case
-- here because the removed code was reachable only from the frame path, where nothing else
-- would notice it coming back.
check('a launch allocates its trace buffers once and never again', (function()
  if fftsa.sg_retrace ~= nil then return false, 'sg_retrace is back' end
  if fftsa.fix_arm ~= nil or fftsa.fix_step ~= nil then
    return false, 'the staged recovery is back'
  end
  fftsa.start()
  local realmake, makes = buffer.make, 0
  buffer.make = function(cap, style)
    makes = makes + 1
    return realmake(cap, style)
  end
  local trace, mk, graph = fftsa.sg_buf, fftsa.sg_mk, fftsa.sg_graph
  local i
  for i = 1, 40 do fftsa.frame() end
  buffer.make = realmake
  return makes == 0 and fftsa.sg_buf == trace and fftsa.sg_mk == mk
         and fftsa.sg_graph == graph and OBJ[graph].buffer == trace
         and FFTSA_TRACE == trace and trace.n > 0 and fftsa.errrun == 0,
         string.format('makes=%d over 40 frames, same=%s bound=%s n=%s errrun=%s',
                       makes, tostring(fftsa.sg_buf == trace),
                       tostring(OBJ[graph].buffer == trace), tostring(trace.n),
                       tostring(fftsa.errrun))
end)())

-- A COLD INSTRUMENT POSTS NOTHING. fftsa.start() opens with fftsa.stop(), so the exit
-- teardown runs on the way INTO the first launch of a power cycle -- before hw_config has
-- set a digitize function, with the instrument sitting on measure DC voltage where it was
-- left by the power cycle. 8.5 wrote dmm.digitize.count and read the digitizer there, which
-- posted 2800 and then 2801 as modal dialogs over the operator's panel.
--
-- pcall is no defence, so this cannot be asserted by catching anything: the mock posts into
-- DMM_EVENTS the way the panel collects events, and the case reads that.
check('a first launch on a cold instrument posts no events from the teardown', (function()
  fftsa.stop()
  -- A power cycle: no buffers of ours anywhere, and the panel on a measure function.
  FFTSA_TRACE, FFTSA_MARK, FFTSA_OLDTRACE, FFTSA_OLDMARK = nil, nil, nil, nil
  fftsa.cap, fftsa.cap_cap = nil, nil
  dmm.measure.func = dmm.FUNC_DC_VOLTAGE
  local idle = dmm.digitize.func
  DMM_EVENTS = {}
  fftsa.stop()
  local posted, skipped = table.getn(DMM_EVENTS), fftsa.sg_defbuf_ok
  local codes = {}
  local i
  for i = 1, posted do codes[i] = tostring(DMM_EVENTS[i].code) end
  -- And the launch that follows configures the digitizer and comes up clean.
  local started = fftsa.start()
  fftsa.frame()
  local after = table.getn(DMM_EVENTS)
  return posted == 0 and skipped == nil and idle == dmm.FUNC_NONE
         and started == true and after == 0 and fftsa.errrun == 0,
         string.format('teardown posted %d [%s], defbuf_ok=%s, idle=%s, start=%s, then %d',
                       posted, table.concat(codes, ','), tostring(skipped),
                       tostring(idle), tostring(started), after)
end)())

-- And the exit the operator actually asked for still works where the digitizer IS live:
-- defbuffer1 ends up holding a reading, so it is the panel's current buffer, and no event
-- is posted getting there.
check('an exit with the digitizer live makes defbuffer1 current and posts nothing',
      (function()
  fftsa.start()
  fftsa.frame()
  defbuffer1.clear()
  DMM_EVENTS = {}
  local func0 = dmm.digitize.func
  fftsa.stop()
  local posted = table.getn(DMM_EVENTS)
  local ok = posted == 0 and fftsa.sg_defbuf_ok == true and defbuffer1.n == 1
             and defbuffer1.alive and FFTSA_TRACE == nil and FFTSA_MARK == nil
             and func0 == dmm.FUNC_DIGITIZE_VOLTAGE
  local why = string.format('posted=%d defbuf_ok=%s defbuffer1.n=%s func=%s',
                            posted, tostring(fftsa.sg_defbuf_ok),
                            tostring(defbuffer1.n), tostring(func0))
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- The OTHER branch, which the panel can reach: the operator moves the instrument to a
-- measure function while the app is up, then ends the app. The digitize side then reads
-- FUNC_NONE, so the teardown has to read the measure side -- writing dmm.digitize.count
-- here is the 2800 over again. Exercised because an unexercised branch in a teardown is one
-- nobody sees until it is on the glass.
check('an exit after the panel moved to a measure function uses the measure side',
      (function()
  fftsa.start()
  fftsa.frame()
  defbuffer1.clear()
  DMM_EVENTS = {}
  dmm.measure.func = dmm.FUNC_DC_VOLTAGE      -- which sets the digitize side to None
  local digidle = dmm.digitize.func
  local reads = 0
  local realm = dmm.measure.read
  dmm.measure.read = function(b)
    if b == defbuffer1 then reads = reads + 1 end
    return realm(b)
  end
  fftsa.stop()
  dmm.measure.read = realm
  local posted = table.getn(DMM_EVENTS)
  local ok = digidle == dmm.FUNC_NONE and posted == 0 and reads == 1
             and fftsa.sg_defbuf_ok == true and defbuffer1.n == 1
             and FFTSA_TRACE == nil and FFTSA_MARK == nil
  local why = string.format('digitize=%s posted=%d measure reads=%d defbuf_ok=%s n=%s',
                            tostring(digidle), posted, reads,
                            tostring(fftsa.sg_defbuf_ok), tostring(defbuffer1.n))
  dmm.digitize.func = dmm.FUNC_DIGITIZE_VOLTAGE
  fftsa.start()
  fftsa.frame()
  return ok, why
end)())

-- ---------------------------------------------------------------------------
-- A front-panel function change is an exit, including if it happens during a capture
-- or while a form has the frame timer paused. Exercise the timer callback(s) and a
-- queued Apply, not just the cleanup that End App already covered above.
do
  local cases = {
    {name = 'DC voltage before capture'},
    {name = 'DC voltage during capture', during = true},
    {name = 'digitize current before capture', current = true},
    {name = 'DC voltage on Options', options = true},
    {name = 'DC voltage before Options Apply', options = true, apply = true},
    {name = 'DC voltage on About', options = true, about = true},
  }
  for _, case in ipairs(cases) do
    assert(fftsa.start())
    if case.options then assert(fftsa.options()) end
    if case.about then assert(fftsa.about()) end
    local digread = dmm.digitize.read
    local captures, active = 0, display.active
    dmm.digitize.read = function(b)
      if b == fftsa.cap then
        captures = captures + 1
        if case.during then
          dmm.measure.func = dmm.FUNC_DC_VOLTAGE
          b.startindex = 0
          return nil
        end
      end
      return digread(b)
    end
    DMM_EVENTS = {}
    if case.current then
      dmm.digitize.func = dmm.FUNC_DIGITIZE_CURRENT
      dmm.digitize.count = 8
    elseif not case.during then
      dmm.measure.func = dmm.FUNC_DC_VOLTAGE
    end
    fftsa.retune_pending = true  -- a queued gesture must not re-select digitize voltage
    if case.apply then
      fftsa.options_apply()
    else
      for h, obj in pairs(OBJ) do
        if obj.alive and obj.type == display.OBJ_TIMER and obj.parent == active then
          assert(loadstring(display.events[h][display.EVENT_PRESS]))()
          break
        end
      end
    end
    dmm.digitize.read = digread
    local selected
    if case.current then
      selected = dmm.digitize.func == dmm.FUNC_DIGITIZE_CURRENT and dmm.digitize.count == 8
    else
      selected = dmm.measure.func == dmm.FUNC_DC_VOLTAGE and dmm.digitize.func == dmm.FUNC_NONE
    end
    check('selecting ' .. case.name .. ' returns Home and preserves the selection',
          selected and captures == (case.during and 1 or 0) and table.getn(DMM_EVENTS) == 0
          and display.active == display.SCREEN_HOME and live('timer') == 0
          and fftsa.sg_scr == nil and fftsa.optscr == nil and fftsa.aboutscr == nil
          and fftsa.errscr == nil and not fftsa.busy and not fftsa.retune_pending
          and FFTSA_TRACE == nil and FFTSA_MARK == nil,
          string.format('selected=%s captures=%d events=%d timers=%d', tostring(selected),
                        captures, table.getn(DMM_EVENTS), live('timer')))
  end
  assert(fftsa.start())
  fftsa.frame()
end

check('an empty native capture with startindex=0 skips DSP without falling back', (function()
  local read, nl, enable, cap, init = dmm.digitize.read, fftsa.nl, fftsa.nl_enable,
                                      fftsa.nl_cap, fftsa.fft_init
  local short, rotated, calls = fftsa.nl_shortreads or 0, fftsa.nl_rotated, 0
  dmm.digitize.read = function(b) b.startindex = 0 end
  fftsa.nl = { ready = true, n = fftsa.n, call_dsp = function() calls = calls + 1 end }
  fftsa.nl_enable, fftsa.nl_cap, fftsa.fft_init = true, {}, nil
  fftsa.frame()
  local ok = not fftsa.halted and display.active == fftsa.sg_scr and calls == 0
             and fftsa.nl_rotated == rotated and fftsa.nl_shortreads == short + 1
  dmm.digitize.read, fftsa.nl, fftsa.nl_enable, fftsa.nl_cap, fftsa.fft_init = read, nl, enable, cap, init
  assert(fftsa.start())
  return ok
end)())

-- ---------------------------------------------------------------------------
-- THE APP MUST COME UP FROM ANY INSTRUMENT STATE. An autoexec script runs before the app
-- does and can leave the DMM on any function, with a trigger model running, and with a user
-- buffer current -- so no path in start() or stop() may assume a state. This is the case
-- that says so: a matrix of hostile openings, each one driven all the way through a launch
-- and an exit, asserting the same three things every time.
--
--   nothing posted, start() returned true, and the exit left defbuffer1 holding a reading
--
-- A matrix rather than one case per state, because the defect this replaces -- 8.5 posting
-- 2800 and 2801 -- was invisible precisely because only ONE opening state produced it and
-- every case ran from the state the previous case happened to leave.
-- ---------------------------------------------------------------------------
check('the app launches and exits cleanly from any opening instrument state', (function()
  local OPENINGS = {
    {name = 'power cycle: measure DC voltage, digitizer idle',
     set = function() dmm.measure.func = dmm.FUNC_DC_VOLTAGE end},
    {name = 'autoexec left the digitizer live at a long count',
     set = function()
       dmm.digitize.func = dmm.FUNC_DIGITIZE_VOLTAGE
       dmm.digitize.count = 16384
     end},
    {name = 'autoexec left a measure function that is not DC voltage',
     set = function() dmm.measure.func = 'acv' end},
    {name = 'both sides idle',
     set = function()
       dmm.measure.func = dmm.FUNC_DC_VOLTAGE
       dmm.measure.func = dmm.FUNC_NONE
     end},
    {name = 'autoexec left a trigger model running',
     set = function()
       dmm.measure.func = dmm.FUNC_DC_VOLTAGE
       trigger.model.st = trigger.STATE_RUNNING
     end},
    {name = 'a previous launch died and left its buffers in the globals',
     set = function()
       dmm.digitize.func = dmm.FUNC_DIGITIZE_VOLTAGE
       FFTSA_OLDTRACE = buffer.make(680, buffer.STYLE_WRITABLE_FULL)
       FFTSA_OLDMARK = buffer.make(680, buffer.STYLE_WRITABLE_FULL)
     end},
    -- THE EXIT HAS AN OPENING STATE OF ITS OWN, and the panel can change it under a running
    -- app: a function key moves the instrument to a measure function, which sets the
    -- digitize side to None, and the teardown then has to read the other side. Without this
    -- the matrix only ever exits with the digitizer live, because apply() set it -- so a
    -- teardown hardcoded to the digitize branch passed the matrix and only the dedicated
    -- measure-side case caught it.
    {name = 'the panel moved to a measure function while the app ran',
     set = function() dmm.measure.func = dmm.FUNC_DC_VOLTAGE end,
     mid = function() dmm.measure.func = dmm.FUNC_DC_VOLTAGE end},
  }
  local bad, notes, i = 0, {}, nil
  for i = 1, table.getn(OPENINGS) do
    local o = OPENINGS[i]
    -- Get to a clean slate without asserting on it, then set the opening under test.
    fftsa.stop()
    FFTSA_TRACE, FFTSA_MARK, FFTSA_OLDTRACE, FFTSA_OLDMARK = nil, nil, nil, nil
    o.set()
    defbuffer1.clear()
    DMM_EVENTS = {}
    local aborts0 = TRIG_ABORTS
    local started = fftsa.start()
    fftsa.frame()
    local posted_up = table.getn(DMM_EVENTS)
    local drew = fftsa.sg_buf ~= nil and fftsa.sg_buf.n > 0
                 and OBJ[fftsa.sg_graph].buffer == fftsa.sg_buf
    if o.mid ~= nil then o.mid() end
    fftsa.stop()
    local posted = table.getn(DMM_EVENTS)
    -- A running model must have been aborted; the app takes the instrument, never adjusts it.
    local tookit = TRIG_ABORTS > aborts0 and trigger.model.state() == trigger.STATE_EMPTY
    local ok = started == true and posted == 0 and drew and tookit
               and defbuffer1.n == 1 and FFTSA_TRACE == nil and FFTSA_MARK == nil
    if not ok then
      bad = bad + 1
      notes[table.getn(notes) + 1] = string.format(
        '%s -> start=%s posted=%d/%d drew=%s abort=%s defbuffer1.n=%s',
        o.name, tostring(started), posted_up, posted, tostring(drew),
        tostring(tookit), tostring(defbuffer1.n))
    end
  end
  dmm.digitize.func = dmm.FUNC_DIGITIZE_VOLTAGE
  fftsa.start()
  fftsa.frame()
  return bad == 0, string.format('%d of %d openings failed%s%s',
                                 bad, table.getn(OPENINGS),
                                 bad > 0 and ': ' or '',
                                 table.concat(notes, ' | '))
end)())

-- The trace buffers are created into their globals. What this can assert is that they are
-- there; it CANNOT assert that creating into the global differs from aliasing it
-- afterwards, because in Lua those are the same operation and the difference, if there is
-- one, is the firmware's. The mutation that aliases late passes this case. Whether a name
-- is what the display task needs is an instrument question, and it is still open.
check('each trace buffer is created into its own global', (function()
  local before_t, before_m = FFTSA_TRACE, FFTSA_MARK
  local b = fftsa.sg_mk_trace(64)
  local ok_t = b == FFTSA_TRACE and FFTSA_TRACE ~= before_t and b.n == 64
  local m = fftsa.sg_mk_mark(32)
  local ok_m = m == FFTSA_MARK and FFTSA_MARK ~= before_m and m.n == 32
  fftsa.del_buf(b)
  fftsa.del_buf(m)
  FFTSA_TRACE, FFTSA_MARK = before_t, before_m
  fftsa.sg_buf, fftsa.sg_mk = before_t, before_m
  return ok_t and ok_m,
         string.format('trace=%s mark=%s', tostring(ok_t), tostring(ok_m))
end)())

-- A relaunch therefore builds a fresh screen set, and the trace has to end up bound to
-- the buffer the frames write -- which is what the buffers' own global names are for.
fftsa.start()
fftsa.frame()
check('a relaunch builds a fresh screen set with the trace bound to the live buffer',
      fftsa.sg_scr ~= nil and fftsa.sg_graph ~= nil
      and OBJ[fftsa.sg_graph].buffer == fftsa.sg_buf
      and FFTSA_TRACE == fftsa.sg_buf and FFTSA_MARK == fftsa.sg_mk
      and fftsa.sg_buf.n > 0 and fftsa.errrun == 0,
      string.format('bound=%s named=%s n=%s errrun=%s',
                    tostring(OBJ[fftsa.sg_graph].buffer == fftsa.sg_buf),
                    tostring(FFTSA_TRACE == fftsa.sg_buf),
                    tostring(fftsa.sg_buf.n), tostring(fftsa.errrun)))

-- Opening the app as an installed App re-runs the modules, and fft_core.tsp's own body
-- nils fft_x, fft_re, fft_im and fft_pwr while fftsa keeps fft_init's three keys. So the
-- memo has to ask for the tables too. Reproduced by nilling exactly what that body nils:
-- with the keys alone fft_init returns at once, and the first frame raises "attempt to
-- index local `re' (a nil value)" once a frame for the whole launch.
check('fft_init rebuilds when a reload took the arrays and left the keys', (function()
  local n = fftsa.fft_n
  local keyed = fftsa.fft_built_n == n
  fftsa.fft_x, fftsa.fft_re, fftsa.fft_im, fftsa.fft_pwr = nil, nil, nil, nil
  fftsa.fft_init(n)
  local rebuilt = fftsa.fft_x ~= nil and fftsa.fft_re ~= nil
                  and fftsa.fft_im ~= nil and fftsa.fft_pwr ~= nil
  fftsa.frame()
  return keyed and rebuilt and fftsa.errrun == 0 and fftsa.sg_buf.n > 0,
         string.format('keyed=%s rebuilt=%s errrun=%s lasterr=%s', tostring(keyed),
                       tostring(rebuilt), tostring(fftsa.errrun),
                       tostring(fftsa.lasterr))
end)())

-- A failing frame re-binds the trace, and each add allocates an 82 KB display-side trace
-- object against a ceiling of 30 across all graphs. Once per run of failures, not once a
-- frame: five failures must cost one add, and the axis re-pin that comes with each is what
-- the operator sees as the scales walking.
check('a run of failed frames rebinds the trace once, not once a frame', (function()
  fftsa.frame()                                  -- points in the buffer, so a bind takes
  local adds0 = OBJ[fftsa.sg_graph].adds
  local real = dmm.digitize.read
  dmm.digitize.read = function() error('boom', 0) end
  local i
  for i = 1, 5 do fftsa.frame() end
  dmm.digitize.read = real
  local adds = OBJ[fftsa.sg_graph].adds - adds0
  local failed = fftsa.errrun
  fftsa.errcount, fftsa.errrun, fftsa.halted = 0, 0, false
  fftsa.frame()
  return adds == 1 and failed == 5 and fftsa.sg_buf.n > 0,
         string.format('adds=%d over %d failures, recovered n=%s', adds, failed,
                       tostring(fftsa.sg_buf.n))
end)())
fftsa.stop()

-- Frames must give up and say so rather than fail silently forever.
fftsa.start()
fftsa.errcount, fftsa.errrun, fftsa.halted = 0, 0, false
local realread = dmm.digitize.read
dmm.digitize.read = function() error('digitizer gone', 0) end
for _ = 1, fftsa.errmax + 2 do fftsa.frame() end
dmm.digitize.read = realread
check('a run of failed frames halts the loop', fftsa.halted == true,
      'errrun=' .. fftsa.errrun .. ' errcount=' .. fftsa.errcount)
check('the halt is stated on screen', OBJ[fftsa.sg_xunit].text ~= nil
      and string.find(OBJ[fftsa.sg_xunit].text, 'HALTED') ~= nil,
      tostring(OBJ[fftsa.sg_xunit].text))
-- Measured against the count on the way in rather than the file's baseline: this section
-- runs after others that made buffers of their own, and what matters is that a halted
-- teardown releases what a healthy one does -- the capture buffer being the one it keeps.
check('a halted app still tears down cleanly', (function()
  local before = livebufs()
  fftsa.stop()
  local after = livebufs()
  return live() == 0 and after < before and fftsa.cap ~= nil,
         string.format('live=%d buffers %d -> %d, capture kept=%s', live(), before, after,
                       tostring(fftsa.cap ~= nil))
end)())

-- ---------- the transform against a direct DFT ----------
-- The gate for replacing the transform. Every other check here looks at the
-- peak bin of a single tone, which a transform can get right while being wrong
-- everywhere else -- a bin-ordering or scaling error in the untangle pass would
-- pass all of them. This compares ALL bins against the textbook sum.
--
-- The scaling being asserted is the one fft_power() applies: power is
-- |2*X[k]|^2 / (sum of the window)^2, so a bin's square root is the peak
-- amplitude of a tone sitting on it, window-corrected.
print('\ntransform vs a direct DFT (real code)')
do
  local NS = 64
  fftsa.fft_init(NS)
  local cap64 = buffer.make(NS * 4, buffer.STYLE_STANDARD)
  dmm.digitize.count = NS
  SIG.f, SIG.amp = 11000, 0.7
  dmm.digitize.read(cap64)
  local mean = fftsa.fft_load(cap64)
  fftsa.fft_run()
  local MS = fftsa.fft_power()

  local win, x = fftsa.fft_win, fftsa.fft_x
  local wsum = 0
  for n = 1, NS do wsum = wsum + win[n] end
  local worst, worstk = 0, 0
  for b = 0, MS - 1 do
    local sr, si = 0, 0
    for n = 1, NS do
      local ang = -2 * math.pi * b * (n - 1) / NS
      local v = (x[n] - mean) * win[n]
      sr = sr + v * math.cos(ang)
      si = si + v * math.sin(ang)
    end
    local want = 4 * (sr * sr + si * si) / (wsum * wsum)
    local got = fftsa.fft_pwr[b + 1]
    -- Relative where the bin carries energy, absolute in the noise floor,
    -- because a 1e-30 bin cannot be compared relatively in doubles.
    local err
    if want > 1e-12 then err = math.abs(got - want) / want
    else err = math.abs(got - want) end
    if err > worst then worst, worstk = err, b end
  end
  check('every bin matches a direct DFT', worst < 1e-9,
        string.format('worst %.3e at bin %d of %d', worst, worstk, MS))

  -- And that the comparison could fail: perturb one bin and re-measure.
  local keep = fftsa.fft_pwr[8]
  fftsa.fft_pwr[8] = keep * 1.01
  local b, sr, si = 7, 0, 0
  for n = 1, NS do
    local ang = -2 * math.pi * b * (n - 1) / NS
    local v = (x[n] - mean) * win[n]
    sr = sr + v * math.cos(ang); si = si + v * math.sin(ang)
  end
  local want8 = 4 * (sr * sr + si * si) / (wsum * wsum)
  check('and the comparison has teeth',
        math.abs(fftsa.fft_pwr[8] - want8) / want8 > 1e-3,
        string.format('perturbed bin 8 by 1%%, err %.3e',
                      math.abs(fftsa.fft_pwr[8] - want8) / want8))
  fftsa.fft_pwr[8] = keep

  -- Restore: later nothing runs, but a suite that grows must not inherit N=64.
  cap64 = nil
  fftsa.fft_init(512)
  dmm.digitize.count = 512
end

-- ---------- the busy-guard watchdog ----------
-- A frame killed from outside never clears fftsa.busy, and every later frame
-- then returns at the top: a frozen trace that stop() cannot recover from.
-- Both directions are asserted, because a watchdog that always fires is just
-- a missing guard and would pass a one-sided test.
print('\nbusy-guard watchdog (real code)')
do
  fftsa.errcount, fftsa.errrun, fftsa.busy_stuck = 0, 0, 0
  fftsa.halted = false
  -- Count body calls rather than display writes: this is about the guard, and
  -- the app has been torn down by this point in the suite.
  local ran = 0
  local realbody = fftsa.frame_body
  fftsa.frame_body = function() ran = ran + 1 end

  -- A guard held for less than busy_max is a frame that really is running.
  fftsa.busy = true
  fftsa.busy_since = os.clock()
  fftsa.frame()
  check('a freshly held guard still blocks re-entry',
        ran == 0 and fftsa.busy_stuck == 0,
        'ran=' .. ran .. ' stuck=' .. tostring(fftsa.busy_stuck))

  -- A guard older than busy_max cannot be a frame that is still running.
  fftsa.busy_since = os.clock() - (fftsa.busy_max + 1)
  fftsa.frame()
  check('a stale guard is broken and the frame runs',
        ran == 1 and fftsa.busy_stuck == 1,
        'ran=' .. ran .. ' stuck=' .. tostring(fftsa.busy_stuck))
  check('and the guard is left clear afterwards', fftsa.busy == false,
        tostring(fftsa.busy))

  fftsa.frame_body = realbody
  fftsa.busy, fftsa.busy_since, fftsa.busy_stuck = false, nil, 0
  fftsa.errcount, fftsa.errrun, fftsa.lasterr = 0, 0, nil
end

-- ---------- pinned reference values ----------
-- The DFT check above recomputes the truth in this file, which catches a wrong
-- transform but not a changed INPUT: if the signal mock drifts, both sides move
-- together and the check still passes. These are literals, computed off-tree by
-- a direct DFT, against a deterministic three-tone input with no math.random
-- (which differs between Lua versions). They also pin the two scale constants,
-- where a silent change would shift every bin by the same factor and so be
-- invisible to a self-consistent comparison.
print('\npinned DFT reference values (real code)')
do
  local N, fs = 512, 100000
  local xs = {}
  for i = 1, N do
    local t = (i - 1) / fs
    xs[i] = 2.5 + 0.7 * math.sin(2 * math.pi * 12345 * t)
                + 0.3 * math.sin(2 * math.pi * 4000 * t + 0.5)
                + 0.1 * math.cos(2 * math.pi * 27777 * t)
  end
  fftsa.fft_init(N)
  fftsa.fft_load({readings = xs, n = N})
  fftsa.fft_run()
  local nbr = fftsa.fft_power()
  check('the reference case returns 256 bins', nbr == 256, 'nb=' .. tostring(nbr))
  -- 511/1024 to within rounding, not bit-exact: fft_cg is a sum of 512 window
  -- samples divided by N, so the last bit is accumulation error (measured
  -- 0.4990234374999999). Asserting equality here fails for no useful reason.
  check('Hann coherent gain is 511/1024',
        math.abs(fftsa.fft_cg - 0.4990234375) <= 1e-15,
        string.format('%.17g', fftsa.fft_cg))
  check('the power scale constant is unchanged',
        math.abs(fftsa.fft_ksq - 1.53185687861183e-05) <= 1e-19,
        string.format('%.15e', fftsa.fft_ksq))

  -- Regenerated by tools/make_refs.lua, which has its OWN window, its own
  -- weighted-mean removal and its own O(N^2) DFT -- so these are not the app's
  -- output pinned against the app. Bin 1 is 1.3e-29 where an arithmetic mean leaves
  -- 1.07e-04: that zero IS the weighted mean working.
  local REF = {
    [1]   = 1.300361262791e-29, [2]   = 1.021704940227e-09,
    [3]   = 5.016625104977e-10, [20]  = 2.976886198854e-03,
    [21]  = 6.663924261446e-02, [22]  = 6.319270653668e-02,
    [23]  = 2.332826285037e-03, [63]  = 6.055496038219e-02,
    [64]  = 4.638311684332e-01, [65]  = 2.105245146147e-01,
    [66]  = 1.196709648263e-03, [128] = 2.275997790175e-11,
    [142] = 1.179005939318e-03, [143] = 9.404683131771e-03,
    [144] = 4.410196683798e-03, [200] = 4.112308028054e-14,
    [255] = 2.881897498689e-15, [256] = 2.871653489567e-15,
  }
  -- Mixed bound, not relative: the sub-1e-14 bins are rounding noise and a pure
  -- relative test fails them at around 1e-7 while telling you nothing.
  local worst, worstk = 0, 0
  for k, ref in pairs(REF) do
    local d = math.abs(fftsa.fft_pwr[k] - ref)
    local allow = 1e-9 * ref + 1e-14
    if d / allow > worst then worst, worstk = d / allow, k end
  end
  check('every pinned bin is within tolerance', worst <= 1.0,
        string.format('worst %.3f of budget at bin %d', worst, worstk))
  local tot = 0
  for k = 1, 256 do tot = tot + fftsa.fft_pwr[k] end
  check('the total power matches the reference',
        math.abs(tot - 8.867318993681e-01) <= 1e-9 * 8.867318993681e-01,
        string.format('%.12e', tot))

  -- Second case: a half-bin offset, which is what exercises peak_interp's
  -- square roots and the untangle away from a bin centre.
  local ys = {}
  for i = 1, N do
    ys[i] = 1.0 + 0.5 * math.sin(2 * math.pi * 12345 * (i - 1) / fs)
  end
  fftsa.fft_load({readings = ys, n = N})
  fftsa.fft_run()
  fftsa.fft_power()
  local pk, pv = 0, -1
  for k = 2, 256 do if fftsa.fft_pwr[k] > pv then pk, pv = k, fftsa.fft_pwr[k] end end
  check('the offset tone peaks in bin 64', pk == 64, 'bin=' .. tostring(pk))
  check('the raw scalloped read is 0.4865 V',
        math.abs(math.sqrt(pv) - 0.486465471) <= 1e-6,
        string.format('%.9f V', math.sqrt(pv)))
  local d64, a64 = fftsa.peak_interp(64, 256)
  check('interpolation recovers 12345 Hz within 0.5 Hz',
        math.abs((64 - 1 + d64) * 195.3125 - 12345) <= 0.5,
        string.format('%.6f Hz (d=%.9f)', (64 - 1 + d64) * 195.3125, d64))
  check('interpolation recovers 0.5 V within 0.5%',
        math.abs(a64 - 0.5) <= 0.005 * 0.5, string.format('%.9f V', a64))
  -- 1e-20, not 1e-5: the weighted mean zeroes windowed DC exactly, so the only
  -- thing left in bin 1 is rounding. At 1e-5 this passed with the arithmetic mean
  -- too, which left 6.5e-07 here and 1.07e-04 in the three-tone case -- enough to
  -- bury a low-frequency tone. The tight bound is what makes it a real guard.
  check('the pedestal is removed to rounding, not merely to small',
        fftsa.fft_pwr[1] < 1e-20, string.format('%.4e', fftsa.fft_pwr[1]))

  fftsa.fft_init(512)
  dmm.digitize.count = 512
end

-- LAST IN THE FILE, because it calls fftsa.stop() and fftsa.start(). That rebuilds the
-- screens, so every graph handle captured earlier -- gh above, graph0 in the transition
-- cases -- stops describing the graph the app is now using, and a case holding one reads
-- zero traces through no fault of its own.
-- And the count is actually opened at, which the predicate check above says nothing about.
-- Three facts, because two of them miss the dangerous mutation: fftsa.n is what the panel
-- shows, defaults.n is what Reset restores, and dsp.fft.samples is what Apply committed. Move
-- the assignment after start()'s pcall and the first two read 2048 while the plan, the
-- record length and sg_nbins are all still 512 -- so cap.n < fftsa.n fires the short-read
-- return on every frame and the trace never updates again, for the life of the app.
check('start() opens at the compiled count before its only Apply', (function()
  local real, keep_def = fftsa.native_likely, fftsa.defaults.n
  fftsa.native_likely = function() return true end
  fftsa.stop()
  local ok = fftsa.start()
  local n, dn, committed = fftsa.n, fftsa.defaults.n, dsp.fft.samples
  fftsa.native_likely = real
  fftsa.stop()
  fftsa.start()
  fftsa.defaults.n = keep_def
  display.setvalue(fftsa.opt_n, 1)
  fftsa.options_apply()
  -- One frame before leaving, so the trace buffer holds points again. A rebind over an empty
  -- buffer binds nothing, so a freshly started app left here fails the cases below rather
  -- than this one.
  fftsa.frame_body()
  return ok and n == 2048 and dn == 2048 and committed == 2048,
         string.format('start=%s n=%s defaults.n=%s committed=%s',
                       tostring(ok), tostring(n), tostring(dn), tostring(committed))
end)())

-- The re-stash in nl_bind(). nl.init takes its stash as its last act, before the capture
-- buffer has ever been described, so without this call a relaunch restores a key for the
-- plan buffer and describe() sweeps the heap for storage it already found. What the stash
-- then carries is tools/test_nl_reattach.lua's business; this is the call site.
--
-- Both paths are driven. A stash on the failure path would carry a descriptor the app has
-- just rejected, which is the opposite defect and passes an assertion that counts only up.
-- A DIAGNOSTIC MUST NOT BECOME THE FAULT. nl is a separately loaded module and a relaunch
-- reloads them in an order this code has no business depending on, so nl_bind's failure
-- message reaches for members that may not be back. It used to call nl.windows_str()
-- unconditionally, which raised inside the string being built to explain a failed bind -- the
-- stub below is exactly the nl that catches it, carrying only what the bind path needs.
check('a failed bind explains itself against an nl missing every optional member', (function()
  local keepnl, keepcap, keepof = fftsa.nl, fftsa.nl_cap, fftsa.nl_cap_of
  fftsa.nl = {ready = true, entry = 1, describe = function() return nil end}
  local ok, err = pcall(fftsa.nl_bind)
  local why = tostring(fftsa.nl_lasterr)
  fftsa.nl, fftsa.nl_cap, fftsa.nl_cap_of = keepnl, keepcap, keepof
  -- It has to RETURN false and say which term, not raise while saying it.
  return ok == true and string.find(why, 'no descriptor', 1, true) ~= nil
         and string.find(why, 'windows=?', 1, true) ~= nil,
         'ok=' .. tostring(ok) .. ' err=' .. tostring(err) .. ' why=' .. why
end)())

check('a successful bind re-stashes, a failed one does not', (function()
  local keepnl, keepcap, keepof = fftsa.nl, fftsa.nl_cap, fftsa.nl_cap_of
  local stashed, desc = 0, nil
  fftsa.nl = {ready = true, entry = 999,
              describe = function() return desc end,
              stash = function() stashed = stashed + 1; return true end}
  desc = {chunk1 = 1, nchunks = 4}
  local okgood = fftsa.nl_bind()
  local ngood = stashed
  desc = nil
  local okbad = fftsa.nl_bind()
  fftsa.nl, fftsa.nl_cap, fftsa.nl_cap_of = keepnl, keepcap, keepof
  return okgood == true and ngood == 1 and okbad == false and stashed == 1,
         string.format('good=%s/%d bad=%s/%d cap=%s trace=%s',
                       tostring(okgood), ngood, tostring(okbad), stashed,
                       tostring(fftsa.cap ~= nil), tostring(fftsa.sg_buf ~= nil))
end)())

-- THE DSP THE ARCHIVE ACTUALLY SHIPS. Every case above loads tsp/fft_interp.tsp, so none of
-- them sees what the instrument gets: the transform, the peak search and the distortion
-- figures all live in that module and package_tspa.py leaves it out, because csrc/ does that
-- work. So dsp.spectrum, dsp.peak and dsp.distortion are ABSENT there, not merely unable to
-- answer, and a caller that asks anyway indexes a nil inside a timer callback.
check('the shipped dsp has no spectrum, peak or distortion, and the app copes', (function()
  local keep_dsp, keep_math, keep_init = dsp, fftsa.dsp_install_math, fftsa.fft_init
  local keep_frame = fftsa.nl_frame
  -- Both, because they go together in the archive: the module carries the transform and the
  -- three entry points bound to it.
  fftsa.dsp_install_math, fftsa.fft_init = nil, nil
  fftsa.dsp_install()
  local gone = (dsp.spectrum == nil and dsp.peak == nil and dsp.distortion == nil)
  -- The attribute surface stays: fftsa.apply() writes it every press and plan_n reads
  -- dsp.fft.samples whichever path ran.
  local attrs = (dsp.fft ~= nil and dsp.out ~= nil and dsp.thd ~= nil and dsp.peaks ~= nil
                 and type(dsp.commit) == 'function' and type(dsp.release) == 'function'
                 and type(dsp.lastevent) == 'function')
  -- A fresh install opens on its own defaults, so the attributes a commit needs are written
  -- here rather than inherited from the app's live plan.
  dsp.fft.samples = 2048
  dsp.fft.samplerate = 100000
  dsp.out.lowfreq, dsp.out.highfreq = 10, 50000
  local rc = dsp.commit()
  local cev = dsp.lastevent()
  local cwhy = cev and cev.why
  local rel = dsp.release()
  -- And the two app callers answer instead of raising, with nl_frame false so they take the
  -- branch that reaches for the interpreted implementation.
  fftsa.nl_frame = false
  local okp, hz = pcall(function() return fftsa.dsp_peaks(6) end)
  local okd, thd = pcall(function() return fftsa.distortion() end)
  fftsa.nl_frame = keep_frame
  fftsa.dsp_install_math, fftsa.fft_init = keep_math, keep_init
  dsp = keep_dsp
  -- hz is only a table when the call returned; on a raise pcall puts the MESSAGE there, and
  -- indexing that kills the run with no summary instead of failing this case.
  local pk1, peaks_ok = nil, false
  if okp and type(hz) == 'table' then
    peaks_ok = true
    pk1 = hz[1]
  end
  return gone and attrs and rc == 0 and rel == 0 and peaks_ok and okd
         and thd == nil and pk1 == nil,
         string.format('gone=%s attrs=%s commit=%s (%s) release=%s peaks=%s dist=%s pk1=%s',
                       tostring(gone), tostring(attrs), tostring(rc), tostring(cwhy),
                       tostring(rel), tostring(okp), tostring(okd),
                       okp and tostring(pk1) or tostring(hz))
end)())

-- ---------- the decibels the appends need ----------
--
-- nl.reduce hands a frame an EMPTY decibel array now: an engaged pixel frame reads none of
-- them, because the image writes the ring from the same array in the arena, and 255 float
-- decodes is about 8.5 ms of a frame. Every path in sg_fill that appends the spectrum has to
-- ask for them first, which is what fftsa.sg_db does. Without that the appends write nils,
-- and a nil reaching buffer.write.reading is a posted event per point.
do
  local keepnl, keepring, keeppix = fftsa.nl, fftsa.sg_ring, fftsa.sg_pix
  local NSEG = 8
  local EMPTY, HZ, REAL = {}, {}, {}
  local j
  for j = 1, NSEG do
    HZ[j] = 100 * j
    REAL[j] = -100 + j
  end
  local asked = 0
  fftsa.nl = { db_now = function()
    asked = asked + 1
    return REAL
  end }
  -- No pixel path, so the fill appends: that is the state every launch starts in, before the
  -- ring has been identified, and the state a refused frame returns to.
  fftsa.sg_pix = false

  local function nils_written(b, n)
    local i, bad = nil, 0
    for i = 1, n do
      if b.readings[i] == nil then bad = bad + 1 end
    end
    return bad
  end

  fftsa.sg_ring = true
  asked = 0
  local w0 = WRITES
  local n1 = fftsa.sg_fill(EMPTY, HZ, NSEG)
  check('the ring fill asks for the decibels once and appends real values',
        asked == 1 and WRITES > w0 and nils_written(fftsa.sg_buf, NSEG) == 0
        and n1 == NSEG,
        string.format('asked=%d writes=%d nils=%d n=%s', asked, WRITES - w0,
                      nils_written(fftsa.sg_buf, NSEG), tostring(n1)))

  fftsa.sg_ring = false
  asked = 0
  w0 = WRITES
  local n2 = fftsa.sg_fill(EMPTY, HZ, NSEG)
  check('the clear-and-refill path asks for them too',
        asked == 1 and WRITES - w0 == NSEG and nils_written(fftsa.sg_buf, NSEG) == 0
        and n2 == NSEG,
        string.format('asked=%d writes=%d nils=%d', asked, WRITES - w0,
                      nils_written(fftsa.sg_buf, NSEG)))

  -- A DECODE THAT FAILS LEAVES THE PREVIOUS TRACE UP. The resolution is before the clear for
  -- exactly this: clearing first and then finding there is nothing to write would blank the
  -- graph, where keeping the last spectrum is the right answer to a frame that produced none.
  fftsa.nl = { db_now = function()
    asked = asked + 1
    return nil
  end }
  local before = fftsa.sg_buf.n
  w0 = WRITES
  local n3 = fftsa.sg_fill(EMPTY, HZ, NSEG)
  check('a decode that fails writes nothing and clears nothing',
        n3 == 0 and WRITES == w0 and fftsa.sg_buf.n == before,
        string.format('n=%s writes=%d buf.n=%s wanted %s', tostring(n3), WRITES - w0,
                      tostring(fftsa.sg_buf.n), tostring(before)))

  -- The un-folded lap as well as the folded one. The fold is what ships, but sg_fold is a
  -- live knob and its arm has its own two append loops.
  fftsa.nl = { db_now = function()
    asked = asked + 1
    return REAL
  end }
  local keepfold = fftsa.sg_fold
  fftsa.sg_fold, fftsa.sg_ring = false, true
  asked = 0
  w0 = WRITES
  local nf = fftsa.sg_fill(EMPTY, HZ, NSEG)
  check('the un-folded lap asks for them once as well',
        asked == 1 and WRITES > w0 and nils_written(fftsa.sg_buf, NSEG) == 0
        and nf == NSEG,
        string.format('asked=%d writes=%d nils=%d', asked, WRITES - w0,
                      nils_written(fftsa.sg_buf, NSEG)))
  fftsa.sg_fold, fftsa.sg_ring = keepfold, false

  -- And with no nl at all -- the interpreted path, whose arrays arrive filled -- sg_db hands
  -- back what it was given rather than refusing.
  fftsa.nl = nil
  w0 = WRITES
  local n4 = fftsa.sg_fill(REAL, HZ, NSEG)
  check('with no nl the arrays are taken as they arrive',
        n4 == NSEG and WRITES - w0 == NSEG and nils_written(fftsa.sg_buf, NSEG) == 0,
        string.format('n=%s writes=%d', tostring(n4), WRITES - w0))

  fftsa.nl, fftsa.sg_ring, fftsa.sg_pix = keepnl, keepring, keeppix
end

-- ---------- a fill that wrote nothing must stop the frame ----------
--
-- The decibels are decoded on demand, so a fill can find there are none -- a short read of
-- the arena, or a value that will not decode -- and it then leaves the previous spectrum up,
-- which is the right picture. What would be wrong is going on to set sg_nwrote, rank peaks
-- and move the markers for a trace the frame did not draw: the plot would freeze while
-- everything beside it advanced, and nothing on the glass would say so. Before the decode
-- moved behind reduce_db the same failure came back from reduce as nil and fell through to
-- the interpreted path, so this is the handling that moved with it.
do
  local keep = { nl = fftsa.nl, en = fftsa.nl_enable, cap = fftsa.nl_cap,
                 fill = fftsa.sg_fill, mk = fftsa.sg_update_markers,
                 wrote = fftsa.sg_nwrote, frame = fftsa.nl_frame }
  local RED, j = { db = {}, hz = {} }, nil
  for j = 1, 8 do
    RED.db[j] = -100 + j
    RED.hz[j] = 100 * j
  end
  RED.nseg = 8
  -- results is needed by the arm that DREW: dsp_peaks reads the results block, and the frame
  -- that wrote nothing never reaches it. That asymmetry is the gate.
  fftsa.nl = { ready = true, n = fftsa.n,
               call_dsp = function() return 8 end,
               reduce = function() return RED end,
               results = function() return nil end }
  fftsa.nl_enable, fftsa.nl_cap = true, {}
  local marks = 0
  fftsa.sg_update_markers = function() marks = marks + 1 end

  -- The control first, so a gate that passed because the native arm was never reached is
  -- distinguishable from one that passed because the frame stopped.
  fftsa.sg_fill = function() return 8 end
  fftsa.sg_nwrote, marks = nil, 0
  fftsa.frame_body()
  local drew_n, drew_m = fftsa.sg_nwrote, marks
  check('a fill that wrote the pass reports it and moves the markers',
        drew_n == 8 and drew_m == 1,
        string.format('sg_nwrote=%s markers=%d', tostring(drew_n), drew_m))

  fftsa.sg_fill = function() return 0 end
  fftsa.sg_nwrote, marks = nil, 0
  fftsa.frame_body()
  check('a fill that wrote nothing reports no count and moves no marker',
        fftsa.sg_nwrote == nil and marks == 0,
        string.format('sg_nwrote=%s markers=%d', tostring(fftsa.sg_nwrote), marks))

  -- THE CENSUS CARRIES WHAT THE TIMING FIELD USED TO SHOW, which is the only reason those
  -- three latched figures were kept when the text object went. They are what settled the
  -- 50 ms timer grid, so a field dropped from the census costs the next investigation the
  -- measurement rather than a line on the glass.
  --
  -- from and want are latched BEFORE the census is written -- the re-arm block runs after it
  -- -- so they can be set here and read back exactly. The rest are this frame's own figures,
  -- so the gate on them is that the field is present and formatted at all.
  --
  -- Driven on the stubbed native arm, which the two cases above have just shown works: the
  -- interpreted arm is not usable this late in the suite.
  do
    local ck = { w = fftsa.fps_window, t0 = fftsa.fps_t0, fn = fftsa.fps_n,
                 af = fftsa.armed_from, aw = fftsa.armed_want, c = FFTSA_CENSUS }
    FFTSA_CENSUS = nil
    fftsa.sg_fill = function() return 8 end
    fftsa.armed_from, fftsa.armed_want = 0.055, 0.130
    fftsa.fps_window, fftsa.fps_t0, fftsa.fps_n = 0, 0, 1
    -- fftsa.frame() and not frame_body: the accounting and the census are in the wrapper,
    -- which is also what the timer calls.
    fftsa.frame()
    local line = nil
    if FFTSA_CENSUS ~= nil then line = FFTSA_CENSUS[fftsa.n] end
    local function has(k) return line ~= nil and string.find(line, k, 1, true) ~= nil end
    check('the census carries the delivered period, the peak armed from and the ask',
          has('from=55.0') and has('want=130.0') and has(' d=') and has('mark=')
          and has('show=') and has('gap=') and has('acq=') and has('spec='),
          tostring(line))
    fftsa.fps_window, fftsa.fps_t0, fftsa.fps_n = ck.w, ck.t0, ck.fn
    fftsa.armed_from, fftsa.armed_want, FFTSA_CENSUS = ck.af, ck.aw, ck.c
  end

  fftsa.nl, fftsa.nl_enable, fftsa.nl_cap = keep.nl, keep.en, keep.cap
  fftsa.sg_fill, fftsa.sg_update_markers = keep.fill, keep.mk
  fftsa.sg_nwrote, fftsa.nl_frame = keep.wrote, keep.frame
end

print('\nthe options screen does no work (real code)')

-- WHAT MAKES THE OPTIONS SCREEN RESPONSIVE is that the frame timer is not its timer.
--
-- docs/DMM6500DisplayDoc.md: "A timer is active when its parent object is visible." The frame
-- timer is created on the spectrum screen, so changing screen stops frames -- and with them the
-- capture, the transform and every write into the graph -- without anything being switched off.
-- Parentage is therefore the whole mechanism, and it is one display.create argument away from
-- being wrong in a way nothing else would report: a timer parented to ROOT, or to the options
-- screen, would keep digitizing behind a form the operator is trying to read.
check('each timer belongs to its own screen',
      (function()
  local by_screen, k, o = {}, nil, nil
  for k, o in pairs(OBJ) do
    if o.alive and o.type == display.OBJ_TIMER then
      by_screen[o.parent] = (by_screen[o.parent] or 0) + 1
    end
  end
  return live('timer') == 3 and OBJ[fftsa.timer].parent == fftsa.sg_scr
         and by_screen[fftsa.sg_scr] == 1 and by_screen[fftsa.optscr] == 1
         and by_screen[fftsa.aboutscr] == 1
end)())

-- And the Options timer takes no readings. It previews what the
-- fields say, so it reads display values and formats a line; a capture or a graph write here
-- would be acquisition running behind the form, which is what the parentage above prevents.
check('the options preview tick takes no capture and writes nothing to the graph',
      (function()
  local reads, writes, fills = 0, 0, 0
  local realread, realwrite = dmm.digitize.read, buffer.write.reading
  local realfill = fftsa.sg_fill
  dmm.digitize.read = function(b) reads = reads + 1; return realread(b) end
  -- Fixed arity on both, because 5.0.2 has no pass-through `...`: varargs arrive in arg.
  buffer.write.reading = function(b, val, extra, secs, frac)
    writes = writes + 1
    return realwrite(b, val, extra, secs, frac)
  end
  fftsa.sg_fill = function(db, hz, nseg)
    fills = fills + 1
    return realfill(db, hz, nseg)
  end
  local ok, err, i = true, nil, nil
  for i = 1, 10 do
    local o, e = pcall(function() fftsa.opt_tick() end)
    if not o then ok, err = false, e end
  end
  dmm.digitize.read, buffer.write.reading, fftsa.sg_fill = realread, realwrite, realfill
  return ok and reads == 0 and writes == 0 and fills == 0,
         string.format('10 ticks: captures=%d graph writes=%d fills=%d err=%s',
                       reads, writes, fills, tostring(err))
end)())

print('\npolling for a press when the acquisition leaves no idle (real code)')

-- WHATEVER waitevent RETURNS WILL NOT BE DELIVERED AGAIN, so every object on the spectrum
-- screen with an event enabled has to be dispatched here. The screen carries EVENT_ENDAPP and
-- no press, so an event for sg_scr is End App -- the operator's way out of the very state this
-- exists for, and the one thing that must never be swallowed.
check('a polled event reaches its own handler, and End App is not eaten', (function()
  fftsa.start()
  local realwait = display.waitevent
  local answer = nil
  display.waitevent = function(t) return answer, 'sub' end
  local ro, rc, rl = fftsa.options, fftsa.cleanup, fftsa.toggle_lock
  local opened, ended, locked = 0, 0, 0
  fftsa.options = function() opened = opened + 1 return true end
  fftsa.cleanup = function() ended = ended + 1 return true end
  fftsa.toggle_lock = function() locked = locked + 1 return true end
  fftsa.poll_lost, fftsa.poll_stale = 0, 0
  answer = fftsa.optbtn      ; local a = fftsa.press_poll()
  answer = fftsa.sg_scr      ; local b = fftsa.press_poll()
  answer = fftsa.loadscr     ; local loading = fftsa.press_poll()
  answer = fftsa.lockbtn     ; local c = fftsa.press_poll()
  answer = fftsa.timer       ; local d = fftsa.press_poll()
  -- A press queued from a form that has since been dismissed. Named, so it can be dropped on
  -- purpose rather than counted as a failure: acting on it would reconfigure the instrument
  -- from a screen the operator has left.
  answer = fftsa.opt_b_apply ; local g = fftsa.press_poll()
  answer = fftsa.ab_back     ; local h = fftsa.press_poll()
  answer = 987654            ; local e = fftsa.press_poll()
  answer = nil               ; local f = fftsa.press_poll()
  local lost, stale = fftsa.poll_lost, fftsa.poll_stale
  display.waitevent = realwait
  fftsa.options, fftsa.cleanup, fftsa.toggle_lock = ro, rc, rl
  return a and b and c and loading and not d and not e and not f and not g and not h
         and opened == 1 and ended == 2 and locked == 1
         and stale == 2 and lost == 1,
         string.format('opt=%s/%d endapp=%s/%d lock=%s/%d tick=%s stale=%s,%s/%d'
                       .. ' unknown=%s lost=%d none=%s',
                       tostring(a), opened, tostring(b), ended, tostring(c), locked,
                       tostring(d), tostring(g), tostring(h), stale,
                       tostring(e), lost, tostring(f))
end)())

-- AND IT IS REACHED ONLY WHERE IT IS NEEDED. waitevent with no argument waits forever and the
-- reference documents the timeout only as "number of seconds", so a fractional value that did
-- not survive into the firmware would wedge the interpreter -- recoverable by a power cycle
-- and nothing less. Ordinary settings must therefore never reach the call: 32768 at 100 kS/s
-- is a 0.33 s record and stays on the dispatch path that already works.
check('the frame polls only when the acquisition alone is over the threshold', (function()
  fftsa.start()
  local realwait = display.waitevent
  display.waitevent = function(t) return nil end
  local n0, fs0 = fftsa.n, fftsa.fs
  fftsa.poll_n = 0
  -- 0.33 s of acquisition: under the threshold, so the call is not reached at all.
  fftsa.n, fftsa.fs = 32768, 100000
  fftsa.frame()
  local short = fftsa.poll_n
  -- 10.24 s: over it.
  fftsa.n, fftsa.fs = 1024, 100
  fftsa.frame()
  local long = fftsa.poll_n
  display.waitevent = realwait
  fftsa.n, fftsa.fs = n0, fs0
  fftsa.start()
  fftsa.frame()
  return short == 0 and long > 0,
         string.format('0.33 s record polled %d time(s), 10.24 s record polled %d,'
                       .. ' threshold %s s', short, long, tostring(fftsa.press_poll_above))
end)())

-- A STARVED APP DISPATCHES EVERY QUEUED PRESS AT ONCE. Fifteen presses to reach Options were
-- measured, and the fourteen behind the first became fourteen more switches and fourteen
-- six-field fills -- which is what left Apply and Cancel dead in their turn.
check('an Options press while Options is up switches and fills nothing', (function()
  fftsa.start()
  local real = display.changescreen
  local switches = 0
  display.changescreen = function(sc) switches = switches + 1 return real(sc) end
  fftsa.options()
  local first = switches
  local c0 = fftsa.opt_coalesced or 0
  fftsa.options()
  fftsa.options()
  fftsa.options()
  local after = switches
  local coalesced = (fftsa.opt_coalesced or 0) - c0
  display.changescreen = real
  fftsa.show_main()
  return first == 1 and after == 1 and coalesced == 3,
         string.format('first press switched %d, three more switched %d more, coalesced %d',
                       first, after - first, coalesced)
end)())

print()
print(string.format('%d passed, %d failed', pass, fail))
os.exit(fail == 0 and 0 or 1)
