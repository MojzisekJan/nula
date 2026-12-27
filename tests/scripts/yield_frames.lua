-- An ordinary yield preserves the frame until resume, close or an unhandled error.
local yield = coroutine.yield
local function run()
  local a, b = yield("start", nil, 3)
  assert(a == 42 and b == false)
  yield()
  if yield("last") then error("failed", 0) end
  return "finished"
end
for _, mode in ipairs {"finish", "close", "error"} do
  local co = coroutine.create(run)
  local ok, x, y, z = coroutine.resume(co)
  assert(ok and x == "start" and y == nil and z == 3)
  assert(debug.getinfo(co, 1, "f").func == run)
  assert(coroutine.resume(co, 42, false))
  assert(select(2, coroutine.resume(co)) == "last")
  if mode == "error" then
    local ok, err = coroutine.resume(co, true)
    assert(not ok and err == "failed")
    assert(debug.getinfo(co, 1, "f").func == run)
    assert(not coroutine.close(co))
  elseif mode == "finish" then
    assert(select(2, coroutine.resume(co)) == "finished")
  else
    assert(coroutine.close(co))
  end
  assert(coroutine.status(co) == "dead")
  assert(not debug.getinfo(co, 1, "f"))
  assert(not coroutine.resume(co))
end
print("ok")
