# UI bundle builtins probe (Tern 1.0.3, 2026-12-24)

MEASURED with `tern plugin test longshot/spikes/globals tests/g.txt --out out/globals` (the shot shows the readout):

- nil in the UI bundle VM: `setmetatable getmetatable rawget rawset rawequal xpcall print unpack newproxy vector _G _VERSION getfenv loadstring collectgarbage` (plus `os debug coroutine`, known before).
- present: `typeof type pcall error select next pairs ipairs tostring tonumber`, generalized iteration, string methods, string interpolation, if-expressions, `table` (clone create freeze move sort unpack), `string` (format pack), `math` (clamp round noise floor random), `bit32`, `buffer`, `utf8`.
- Found because the first engine build faulted at `setmetatable` (`attempt to call a nil value` in `game.new`).

`ui.luau` here holds the second probe; the first probe (the nil list) differed only in the names it checked.

## Canvas inks and paths (2026-12-24, same probe package with `ui.luau` from `canvas/ui.luau`)

MEASURED, headless, shot looked at:
- 8-digit hex inks with alpha work: `fill = "#ff000080"` over blue blends to purple.
- `rgb(255 0 0 / 50%)` as an ink faults the instance: `runtime error: invalid ink: rgb(255 0 0 / 50%)`.
- `path` items draw nothing (no error): a plain triangle `M10 190 L60 150 L110 190 Z`, an arc path, and a
  rectangle with a reverse-wound hole all stayed invisible. The manual documents `path` only in the type
  file. So lighting and shapes use `rect` items (with `radius` for circles), not paths.
