local Account = {}
Account.__index = Account
function Account.new(b) return setmetatable({balance = b, count = 0}, Account) end
function Account:deposit(v) self.balance = self.balance + v; self.count = self.count + 1 end
function Account:get() return self.balance end
local Special = setmetatable({}, {__index = Account})
Special.__index = Special
function Special:get() return Account.get(self) * 2 end
local a, s = Account.new(1), setmetatable({balance = 2, count = 0}, Special)
local total = 0
for i = 1, 1500000 do
  a:deposit(i % 3)
  s:deposit(1)
  total = total + a:get() % 7 + s:get() % 5
end
print(total, a.count, s.balance)
