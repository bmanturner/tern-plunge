# Writes pkg/big.luau: a ~300 KiB module (many small functions), as a concatenated bundle would be.
n = 0
parts = ["local M = {}\n"]
size = 0
while size < 300 * 1024:
    s = f"M.f{n} = function(x) local y = x * {n} + {n % 97} return y - {n % 13} end -- filler filler filler\n"
    parts.append(s); size += len(s); n += 1
parts.append(f"M.count = {n}\nreturn M\n")
open("pkg/big.luau", "w").write("".join(parts))
print(n, sum(map(len, parts)))
