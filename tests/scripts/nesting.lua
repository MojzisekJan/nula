-- How deep native functions, coroutines and the syntax can be nested.
local deepest
local function go(n) deepest = n; local ok, e = coroutine.resume(coroutine.create(go), n + 1) return e end
print("coroutines", go(1), deepest)
local function wr(n) deepest = n; return coroutine.wrap(wr)(n + 1) end
print("wrap", select(2, pcall(wr, 1)):match("[^:]*$"), deepest)
local function srt(n) deepest = n; table.sort({1, 2}, function() srt(n + 1) return false end) end
print("sort", select(2, pcall(srt, 1)):match("[^:]*$"), deepest)
local function gs(n) deepest = n; string.gsub("a", "a", function() gs(n + 1) end) end
print("gsub", select(2, pcall(gs, 1)):match("[^:]*$"), deepest)
local function ld(n) deepest = n; load(function() ld(n + 1) end) end
print("load", pcall(ld, 1)) print(deepest)
for _, p in ipairs {{"(", ")"}, {"{", "}"}, {"-", ""}, {"function() return ", " end"}, {"not ", ""}} do
  local d = 0
  for n = 1, 260 do if load("return " .. p[1]:rep(n) .. (p[1] == "{" and "" or "1") .. p[2]:rep(n)) then d = n end end
  print(p[1], d)
end
