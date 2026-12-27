-- Keep references to completed coroutines so their retained memory is visible.
local threads = {}
local function f() end
for i = 1, 50000 do
  threads[i] = coroutine.create(f)
  assert(coroutine.resume(threads[i]))
end
print(#threads)
