# Luau parity probe

`fixed_step_parity.luau` is a deterministic sandbox script exercising fixed-step ECS commands, a
host-resumed coroutine wait, events, scalar/vector fields, and logging.

Run it in a temporary copy of `apps/sandbox/project` (replace `scripts/player.luau`), cook the
pack, then run both hosts with fixed stepping:

```sh
# Browser: serve the web output with the parity pack and open
# http://127.0.0.1:PORT/index.html?fixedStep=0.0166666667&fixedFrames=120&hot=0

# Native
./zig-out/loomis_sandbox_native parity.pack path/to/player.luau \
  --fixed-step=0.0166666667 --fixed-frames=120
```

Expected log line from both hosts:

```text
PARITY step=120 digest=1830214158 events=3025 coro=1 pos=1.25,2.50,-3.75 alive=true
```
